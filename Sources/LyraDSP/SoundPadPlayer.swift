import Foundation
import Synchronization

/// Decoded one-shot sound: planar stereo Float at the engine rate. Immutable; the player keeps every sample it was
/// ever given alive until it is deallocated, so the render thread can hold raw pointers into it without retaining.
final class SoundSample: @unchecked Sendable {
    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>
    let frames: Int

    init(left l: [Float], right r: [Float]) {
        let n = min(l.count, r.count)
        frames = n
        left = UnsafeMutablePointer<Float>.allocate(capacity: max(1, n))
        right = UnsafeMutablePointer<Float>.allocate(capacity: max(1, n))
        for i in 0..<n { left[i] = l[i]; right[i] = r[i] }
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }
}

/// Eight-slot sampler mixed into the master bus (see `DualDeckAudioEngine`).
///
/// Threads: any non-render thread may call `install`, `trigger`, `release`, `stopAll`, `setVolume` and
/// `isSlotPlaying`; only the audio thread calls `render`. Commands travel through a fixed-size queue the producers
/// fill under a small lock and the render thread drains without one; the volume and the playing mask are atomics.
/// Nothing in `render` allocates, locks or touches Objective-C.
///
/// Slots: a slot is one pad. Retriggering a slot restarts it (the old voice fades out over 60 ms, the new one fades
/// in over 3 ms), so nothing clicks. Slot 8 (`previewSlot`) is the Sounds tab's preview.
///
/// Hold behaviour: a holdable sound loops (between its loop points, or the whole file) while its pad is held. On
/// release it plays on from where it is to the end of the file; only a tail longer than 1.5 s is faded (60 ms). With
/// explicit loop points the tail is the designed one after the loop (`frames - loopEnd`); a whole-file loop measures
/// what is left (`frames - pos`). A release that arrives before a quantized start is remembered and applied the
/// moment the voice starts, so a quick tap sounds the same with and without quantize.
public final class SoundPadPlayer: @unchecked Sendable {
    public static let slotCount = 8
    public static let previewSlot = 8
    static let voiceCount = 24
    static let queueCapacity = 256

    /// Fade lengths in seconds.
    static let fadeInSeconds = 0.003
    static let fadeOutSeconds = 0.060
    static let stopAllFadeSeconds = 0.005
    /// A released tail longer than this is faded instead of played out.
    static let maxNaturalTailSeconds = 1.5

    public let sampleRate: Double

    // MARK: Command queue (multi-producer under `pushLock`, single consumer: the render thread)

    private enum Kind: UInt8 { case trigger, release, stopAll }

    private struct Command {
        var kind: Kind = .stopAll
        var slot: Int = 0
        var left: UnsafePointer<Float>? = nil
        var right: UnsafePointer<Float>? = nil
        var frames: Int = 0
        var loop: Bool = false
        var loopStart: Int = 0
        var loopEnd: Int = 0
        /// Absolute frame on the player's own clock at which the voice starts (<= clock: at once).
        var startFrame: UInt64 = 0
        var gain: Float = 1
        var cueOnly: Bool = false
    }

    private let queue: UnsafeMutablePointer<Command>
    private let queueMask: Int
    private let queueHead = Atomic<Int>(0)   // next to write (producers)
    private let queueTail = Atomic<Int>(0)   // next to read (render)
    private let pushLock = NSLock()

    // MARK: Voices (render thread only)

    private struct Voice {
        var active = false
        var left: UnsafePointer<Float>? = nil
        var right: UnsafePointer<Float>? = nil
        var frames = 0
        var pos = 0
        var slot = -1
        /// Looping while held (cleared on release).
        var looping = false
        /// The pad was let go before the quantized start; the release rule is applied when the voice starts.
        var releasedEarly = false
        var loopStart = 0
        var loopEnd = 0
        var startFrame: UInt64 = 0
        var started = false
        var age = 0
        var fading = false
        var fadeGain: Float = 1
        var fadeStep: Float = 0
        var gain: Float = 1
        var cueOnly = false
        var serial: UInt64 = 0
    }

    private let voices: UnsafeMutablePointer<Voice>
    private let slotVoice: UnsafeMutablePointer<Int>   // slot (0...8) -> voice index or -1
    private var serialCounter: UInt64 = 0
    private var rtClock: UInt64 = 0
    private var rtLastVolume: Float

    private let clock = Atomic<UInt64>(0)
    private let volume: Atomic<Float>
    private let playingMask = Atomic<UInt32>(0)

    // MARK: Sample cache (non-render threads, under `cacheLock`)

    private let cacheLock = NSLock()
    private var samples: [String: SoundSample] = [:]
    private var retired: [SoundSample] = []

    public init(sampleRate: Double, volume: Float = 0.8) {
        self.sampleRate = sampleRate
        self.volume = Atomic<Float>(volume)
        rtLastVolume = volume
        queueMask = Self.queueCapacity - 1
        queue = UnsafeMutablePointer<Command>.allocate(capacity: Self.queueCapacity)
        queue.initialize(repeating: Command(), count: Self.queueCapacity)
        voices = UnsafeMutablePointer<Voice>.allocate(capacity: Self.voiceCount)
        voices.initialize(repeating: Voice(), count: Self.voiceCount)
        slotVoice = UnsafeMutablePointer<Int>.allocate(capacity: Self.slotCount + 1)
        slotVoice.initialize(repeating: -1, count: Self.slotCount + 1)
    }

    deinit {
        queue.deallocate()
        voices.deallocate()
        slotVoice.deallocate()
    }

    // MARK: Library (any non-render thread)

    /// Stores decoded audio (planar stereo at the engine rate) under `id`; replaces an earlier sound with that ID.
    /// Empty audio is ignored.
    public func install(id: String, left: [Float], right: [Float]) {
        guard !left.isEmpty, !right.isEmpty else { return }
        let sample = SoundSample(left: left, right: right)
        cacheLock.lock()
        if let old = samples[id] { retired.append(old) }   // a voice may still read it: freed with the player
        samples[id] = sample
        cacheLock.unlock()
    }

    public func isLoaded(id: String) -> Bool {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return samples[id] != nil
    }

    // MARK: Control (any non-render thread)

    public func setVolume(_ value: Float) {
        volume.store(value.isFinite ? min(max(value, 0), 1) : 0.8, ordering: .relaxed)
    }

    public var currentVolume: Float { volume.load(ordering: .relaxed) }

    /// Starts a sound on `slot` (0-7; 8 is the preview slot). Returns false when `id` isn't loaded or the slot is
    /// out of range. A holdable sound passes `loopWhileHeld`; `loopStart`/`loopEnd` (seconds) pick the loop
    /// section, both nil = the whole file.
    @discardableResult
    public func trigger(id: String, slot: Int, loopWhileHeld: Bool, startDelayFrames: Int = 0,
                        loopStart: Double? = nil, loopEnd: Double? = nil,
                        gain: Float = 1, cueOnly: Bool = false) -> Bool {
        guard (0...Self.slotCount).contains(slot) else { return false }
        cacheLock.lock()
        let sample = samples[id]
        cacheLock.unlock()
        guard let sample else { return false }
        let range = Self.loopRange(frames: sample.frames, sampleRate: sampleRate, start: loopStart, end: loopEnd)
        var command = Command()
        command.kind = .trigger
        command.slot = slot
        command.left = UnsafePointer(sample.left)
        command.right = UnsafePointer(sample.right)
        command.frames = sample.frames
        command.loop = loopWhileHeld
        command.loopStart = range.start
        command.loopEnd = range.end
        command.gain = gain
        command.cueOnly = cueOnly
        // The start is an absolute frame on this player's clock, so the time the command spends in the queue
        // does not shift a quantized start.
        command.startFrame = startDelayFrames > 0 ? clock.load(ordering: .acquiring) &+ UInt64(startDelayFrames) : 0
        return push(command)
    }

    /// The pad was let go: a looping voice leaves its loop and plays on (see the type comment).
    public func release(slot: Int) {
        guard (0...Self.slotCount).contains(slot) else { return }
        var command = Command()
        command.kind = .release
        command.slot = slot
        push(command)
    }

    /// Silences everything within 5 ms and drops any start still waiting in the queue.
    public func stopAll() {
        var command = Command()
        command.kind = .stopAll
        push(command)
        // Show the LEDs off at once; the render thread confirms on its next pass.
        playingMask.store(0, ordering: .relaxed)
    }

    /// True while the slot's voice plays (or waits for its quantized start), not while it fades out. Atomic and cheap.
    public func isSlotPlaying(_ slot: Int) -> Bool {
        guard (0...Self.slotCount).contains(slot) else { return false }
        return playingMask.load(ordering: .relaxed) & (1 << UInt32(slot)) != 0
    }

    @discardableResult
    private func push(_ command: Command) -> Bool {
        pushLock.lock()
        defer { pushLock.unlock() }
        let head = queueHead.load(ordering: .relaxed)
        let tail = queueTail.load(ordering: .acquiring)
        guard head &- tail < Self.queueCapacity else { return false }
        queue[head & queueMask] = command
        queueHead.store(head &+ 1, ordering: .releasing)
        return true
    }

    /// Frames of the loop section, validated against the file. nil points = the whole file.
    static func loopRange(frames: Int, sampleRate: Double, start: Double?, end: Double?) -> (start: Int, end: Int) {
        guard frames > 0 else { return (0, 0) }
        let s = start.flatMap { $0.isFinite ? Int(($0 * sampleRate).rounded()) : nil } ?? 0
        let e = end.flatMap { $0.isFinite ? Int(($0 * sampleRate).rounded()) : nil } ?? frames
        let lo = min(max(s, 0), frames - 1)
        let hi = min(max(e, 0), frames)
        // A loop shorter than ~1.3 ms is not a loop: use the whole file.
        guard hi - lo >= 64 else { return (0, frames) }
        return (lo, hi)
    }

    // MARK: Render (audio thread only)

    /// Renders `frameCount` frames of sound into the four buffers: the master part (before master volume and the
    /// limiter) and the cue-only part (preview on the headphone bus). Returns false, leaving the buffers untouched,
    /// when nothing is sounding, so the caller can skip mixing. Real-time safe.
    @discardableResult
    func render(frameCount: Int,
                masterLeft: UnsafeMutablePointer<Float>, masterRight: UnsafeMutablePointer<Float>,
                cueLeft: UnsafeMutablePointer<Float>, cueRight: UnsafeMutablePointer<Float>) -> Bool {
        drainCommands()

        var anyVoice = false
        for v in 0..<Self.voiceCount where voices[v].active { anyVoice = true; break }
        let targetVolume = volume.load(ordering: .relaxed)
        guard anyVoice else {
            rtClock &+= UInt64(frameCount)
            clock.store(rtClock, ordering: .releasing)
            rtLastVolume = targetVolume
            playingMask.store(0, ordering: .relaxed)
            return false
        }

        memset(masterLeft, 0, frameCount * MemoryLayout<Float>.size)
        memset(masterRight, 0, frameCount * MemoryLayout<Float>.size)
        memset(cueLeft, 0, frameCount * MemoryLayout<Float>.size)
        memset(cueRight, 0, frameCount * MemoryLayout<Float>.size)

        let chunkStart = rtClock
        let fadeInFrames = max(1, Int(Self.fadeInSeconds * sampleRate))
        let tailFrames = fadeInFrames

        for v in 0..<Self.voiceCount where voices[v].active {
            let outL = voices[v].cueOnly ? cueLeft : masterLeft
            let outR = voices[v].cueOnly ? cueRight : masterRight
            var voice = voices[v]
            var i = 0
            if !voice.started {
                // Waiting for a quantized start: skip to it (or all the way, if it is in a later chunk).
                if voice.startFrame > chunkStart {
                    let wait = Int(min(UInt64(frameCount), voice.startFrame - chunkStart))
                    if wait >= frameCount { voices[v] = voice; continue }
                    i = wait
                }
                voice.started = true
                if voice.releasedEarly { Self.applyRelease(&voice, sampleRate: sampleRate) }
            }
            guard let srcL = voice.left, let srcR = voice.right else { voice.active = false; voices[v] = voice; continue }
            while i < frameCount {
                var env: Float = 1
                if voice.age < fadeInFrames { env = Float(voice.age) / Float(fadeInFrames) }
                if !voice.looping {
                    let remaining = voice.frames - voice.pos
                    if remaining < tailFrames { env *= Float(remaining) / Float(tailFrames) }
                }
                if voice.fading {
                    voice.fadeGain -= voice.fadeStep
                    if voice.fadeGain <= 0 { voice.active = false; break }
                    env *= voice.fadeGain
                }
                let g = env * voice.gain
                outL[i] += srcL[voice.pos] * g
                outR[i] += srcR[voice.pos] * g
                voice.age += 1
                voice.pos += 1
                if voice.looping {
                    if voice.pos >= voice.loopEnd { voice.pos = voice.loopStart }
                } else if voice.pos >= voice.frames {
                    voice.active = false
                    break
                }
                i += 1
            }
            voices[v] = voice
        }

        // Sounds level, ramped across the chunk so a volume change never steps.
        let step = (targetVolume - rtLastVolume) / Float(frameCount)
        if step != 0 || targetVolume != 1 {
            var level = rtLastVolume
            for i in 0..<frameCount {
                level += step
                masterLeft[i] *= level; masterRight[i] *= level
                cueLeft[i] *= level; cueRight[i] *= level
            }
        }
        rtLastVolume = targetVolume

        rtClock &+= UInt64(frameCount)
        clock.store(rtClock, ordering: .releasing)
        publishPlayingMask()
        return true
    }

    private func publishPlayingMask() {
        var mask: UInt32 = 0
        for slot in 0...Self.slotCount {
            if let index = mappedVoice(slot), !voices[index].fading { mask |= 1 << UInt32(slot) }
        }
        playingMask.store(mask, ordering: .relaxed)
    }

    private func drainCommands() {
        var tail = queueTail.load(ordering: .relaxed)
        let head = queueHead.load(ordering: .acquiring)
        while tail != head {
            let command = queue[tail & queueMask]
            tail &+= 1
            switch command.kind {
            case .trigger: start(command)
            case .release: releaseSlot(command.slot)
            case .stopAll: stopEverything()
            }
        }
        queueTail.store(tail, ordering: .releasing)
    }

    private func start(_ command: Command) {
        let slot = command.slot
        // Restart: the old voice of this slot fades out under the new one. One that never started (it is still waiting
        // for its quantized beat) is dropped outright: fading it would still start it, doubling the hit on the beat.
        if let old = mappedVoice(slot) {
            if voices[old].started { beginFade(old, seconds: Self.fadeOutSeconds) } else { voices[old].active = false }
        }
        slotVoice[slot] = -1
        guard let index = freeVoice() else { return }
        serialCounter &+= 1
        var voice = Voice()
        voice.active = true
        voice.left = command.left
        voice.right = command.right
        voice.frames = command.frames
        voice.slot = slot
        voice.looping = command.loop
        voice.loopStart = command.loopStart
        voice.loopEnd = command.loopEnd
        voice.startFrame = command.startFrame
        voice.started = command.startFrame <= rtClock
        voice.gain = command.gain
        voice.cueOnly = command.cueOnly
        voice.serial = serialCounter
        voices[index] = voice
        slotVoice[slot] = index
    }

    private func releaseSlot(_ slot: Int) {
        guard let index = mappedVoice(slot), voices[index].looping, !voices[index].releasedEarly else { return }
        if !voices[index].started {
            // Let go before its quantized start: remember it, and apply the release when the voice starts.
            voices[index].releasedEarly = true
            return
        }
        Self.applyRelease(&voices[index], sampleRate: sampleRate)
    }

    /// Leaves the loop and plays on; a tail longer than `maxNaturalTailSeconds` is faded. Allocation-free.
    private static func applyRelease(_ voice: inout Voice, sampleRate: Double) {
        voice.looping = false
        if Double(tailFrames(frames: voice.frames, pos: voice.pos, loopEnd: voice.loopEnd)) > maxNaturalTailSeconds * sampleRate {
            startFade(&voice, seconds: fadeOutSeconds, sampleRate: sampleRate)
        }
    }

    /// The length of the tail a release leaves: the designed one after an explicit loop (`frames - loopEnd`), or what
    /// is left of the file for a whole-file loop (`frames - pos`).
    static func tailFrames(frames: Int, pos: Int, loopEnd: Int) -> Int {
        loopEnd > 0 && loopEnd < frames ? frames - loopEnd : max(0, frames - pos)
    }

    private func stopEverything() {
        for v in 0..<Self.voiceCount where voices[v].active {
            if voices[v].started { beginFade(v, seconds: Self.stopAllFadeSeconds) } else { voices[v].active = false }
        }
        for s in 0...Self.slotCount { slotVoice[s] = -1 }
    }

    /// The live voice a slot points at (a voice that ended and was reused for another slot does not count).
    private func mappedVoice(_ slot: Int) -> Int? {
        let index = slotVoice[slot]
        guard index >= 0, voices[index].active, voices[index].slot == slot else { return nil }
        return index
    }

    private func beginFade(_ index: Int, seconds: Double) {
        Self.startFade(&voices[index], seconds: seconds, sampleRate: sampleRate)
    }

    private static func startFade(_ voice: inout Voice, seconds: Double, sampleRate: Double) {
        let step = Float(1.0 / max(1.0, seconds * sampleRate))
        if voice.fading {
            voice.fadeStep = max(voice.fadeStep, step)
        } else {
            voice.fading = true
            voice.fadeGain = 1
            voice.fadeStep = step
        }
        voice.looping = false
    }

    /// An idle voice; with none, the quietest fading one, else the oldest.
    private func freeVoice() -> Int? {
        for v in 0..<Self.voiceCount where !voices[v].active { return v }
        var best: Int?
        for v in 0..<Self.voiceCount {
            guard let b = best else { best = v; continue }
            let vf = voices[v].fading, bf = voices[b].fading
            if vf != bf { if vf { best = v }; continue }
            if vf ? voices[v].fadeGain < voices[b].fadeGain : voices[v].serial < voices[b].serial { best = v }
        }
        if let best {
            let slot = voices[best].slot
            if slot >= 0, slotVoice[slot] == best { slotVoice[slot] = -1 }
        }
        return best
    }
}
