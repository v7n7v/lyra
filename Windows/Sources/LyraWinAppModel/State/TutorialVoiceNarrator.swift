import Foundation
import LyraCore
import LyraWinAudio
#if os(Windows)
import WinSDK
#endif

// Windows port of TutorialVoiceNarrator (AVAudioPlayer on the Mac).
//
// Narration must NOT go through the engine's master bus (it would be mixed into a recording), so it plays on
// its own: the recording (.m4a) is decoded with LyraDSP's `AVAudioFile` (Media Foundation underneath), turned
// into a 16-bit WAV in memory and handed to a `NarrationClipPlayer`. The Windows player uses winmm
// `PlaySoundW` (the default output device, completely separate from the engine's WASAPI streams).

/// A decoded narration line: 16-bit interleaved PCM in a WAV container, plus its length.
public struct NarrationClip: Sendable {
    public var wav: Data
    public var duration: TimeInterval
    public init(wav: Data, duration: TimeInterval) {
        self.wav = wav
        self.duration = duration
    }
}

/// Plays one clip at a time and returns when it finished or was stopped.
@MainActor
public protocol NarrationClipPlayer: AnyObject {
    func play(_ clip: NarrationClip) async
    func stop()
}

enum NarrationDecoder {
    /// Decodes `url` (any format the Media Foundation decoder reads) into a WAV clip; nil when it cannot be read or is empty.
    static func decode(_ url: URL) -> NarrationClip? {
        guard let stream = try? MFAudioFileDecoder().openStream(url: url, chunkFrames: 16_384) else { return nil }
        let channels = stream.channelCount
        let rate = stream.sampleRate
        let total = stream.lengthFrames
        guard total > 0, total < 48_000 * 60 * 10, channels > 0, rate > 0 else { return nil }
        var samples = [Int16]()
        samples.reserveCapacity(Int(total) * channels)
        var left = [Float](repeating: 0, count: 16_384)
        var right = [Float](repeating: 0, count: 16_384)
        while stream.framePosition < stream.lengthFrames {
            let n: Int
            do {
                n = try left.withUnsafeMutableBufferPointer { l in
                    try right.withUnsafeMutableBufferPointer { r in
                        try stream.read(frameCount: 16_384, left: l.baseAddress!, right: r.baseAddress!)
                    }
                }
            } catch { return nil }
            if n == 0 { break }
            for frame in 0..<n {
                samples.append(Int16((max(-1, min(1, left[frame])) * 32767).rounded()))
                if channels > 1 { samples.append(Int16((max(-1, min(1, right[frame])) * 32767).rounded())) }
            }
        }
        let frames = samples.count / channels
        guard frames > 0 else { return nil }
        let wav = wavData(samples: samples, channels: channels, sampleRate: Int(rate))
        return NarrationClip(wav: wav, duration: Double(frames) / rate)
    }

    /// A canonical 44-byte-header PCM WAV file.
    static func wavData(samples: [Int16], channels: Int, sampleRate: Int) -> Data {
        var data = Data()
        func u32(_ v: Int) { var x = UInt32(truncatingIfNeeded: v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func u16(_ v: Int) { var x = UInt16(truncatingIfNeeded: v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        let byteCount = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(channels)
        u32(sampleRate); u32(sampleRate * channels * 2); u16(channels * 2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(byteCount)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

#if os(Windows)
/// `PlaySoundW` from winmm, asynchronous from a buffer we keep alive. (Synchronous playback cannot be
/// interrupted from another thread: `PlaySoundW(NULL)` blocks until the sound ends.) winmm gives no
/// completion callback for this mode, so a line counts as finished when its known duration has passed.
@MainActor
public final class WinMMNarrationClipPlayer: NarrationClipPlayer {
    private var generation = 0
    private var pending: CheckedContinuation<Void, Never>?
    private var timer: Task<Void, Never>?
    /// The clip being played; winmm reads it while the sound plays, so it is freed only after a stop.
    private var buffer: UnsafeMutableRawPointer?

    public init() {}

    public func play(_ clip: NarrationClip) async {
        stop()
        generation += 1
        let mine = generation
        let size = clip.wav.count
        guard size > 44 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        clip.wav.copyBytes(to: raw.assumingMemoryBound(to: UInt8.self), count: size)
        buffer = raw
        // SND_MEMORY | SND_ASYNC | SND_NODEFAULT: play this buffer on the default output, return at once.
        guard PlaySoundW(raw.assumingMemoryBound(to: WCHAR.self), nil, DWORD(SND_MEMORY | SND_ASYNC | SND_NODEFAULT)) else {
            releaseBuffer()
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pending = continuation
            timer = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((clip.duration + 0.1) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.finish(generation: mine)
            }
        }
    }

    public func stop() {
        _ = PlaySoundW(nil, nil, 0)
        releaseBuffer()
        finish(generation: generation)
    }

    private func releaseBuffer() {
        buffer?.deallocate()
        buffer = nil
    }

    private func finish(generation finished: Int) {
        guard finished == generation, let continuation = pending else { return }
        pending = nil
        timer?.cancel()
        timer = nil
        continuation.resume()
    }
}
#endif

/// Plays the recorded Learn Lyra narration (Assets/Narration/<voice>/<id>.m4a next to the app, or the repo's
/// Assets/Narration when running unbundled). One line at a time: a new line stops the previous one.
/// No server is ever called; a line without a recording is simply skipped.
@MainActor
public final class TutorialVoiceNarrator: TutorialNarrating {
    /// The voice to read with (read on every line, so a change applies to the next line).
    var voice: () -> TutorialVoice
    private let player: any NarrationClipPlayer
    private let rootOverride: URL?
    private lazy var root: URL? = rootOverride ?? Self.narrationRoot()
    private var generation = 0

    init(voice: @escaping () -> TutorialVoice, player: (any NarrationClipPlayer)? = nil, root: URL? = nil) {
        self.voice = voice
        #if os(Windows)
        self.player = player ?? WinMMNarrationClipPlayer()
        #else
        self.player = player ?? NullNarrationClipPlayer()
        #endif
        self.rootOverride = root
    }

    public func speak(_ text: String) async {
        stopSpeaking()
        generation += 1
        let mine = generation
        guard let folder = voice().folder, let url = recording(for: text, folder: folder) else { return }
        // Decoding a few seconds of audio is quick but not free: keep it off the main actor.
        let clip = await Task.detached(priority: .userInitiated) { NarrationDecoder.decode(url) }.value
        guard let clip, mine == generation else { return }
        await player.play(clip)
    }

    public func stopSpeaking() {
        generation += 1
        player.stop()
    }

    /// Plays one sample line in `voice` (the picker's voice preview).
    public func preview(_ voice: TutorialVoice, text: String) {
        let saved = self.voice
        self.voice = { voice }
        Task { [weak self] in
            await self?.speak(text)
            self?.voice = saved
        }
    }

    private func recording(for text: String, folder: String) -> URL? {
        guard let root else { return nil }
        let url = root.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(TutorialNarration.id(for: text) + ".m4a")
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    /// The app's Narration folder, else Assets/Narration found upward from the executable or working directory.
    static func narrationRoot() -> URL? {
        let fm = FileManager.default
        var roots: [URL] = []
        if let executable = Bundle.main.executableURL { roots.append(executable.deletingLastPathComponent()) }
        roots.append(URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true))
        for start in roots {
            var directory = start.standardizedFileURL
            for _ in 0..<12 {
                for relative in ["Narration", "Assets/Narration"] {
                    let candidate = directory.appendingPathComponent(relative, isDirectory: true)
                    if fm.fileExists(atPath: candidate.path) { return candidate }
                }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }
}

#if !os(Windows)
@MainActor
final class NullNarrationClipPlayer: NarrationClipPlayer {
    func play(_ clip: NarrationClip) async {}
    func stop() {}
}
#endif
