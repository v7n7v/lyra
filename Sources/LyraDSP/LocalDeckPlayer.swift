import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(AudioToolbox)
import AudioToolbox
#endif
#if os(Windows)
import CLyraWinAudio
#endif
import Synchronization
import LyraCore

/// Immutable decoded audio: interleaved stereo Float32 at the player's rate.
///
/// Ownership (audit #5): a player holds one +1 reference to its current buffer in `LocalDeckPlayer.currentBits`
/// and the render thread never touches the reference count, so the last release (and this `deinit`, a free of
/// up to a few GB) can never run on the CoreAudio thread. A buffer the player lets go of is parked on its retire
/// list and released by a background queue once no render is reading it.
final class LocalDecodedBuffer: @unchecked Sendable {
    /// `frameCount * 2` initialised floats (interleaved L/R). Capacity may be larger; the tail is never read.
    let samples: UnsafeMutablePointer<Float>
    let frameCount: Int
    let capacityFrames: Int

    /// Takes ownership of `samples` (allocated with `UnsafeMutablePointer<Float>.allocate`).
    init(owning samples: UnsafeMutablePointer<Float>, capacityFrames: Int, frameCount: Int) {
        self.samples = samples
        self.capacityFrames = capacityFrames
        self.frameCount = frameCount
    }

    deinit {
        samples.deallocate()
        LocalDeckPlayer.noteBufferDeinit()
    }
}

/// A decoded local track, ready to be installed on a deck (`LocalDeckPlayer.install(_:)`). Decoding is the slow
/// part and has no side effects, so it can run on any thread and a stale result can simply be dropped.
public final class PreparedLocalTrack: Sendable {
    public let overview: LocalTrackOverview
    /// The sample rate the PCM was resampled to; it must match the player it is installed on.
    public let sampleRate: Double
    let buffer: LocalDecodedBuffer

    init(overview: LocalTrackOverview, sampleRate: Double, buffer: LocalDecodedBuffer) {
        self.overview = overview
        self.sampleRate = sampleRate
        self.buffer = buffer
    }

    /// Decoded length in frames at `sampleRate`.
    public var frameCount: Int { buffer.frameCount }
}

/// Real-time safe player for local audio files.
///
/// The whole file (MP3, WAV, FLAC, M4A, AIFF — anything `AVAudioFile` can
/// read) is decoded and resampled to stereo Float32 PCM at the target sample
/// rate in memory, so `render` is a lock-free linear-interpolation read with
/// varispeed (`playbackRate` 0.5...1.5), ideal for scrubbing, hot cues and
/// looping with zero disk or decode latency on the audio thread.
public final class LocalDeckPlayer: @unchecked Sendable {

    /// Why a local file was refused.
    public enum LoadError: LocalizedError, Equatable {
        /// The file is longer than `limitSeconds` (decoding it would take too much memory).
        case tooLong(fileName: String, seconds: Double, limitSeconds: Double)

        public var errorDescription: String? {
            switch self {
            case .tooLong(let fileName, let seconds, let limit):
                return "\(fileName) is \(LoadError.format(seconds)) long; local tracks can be at most \(LoadError.format(limit))."
            }
        }

        static func format(_ seconds: Double) -> String {
            let total = max(0, Int(seconds.rounded()))
            let hours = total / 3600, minutes = (total % 3600) / 60
            if total > 0, total % 3600 == 0 { return hours == 1 ? "1 hour" : "\(hours) hours" }
            return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, total % 60)
                             : String(format: "%d:%02d", minutes, total % 60)
        }
    }

    /// Longest local file a deck accepts (audit #4). Decoded PCM costs ~23 MB per minute at 48 kHz stereo,
    /// so this bounds one deck at ~2.8 GB (a 2-hour recorded mix still loads; longer files are refused).
    public static let maximumTrackDuration: Double = 2 * 3600

    public let targetSampleRate: Double

    /// The installed buffer as `Unmanaged<LocalDecodedBuffer>` bits that own one +1 reference (0 = none).
    /// Swapped with `exchange` by `install`/`unload`; read lock-free by `render`.
    private let currentBits = Atomic<UInt>(0)
    /// Hazard pointer: the buffer bits the render thread is reading right now (0 = none). The reclaimer never
    /// releases a retired buffer while it is published here.
    private let hazardBits = Atomic<UInt>(0)
    /// Buffers taken out of `currentBits`, still owning their +1, waiting for a background release.
    private let retired = Mutex<[UInt]>([])
    private let releasedCount = Atomic<Int>(0)
    private static let reclaimQueue = DispatchQueue(label: "lyra.localdeck.reclaim", qos: .utility)
    /// Delay before a retired buffer is released; far longer than any render block. The hazard pointer is what
    /// makes the release safe; the delay keeps the reclaimer from racing a render that is mid-block.
    static let reclaimGrace: DispatchTimeInterval = .milliseconds(250)

    private let durationValue = Atomic<Double>(0)
    private let loadedFlag = Atomic<Bool>(false)
    private let playingFlag = Atomic<Bool>(false)
    private let playheadFrames = Atomic<Double>(0) // in target-rate frames
    private let rateValue = Atomic<Double>(1)
    /// Key lock (B6): when set, tempo changes keep the pitch (time-stretch) instead of varispeed.
    private let keyLockFlag = Atomic<Bool>(false)
    /// Bumped by every discontinuity the control side causes (seek, load, unload), so the render thread
    /// re-primes the time-stretcher instead of blending across the jump.
    private let discontinuityEpoch = Atomic<UInt64>(0)
    /// Render thread only. Preallocated in init.
    private let stretcher = TimeStretcher()

    /// Key lock handover (render thread only). A key-locked deck renders either with the stretcher or with
    /// varispeed; every change between them is cross-faded over `fadeFrames` so there is never a step in the
    /// waveform. Preallocated in init.
    private static let fadeFrames = 256
    private let fadeL = UnsafeMutablePointer<Float>.allocate(capacity: LocalDeckPlayer.fadeFrames)
    private let fadeR = UnsafeMutablePointer<Float>.allocate(capacity: LocalDeckPlayer.fadeFrames)
    private var modeEpoch: UInt64 = 0
    private var modeValid = false
    private var activeStretch = false
    private var fadeRemaining = 0
    private var fadeFromStretch = false
    private var rateValid = false
    private var lastRate = 1.0
    /// Latched when the rate dives (spinback, brake): varispeed so the pitch follows the dive, like a brake does.
    private var varispeedLatch = false
    private var steadySeconds = 0.0

    /// Rate falling faster than this (per second) is a brake, not a tempo ramp (blends move ~0.01/s, a spinback ~1/s).
    private static let diveSlope = 0.2
    /// Rate change below this (per second) counts as steady.
    private static let steadySlope = 0.05

    public init(targetSampleRate: Double = 48000) {
        self.targetSampleRate = targetSampleRate
        fadeL.initialize(repeating: 0, count: LocalDeckPlayer.fadeFrames)
        fadeR.initialize(repeating: 0, count: LocalDeckPlayer.fadeFrames)
    }

    deinit {
        // No render can be running here: a render holds a reference to the player.
        Self.release(currentBits.exchange(0, ordering: .sequentiallyConsistent))
        for bits in retired.withLock({ list -> [UInt] in defer { list.removeAll() }; return list }) {
            Self.release(bits)
        }
        fadeL.deallocate()
        fadeR.deallocate()
    }

    // MARK: - Loading

    /// Decodes, resamples and scans `url`, installs it and returns its waveform overview. Synchronous: blocks
    /// for the whole decode. The app decodes with `decode(url:targetSampleRate:)` off the main actor instead.
    ///
    /// - Throws: `LoadError.tooLong` for a file longer than `maxDuration`, whatever `AVAudioFile` /
    ///   `AVAudioConverter` throw for an unreadable or undecodable file, or an `NSOSStatusErrorDomain` error
    ///   for an empty file.
    public func load(url: URL, maxDuration: Double = LocalDeckPlayer.maximumTrackDuration) throws -> LocalTrackOverview {
        let pcm = try Self.decodePCM(url: url, targetSampleRate: targetSampleRate, maxDuration: maxDuration)
        let prepared = Self.makePrepared(url: url, buffer: pcm, sampleRate: targetSampleRate,
                                         tags: Self.readMetadataSync(url: url))
        install(prepared)
        return prepared.overview
    }

    /// Decodes, resamples and scans `url` without touching any player, so it is safe from any thread and a
    /// result that is no longer wanted can simply be dropped. Install it with `install(_:)`.
    ///
    /// The decode runs on the calling task's executor: call it from a detached task to keep it off the main
    /// actor. Tags (title/artist) are read concurrently, asynchronously, bounded by a 5 s wait.
    ///
    /// - Throws: as `load(url:maxDuration:)`.
    public static func decode(
        url: URL,
        targetSampleRate: Double,
        maxDuration: Double = LocalDeckPlayer.maximumTrackDuration
    ) async throws -> PreparedLocalTrack {
        async let tags = readMetadata(url: url)
        let pcm = try decodePCM(url: url, targetSampleRate: targetSampleRate, maxDuration: maxDuration)
        return makePrepared(url: url, buffer: pcm, sampleRate: targetSampleRate, tags: await tags)
    }

    /// Installs a decoded track: stops playback, swaps the audio in (lock-free for the render thread) and rewinds.
    /// The previous buffer is released later on a background queue, never on the render thread.
    public func install(_ prepared: PreparedLocalTrack) {
        precondition(prepared.sampleRate == targetSampleRate,
                     "LocalDeckPlayer: a track decoded at \(prepared.sampleRate) Hz needs a \(prepared.sampleRate) Hz player")
        let bits = UInt(bitPattern: Unmanaged.passRetained(prepared.buffer).toOpaque())
        playingFlag.store(false, ordering: .relaxed)
        retire(currentBits.exchange(bits, ordering: .sequentiallyConsistent))
        durationValue.store(prepared.overview.duration, ordering: .relaxed)
        playheadFrames.store(0, ordering: .relaxed)
        markDiscontinuity()
        loadedFlag.store(true, ordering: .relaxed)
    }

    public func unload() {
        playingFlag.store(false, ordering: .relaxed)
        retire(currentBits.exchange(0, ordering: .sequentiallyConsistent))
        durationValue.store(0, ordering: .relaxed)
        playheadFrames.store(0, ordering: .relaxed)
        markDiscontinuity()
        loadedFlag.store(false, ordering: .relaxed)
    }

    /// Decodes and resamples the whole file straight into one pre-sized buffer (audit #4: the PCM exists once,
    /// not as an array plus a copy). Refuses files longer than `maxDuration`.
    static func decodePCM(url: URL, targetSampleRate: Double, maxDuration: Double) throws -> LocalDecodedBuffer {
#if os(Windows)
        // Media Foundation decodes (and resamples) straight to interleaved stereo Float32 at the target rate.
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url])
        }
        var hr: Int32 = 0
        let rate = UInt32(targetSampleRate.rounded())
        guard let decoder = lyraWithWidePath(url, { lyra_decoder_open($0, rate, &hr) }) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFileStreamError_UnsupportedFileType), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot decode \(url.lastPathComponent) (HRESULT 0x\(String(UInt32(bitPattern: hr), radix: 16, uppercase: true)))"
            ])
        }
        defer { lyra_decoder_close(decoder) }
        var sourceRate: UInt32 = 0, sourceChannels: UInt32 = 0
        var duration100ns: Int64 = 0
        lyra_decoder_source_info(decoder, &sourceRate, &sourceChannels, &duration100ns)
        let sourceSeconds = Double(duration100ns) / 10_000_000
        if sourceSeconds > maxDuration {
            throw LoadError.tooLong(fileName: url.lastPathComponent, seconds: sourceSeconds, limitSeconds: maxDuration)
        }

        // Sized from the duration plus slack; an unknown or under-reported duration grows the buffer by a
        // quarter at a time, up to the cap.
        let chunk = 8192
        let maxFrames = Int((maxDuration * targetSampleRate).rounded(.up)) + chunk
        var capacity = sourceSeconds > 0
            ? min(maxFrames, Int((sourceSeconds * targetSampleRate).rounded(.up)) + chunk + 4096)
            : min(maxFrames, Int(targetSampleRate * 60))
        var storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
        var written = 0
        var handedOff = false
        defer { if !handedOff { storage.deallocate() } }

        while true {
            if capacity - written < chunk, capacity < maxFrames {
                let grown = min(maxFrames, max(written + chunk, capacity + capacity / 4))
                let bigger = UnsafeMutablePointer<Float>.allocate(capacity: grown * 2)
                bigger.initialize(from: storage, count: written * 2)
                storage.deallocate()
                storage = bigger
                capacity = grown
            }
            let room = min(chunk, capacity - written)
            guard room > 0 else {
                throw LoadError.tooLong(fileName: url.lastPathComponent,
                                        seconds: Double(written) / targetSampleRate,
                                        limitSeconds: maxDuration)
            }
            let frames = lyra_decoder_read(decoder, storage + written * 2, Int64(room))
            if frames < 0 {
                throw lyraWinAudioError("Decoding \(url.lastPathComponent) failed", hresult: Int32(truncatingIfNeeded: frames))
            }
            if frames == 0 { break }
            written += Int(frames)
        }

        guard written > 0 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFileStreamError_UnsupportedFileType), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: decoded zero frames from \(url.lastPathComponent)"
            ])
        }
        handedOff = true
        return LocalDecodedBuffer(owning: storage, capacityFrames: capacity, frameCount: written)
#else
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let totalFrames = file.length
        let sourceSeconds = sourceFormat.sampleRate > 0 ? Double(totalFrames) / sourceFormat.sampleRate : 0
        if sourceSeconds > maxDuration {
            throw LoadError.tooLong(fileName: url.lastPathComponent, seconds: sourceSeconds, limitSeconds: maxDuration)
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: true
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot create 48kHz stereo converter"
            ])
        }

        // Decode + resample the whole file in chunks.
        let sourceChunkFrames: AVAudioFrameCount = 8192
        let ratio = targetSampleRate / sourceFormat.sampleRate
        let outputChunkFrames = AVAudioFrameCount((Double(sourceChunkFrames) * ratio).rounded(.up)) + 2048
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceChunkFrames),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputChunkFrames) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot allocate decode buffers"
            ])
        }

        // Sized from the file length at the target rate plus room for the resampler tail; the real frame count
        // is recorded at the end. A file whose length was under-reported grows the buffer (rare), up to the cap.
        let chunk = Int(outputChunkFrames)
        let maxFrames = Int((maxDuration * targetSampleRate).rounded(.up)) + chunk
        var capacity = min(maxFrames, Int((Double(totalFrames) * ratio).rounded(.up)) + chunk + 4096)
        var storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
        var written = 0
        var handedOff = false
        defer { if !handedOff { storage.deallocate() } }

        func appendOutput() throws {
            let frames = Int(outputBuffer.frameLength)
            guard frames > 0, let channel = outputBuffer.floatChannelData?[0] else { return }
            if written + frames > capacity {
                guard written + frames <= maxFrames else {
                    throw LoadError.tooLong(fileName: url.lastPathComponent,
                                            seconds: Double(written + frames) / targetSampleRate,
                                            limitSeconds: maxDuration)
                }
                let grown = min(maxFrames, max(written + frames, capacity + capacity / 4))
                let bigger = UnsafeMutablePointer<Float>.allocate(capacity: grown * 2)
                bigger.initialize(from: storage, count: written * 2)
                storage.deallocate()
                storage = bigger
                capacity = grown
            }
            (storage + written * 2).initialize(from: channel, count: frames * 2)
            written += frames
        }

        // Feed the converter one chunk per call. Between chunks the input block
        // reports `.noDataNow` (NOT `.endOfStream`, which would latch the
        // converter's end state and silently drop every later chunk when
        // resampling, e.g. 44.1 kHz MP3s). Reads are bounded by the file length
        // because `AVAudioFile.read` throws when asked to read at EOF.
        while file.framePosition < totalFrames {
            let remaining = totalFrames - file.framePosition
            try file.read(into: sourceBuffer, frameCount: AVAudioFrameCount(min(Int64(sourceChunkFrames), remaining)))
            if sourceBuffer.frameLength == 0 { break }

            var handedOver = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if handedOver {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                handedOver = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }
            if status == .error, let conversionError { throw conversionError }
            try appendOutput()
        }

        // Drain the resampler tail.
        while true {
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error, let conversionError { throw conversionError }
            try appendOutput()
            if status == .endOfStream || outputBuffer.frameLength == 0 { break }
        }

        guard written > 0 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFileStreamError_UnsupportedFileType), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: decoded zero frames from \(url.lastPathComponent)"
            ])
        }
        handedOff = true
        return LocalDecodedBuffer(owning: storage, capacityFrames: capacity, frameCount: written)
#endif
    }

    private static func makePrepared(url: URL, buffer: LocalDecodedBuffer, sampleRate: Double,
                                     tags: MetadataTags) -> PreparedLocalTrack {
        let frameCount = buffer.frameCount
        let durationSeconds = Double(frameCount) / sampleRate
        // Overview: ~600 three-band columns + rough BPM, from the mono mix. This is the coarse first picture the lane
        // shows while `WaveformAnalyzer` makes the full-resolution waveform (150 columns/s, LR4 bands) in the background.
        let analysis = analyze(
            interleaved: UnsafeBufferPointer(start: buffer.samples, count: frameCount * 2),
            frameCount: frameCount,
            sampleRate: sampleRate,
            columnCount: 600
        )
        let overview = LocalTrackOverview(
            path: url.path,
            title: tags.title.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent,
            artist: tags.artist ?? "",
            duration: durationSeconds,
            slices: analysis.slices,
            estimatedBPM: analysis.bpm
        )
        return PreparedLocalTrack(overview: overview, sampleRate: sampleRate, buffer: buffer)
    }

    // MARK: - Buffer reclamation (control threads and the reclaim queue; never the render thread)

    private static func release(_ bits: UInt) {
        guard bits != 0, let raw = UnsafeRawPointer(bitPattern: bits) else { return }
        Unmanaged<LocalDecodedBuffer>.fromOpaque(raw).release()
    }

    private func retire(_ bits: UInt) {
        guard bits != 0 else { return }
        retired.withLock { $0.append(bits) }
        scheduleReclaim()
    }

    private func scheduleReclaim() {
        Self.reclaimQueue.asyncAfter(deadline: .now() + Self.reclaimGrace) { [weak self] in
            self?.reclaimRetired()
        }
    }

    /// Releases every retired buffer the render thread is not reading and reschedules itself for one it is.
    /// Runs on the reclaim queue (tests also call it directly).
    func reclaimRetired() {
        // Snapshot first, THEN read the hazard: every buffer in the snapshot left `currentBits` before the
        // snapshot was taken, so a render still reading one has it published in `hazardBits` (see `render`).
        let snapshot = retired.withLock { list -> [UInt] in defer { list.removeAll() }; return list }
        guard !snapshot.isEmpty else { return }
        let hazard = hazardBits.load(ordering: .sequentiallyConsistent)
        var kept: [UInt] = []
        for bits in snapshot {
            if bits == hazard {
                kept.append(bits)
            } else {
                Self.release(bits)
                releasedCount.add(1, ordering: .relaxed)
            }
        }
        if !kept.isEmpty {
            retired.withLock { $0.append(contentsOf: kept) }
            scheduleReclaim()
        }
    }

    /// Test hooks: buffers waiting for their release, and buffers this player has released so far.
    var retiredBufferCount: Int { retired.withLock { $0.count } }
    var releasedBufferCount: Int { releasedCount.load(ordering: .relaxed) }

    /// Test hook: called whenever a decoded buffer is deallocated (on the thread that deallocates it).
    static let bufferDeinitObserver = Mutex<(@Sendable () -> Void)?>(nil)

    static func noteBufferDeinit() {
        if let observer = bufferDeinitObserver.withLock({ $0 }) { observer() }
    }

    /// Test hook: a copy of the installed PCM (interleaved stereo). Not for use while another thread installs.
    func debugDecodedSamples() -> [Float] {
        let bits = currentBits.load(ordering: .sequentiallyConsistent)
        guard bits != 0, let raw = UnsafeRawPointer(bitPattern: bits) else { return [] }
        let buffer = Unmanaged<LocalDecodedBuffer>.fromOpaque(raw).takeUnretainedValue()
        return Array(UnsafeBufferPointer(start: buffer.samples, count: buffer.frameCount * 2))
    }

    // MARK: - Transport state

    public var isLoaded: Bool { loadedFlag.load(ordering: .relaxed) }

    public var isPlaying: Bool {
        get { playingFlag.load(ordering: .relaxed) }
        set { playingFlag.store(newValue && isLoaded, ordering: .relaxed) }
    }

    public var currentTime: Double {
        playheadFrames.load(ordering: .relaxed) / targetSampleRate
    }

    public var duration: Double { durationValue.load(ordering: .relaxed) }

    /// Varispeed playback rate, clamped to 0.1...1.5 (the low end exists so the
    /// transition scheduler can automate spinbacks and brakes).
    public var playbackRate: Double {
        get { rateValue.load(ordering: .relaxed) }
        set { rateValue.store(min(1.5, max(0.1, newValue)), ordering: .relaxed) }
    }

    /// Key lock: keep the pitch when `playbackRate` is not 1 (time-stretch, `TimeStretcher`) instead of varispeed.
    /// Off by default, so a deck sounds exactly as it always did until it is turned on. Applies to rates from
    /// `TimeStretcher.minimumRate` up; below that, or while the rate is diving (spinbacks, brakes), the deck
    /// stays varispeed on purpose so the pitch follows the dive. Every switch between the two is cross-faded.
    /// Safe from any thread; takes effect on the next render block and is seamless (the stretcher is primed on
    /// the playhead).
    public var keyLockEnabled: Bool {
        get { keyLockFlag.load(ordering: .relaxed) }
        set { keyLockFlag.store(newValue, ordering: .relaxed) }
    }

    public func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), duration)
        playheadFrames.store(clamped * targetSampleRate, ordering: .relaxed)
        markDiscontinuity()
    }

    private func markDiscontinuity() {
        _ = discontinuityEpoch.add(1, ordering: .relaxed)
    }

    // MARK: - Rendering (real-time safe)

    /// Renders `frameCount` stereo frames into `left`/`right`.
    ///
    /// Lock-free, allocation-free and free of reference counting: the current
    /// buffer is pinned with a hazard pointer, so a concurrent `install` or
    /// `unload` can never make this thread free it. Output is silence when
    /// unloaded, paused, or past the end (which also clears `isPlaying`).
    /// Position advances by `playbackRate` per frame with linear
    /// interpolation between source samples.
    public func render(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        let bits = pinCurrentBuffer()
        defer { unpinBuffer() }

        var samplesPointer: UnsafeMutablePointer<Float>?
        var bufferFrames = 0
        if bits != 0, let raw = UnsafeRawPointer(bitPattern: bits) {
            // `_withUnsafeGuaranteedRef`: no retain/release, so no chance of a last release on this thread.
            Unmanaged<LocalDecodedBuffer>.fromOpaque(raw)._withUnsafeGuaranteedRef { buffer in
                samplesPointer = buffer.samples
                bufferFrames = buffer.frameCount
            }
        }

        guard let samples = samplesPointer, bufferFrames > 0, playingFlag.load(ordering: .relaxed) else {
            modeValid = false
            rateValid = false
            fadeRemaining = 0
            fillZero(left, frameCount: frameCount)
            fillZero(right, frameCount: frameCount)
            return
        }

        let totalFrames = bufferFrames
        let rate = rateValue.load(ordering: .relaxed)
        let startPosition = playheadFrames.load(ordering: .relaxed)
        var position = startPosition
        let keyLock = keyLockFlag.load(ordering: .relaxed)
        let epoch = discontinuityEpoch.load(ordering: .relaxed)

        // A seek, load or unload is a real discontinuity: forget rate history and any pending fade.
        if modeEpoch != epoch {
            modeEpoch = epoch
            modeValid = false
            rateValid = false
            varispeedLatch = false
            steadySeconds = 0
            fadeRemaining = 0
        }

        // Dive detection: a key-locked deck whose rate falls like a brake hands over to varispeed at the start of
        // the dive, so the pitch glides down from where it was instead of jumping an octave at the stretcher floor.
        if !keyLock {
            varispeedLatch = false
            steadySeconds = 0
        } else if rateValid {
            let blockSeconds = Double(frameCount) / targetSampleRate
            let change = rate - lastRate
            if -change / blockSeconds > Self.diveSlope || rate < TimeStretcher.minimumRate {
                varispeedLatch = true
                steadySeconds = 0
            } else if abs(change) / blockSeconds < Self.steadySlope {
                steadySeconds += blockSeconds
            } else {
                steadySeconds = 0
            }
            if varispeedLatch && rate >= TimeStretcher.minimumRate
                && (steadySeconds >= 0.25 || (rate >= 0.9 && steadySeconds >= 0.05)) {
                varispeedLatch = false
            }
        }
        lastRate = rate
        rateValid = true

        let wantStretch = keyLock && !varispeedLatch && rate >= TimeStretcher.minimumRate
        if !modeValid {
            activeStretch = wantStretch
            modeValid = true
        } else if fadeRemaining == 0 && wantStretch != activeStretch {
            fadeFromStretch = activeStretch
            fadeRemaining = Self.fadeFrames
            activeStretch = wantStretch
        }

        // Main path (the mode we are switching to, or staying in).
        let produced: Int
        if activeStretch {
            if !stretcher.isPrimed || stretcher.seenEpoch != epoch {
                stretcher.reset()
                stretcher.seenEpoch = epoch
            }
            produced = stretcher.render(source: samples, sourceFrames: totalFrames, position: &position,
                                        rate: rate, left: left, right: right, frameCount: frameCount)
        } else {
            produced = renderVarispeed(samples: samples, totalFrames: totalFrames, position: &position,
                                       rate: rate, left: left, right: right, frameCount: frameCount)
        }
        if produced < frameCount {
            if position >= Double(totalFrames) {
                playingFlag.store(false, ordering: .relaxed)
                position = Double(totalFrames)
            }
            fillZero(left + produced, frameCount: frameCount - produced)
            fillZero(right + produced, frameCount: frameCount - produced)
        }

        // Handover: render the path we are leaving from the same playhead and cross-fade into the new one.
        if fadeRemaining > 0 {
            let count = min(fadeRemaining, frameCount)
            var fadePosition = startPosition
            let fadeProduced: Int
            if fadeFromStretch {
                fadeProduced = stretcher.render(source: samples, sourceFrames: totalFrames, position: &fadePosition,
                                                rate: rate, left: fadeL, right: fadeR, frameCount: count)
            } else {
                fadeProduced = renderVarispeed(samples: samples, totalFrames: totalFrames, position: &fadePosition,
                                               rate: rate, left: fadeL, right: fadeR, frameCount: count)
            }
            if fadeProduced < count {
                fillZero(fadeL + fadeProduced, frameCount: count - fadeProduced)
                fillZero(fadeR + fadeProduced, frameCount: count - fadeProduced)
            }
            let done = Self.fadeFrames - fadeRemaining
            let step = 1 / Float(Self.fadeFrames)
            var weight = Float(done + 1) * step
            for index in 0..<count {
                left[index] = left[index] * weight + fadeL[index] * (1 - weight)
                right[index] = right[index] * weight + fadeR[index] * (1 - weight)
                weight += step
            }
            fadeRemaining -= count
        }
        // Varispeed with no fade pending: drop the stretcher so key lock re-primes on the playhead next time.
        if !activeStretch && fadeRemaining == 0 && stretcher.isPrimed { stretcher.reset() }

        playheadFrames.store(position, ordering: .relaxed)
    }

    /// Pins the current buffer for the render thread (audit #5) and returns its bits (0 = none): publishes it
    /// as the hazard, then confirms it is still current. A swap after the confirmation leaves it on the retire
    /// list, where the reclaimer skips it until `unpinBuffer()`. Lock-free; loops only while a swap races it.
    @inline(__always)
    private func pinCurrentBuffer() -> UInt {
        var bits = currentBits.load(ordering: .sequentiallyConsistent)
        while true {
            hazardBits.store(bits, ordering: .sequentiallyConsistent)
            let confirmed = currentBits.load(ordering: .sequentiallyConsistent)
            if confirmed == bits { return bits }
            bits = confirmed
        }
    }

    @inline(__always)
    private func unpinBuffer() {
        hazardBits.store(0, ordering: .releasing)
    }

    /// Test hook: runs `body` with the current buffer pinned exactly as `render` pins it.
    func debugWhileRenderPinned(_ body: () -> Void) {
        _ = pinCurrentBuffer()
        defer { unpinBuffer() }
        body()
    }

    /// Linear-interpolation varispeed read. Returns frames produced; fewer than `frameCount` only at the end.
    private func renderVarispeed(
        samples: UnsafeMutablePointer<Float>,
        totalFrames: Int,
        position: inout Double,
        rate: Double,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Int {
        var frame = 0
        while frame < frameCount {
            if position >= Double(totalFrames) { break }
            let index = Int(position)
            let fraction = Float(position - Double(index))
            let next = min(index + 1, totalFrames - 1)
            let inverse = 1 - fraction
            left[frame] = samples[index * 2] * inverse + samples[next * 2] * fraction
            right[frame] = samples[index * 2 + 1] * inverse + samples[next * 2 + 1] * fraction
            position += rate
            frame += 1
        }
        return frame
    }

    private func fillZero(_ pointer: UnsafeMutablePointer<Float>, frameCount: Int) {
        for index in 0..<frameCount { pointer[index] = 0 }
    }

    // MARK: - Overview analysis

    /// Three-band overview columns plus a rough autocorrelation BPM estimate.
    ///
    /// Band split is deliberately approximate: a one-pole low-pass at
    /// ~200 Hz gives `low`, a second at ~4 kHz separates `mid` from `high`.
    private static func analyze(
        interleaved: UnsafeBufferPointer<Float>,
        frameCount: Int,
        sampleRate: Double,
        columnCount: Int
    ) -> (slices: [WaveformSlice], bpm: Double) {
        let columns = max(1, min(columnCount, frameCount))
        let framesPerColumn = Double(frameCount) / Double(columns)

        var slices: [WaveformSlice] = []
        slices.reserveCapacity(columns)
        var envelope: [Float] = []
        envelope.reserveCapacity(columns)

        let lowAlpha = Float(1 - exp(-2 * Double.pi * 200 / sampleRate))
        let highAlpha = Float(1 - exp(-2 * Double.pi * 4000 / sampleRate))
        var lowState: Float = 0
        var midState: Float = 0
        var maxRMS: Float = 0.0001

        var raw: [(low: Float, mid: Float, high: Float, peak: Float, rms: Float)] = []
        raw.reserveCapacity(columns)

        for column in 0..<columns {
            let start = Int(Double(column) * framesPerColumn)
            let end = min(frameCount, max(start + 1, Int(Double(column + 1) * framesPerColumn)))
            var lowSquares: Float = 0
            var midSquares: Float = 0
            var highSquares: Float = 0
            var totalSquares: Float = 0
            var peak: Float = 0
            for index in start..<end {
                let mono = (interleaved[index * 2] + interleaved[index * 2 + 1]) * 0.5
                lowState += lowAlpha * (mono - lowState)
                midState += highAlpha * (mono - midState)
                let low = lowState
                let mid = midState - lowState
                let high = mono - midState
                lowSquares += low * low
                midSquares += mid * mid
                highSquares += high * high
                totalSquares += mono * mono
                peak = max(peak, abs(mono))
            }
            let count = Float(max(1, end - start))
            let rms = sqrtf(totalSquares / count)
            maxRMS = max(maxRMS, rms)
            raw.append((
                low: sqrtf(lowSquares / count),
                mid: sqrtf(midSquares / count),
                high: sqrtf(highSquares / count),
                peak: peak,
                rms: rms
            ))
        }

        for entry in raw {
            slices.append(WaveformSlice(
                low: min(1, entry.low / maxRMS),
                mid: min(1, entry.mid / maxRMS),
                high: min(1, entry.high / maxRMS),
                peak: min(1, entry.peak)
            ))
            envelope.append(entry.rms)
        }

        return (slices, estimateTempo(interleaved: interleaved, frameCount: frameCount, sampleRate: sampleRate))
    }

    /// Tempo estimate from a ~94 Hz onset envelope (kick-weighted log-energy
    /// flux), autocorrelated over 60–200 BPM with sub-hop peak interpolation,
    /// then folded into the usual DJ range (85–175 BPM). Returns 0 when the
    /// track is too short or has no periodic onsets.
    static func estimateTempo(interleaved: [Float], frameCount: Int, sampleRate: Double) -> Double {
        interleaved.withUnsafeBufferPointer {
            estimateTempo(interleaved: $0, frameCount: frameCount, sampleRate: sampleRate)
        }
    }

    static func estimateTempo(interleaved: UnsafeBufferPointer<Float>, frameCount: Int, sampleRate: Double) -> Double {
        let hop = 512
        let hops = frameCount / hop
        guard hops > 256, sampleRate > 0 else { return 0 }

        let lowAlpha = Float(1 - exp(-2 * Double.pi * 150 / sampleRate))
        var lowState: Float = 0
        var lowLog = [Float](repeating: 0, count: hops)
        var fullLog = [Float](repeating: 0, count: hops)
        for h in 0..<hops {
            var lowEnergy: Float = 0
            var fullEnergy: Float = 0
            for frame in (h * hop)..<((h + 1) * hop) {
                let mono = (interleaved[frame * 2] + interleaved[frame * 2 + 1]) * 0.5
                lowState += lowAlpha * (mono - lowState)
                lowEnergy += lowState * lowState
                fullEnergy += mono * mono
            }
            lowLog[h] = logf(1 + 1000 * lowEnergy / Float(hop))
            fullLog[h] = logf(1 + 1000 * fullEnergy / Float(hop))
        }

        var onset = [Float](repeating: 0, count: hops)
        for h in 1..<hops {
            onset[h] = max(0, lowLog[h] - lowLog[h - 1]) + 0.5 * max(0, fullLog[h] - fullLog[h - 1])
        }
        let mean = onset.reduce(0, +) / Float(hops)
        for h in 0..<hops { onset[h] -= mean }

        let hopSeconds = Double(hop) / sampleRate
        let minLag = max(2, Int((60.0 / 200.0) / hopSeconds))
        let maxLag = min(hops / 2, Int((60.0 / 60.0) / hopSeconds) + 1)
        guard maxLag > minLag + 2 else { return 0 }

        var scores = [Float](repeating: 0, count: maxLag + 2)
        onset.withUnsafeBufferPointer { o in
            for lag in (minLag - 1)...(maxLag + 1) {
                var sum: Float = 0
                for i in 0..<(hops - lag) { sum += o[i] * o[i + lag] }
                scores[lag] = sum / Float(hops - lag)
            }
        }
        var bestLag = minLag
        for lag in minLag...maxLag where scores[lag] > scores[bestLag] { bestLag = lag }
        guard scores[bestLag] > 0 else { return 0 }

        // Parabolic interpolation around the peak for sub-hop precision.
        let left = scores[bestLag - 1], centre = scores[bestLag], right = scores[bestLag + 1]
        let denominator = left - 2 * centre + right
        let offset = denominator != 0 ? Double(0.5 * (left - right) / denominator) : 0
        var bpm = 60.0 / ((Double(bestLag) + max(-0.5, min(0.5, offset))) * hopSeconds)
        while bpm < 85 { bpm *= 2 }
        while bpm >= 175 { bpm /= 2 }
        return (bpm * 10).rounded() / 10
    }

    // MARK: - Metadata

    /// Title/artist tags; nil when absent (callers fall back to the file name and an empty artist).
    struct MetadataTags: Sendable, Equatable {
        var title: String?
        var artist: String?
    }

    /// Title/artist from AVAsset common metadata (ID3, iTunes, ...), loaded asynchronously and bounded by
    /// `timeout`. Never blocks a thread: no semaphore, the wait is a suspension. Empty tags on timeout or
    /// cancellation (the asset load itself is left to finish in the background, as before).
    static func readMetadata(url: URL, timeout: Duration = .seconds(5)) async -> MetadataTags {
        let gate = TagGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<MetadataTags, Never>) in
                guard gate.wait(continuation) else { return }   // already cancelled: resumed with empty tags
                let timer = Task {
                    try? await Task.sleep(for: timeout)
                    gate.finish(MetadataTags())
                }
                Task {
                    let tags = await loadCommonTags(url: url)
                    timer.cancel()
                    gate.finish(tags)
                }
            }
        } onCancel: {
            gate.finish(MetadataTags())
        }
    }

    private static func loadCommonTags(url: URL) async -> MetadataTags {
#if os(Windows)
        return readMetadataSync(url: url)
#else
        var tags = MetadataTags()
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else { return tags }
        for item in items {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyTitle {
                tags.title = try? await item.load(.stringValue)
            } else if key == .commonKeyArtist {
                tags.artist = try? await item.load(.stringValue)
            }
        }
        return tags
#endif
    }

    /// Synchronous title/artist for the synchronous `load(url:)`: AudioToolbox's info dictionary (ID3 and the
    /// container's own tags), which reads the file directly instead of waiting on a task.
    static func readMetadataSync(url: URL) -> MetadataTags {
#if os(Windows)
        var title = [CChar](repeating: 0, count: 1024)
        var artist = [CChar](repeating: 0, count: 1024)
        let status = lyraWithWidePath(url) { lyra_read_tags($0, &title, 1024, &artist, 1024) }
        guard status >= 0 else { return MetadataTags() }
        let titleText = title.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let artistText = artist.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return MetadataTags(title: titleText.isEmpty ? nil : titleText, artist: artistText.isEmpty ? nil : artistText)
#else
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else { return MetadataTags() }
        defer { AudioFileClose(fileID) }
        var info: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioFileGetProperty(fileID, kAudioFilePropertyInfoDictionary, &size, &info) == noErr,
              let dictionary = info?.takeRetainedValue() as? [String: Any] else { return MetadataTags() }
        return MetadataTags(title: dictionary[kAFInfoDictionary_Title] as? String,
                            artist: dictionary[kAFInfoDictionary_Artist] as? String)
#endif
    }

    /// One-shot hand-off of the tags to a continuation: the first `finish` wins, whether it comes before or
    /// after the continuation is installed.
    private final class TagGate: Sendable {
        private enum State {
            case idle(MetadataTags?)
            case waiting(CheckedContinuation<MetadataTags, Never>)
            case done
        }
        private let state = Mutex<State>(.idle(nil))

        /// Installs the continuation; resumes it at once (and returns false) when a result is already in.
        func wait(_ continuation: CheckedContinuation<MetadataTags, Never>) -> Bool {
            let early: MetadataTags? = state.withLock { state in
                guard case .idle(let result) = state else { return nil }
                if let result {
                    state = .done
                    return result
                }
                state = .waiting(continuation)
                return nil
            }
            guard let early else { return true }
            continuation.resume(returning: early)
            return false
        }

        func finish(_ tags: MetadataTags) {
            let continuation: CheckedContinuation<MetadataTags, Never>? = state.withLock { state in
                switch state {
                case .idle(nil):
                    state = .idle(tags)
                    return nil
                case .waiting(let continuation):
                    state = .done
                    return continuation
                case .idle, .done:
                    return nil
                }
            }
            continuation?.resume(returning: tags)
        }
    }
}
