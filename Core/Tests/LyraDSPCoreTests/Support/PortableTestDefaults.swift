import Foundation
import LyraCore
@testable import LyraDSPCore

// The test-side counterpart of the Mac package's MacDefaults.swift: the initializers the tests were written against,
// wired to portable pieces (no audio device, `WAVAudioFileDecoder`, the WAV recording writer), so the tests keep
// their call sites and run on every system.

/// An output that never plays: it keeps the render callback (a test can pull audio through it) and reports running
/// between `start()` and `stop()`.
final class SilentOutputHost: AudioOutputHost, @unchecked Sendable {
    private(set) var render: AudioRenderCallback?
    private(set) var device: UInt32?
    private(set) var isRunning = false
    var onInterrupted: (@Sendable () -> Void)?

    func install(render: @escaping AudioRenderCallback) {
        if self.render == nil { self.render = render }
    }

    func start() throws { isRunning = true }
    func stop() { isRunning = false }
    func setDevice(_ id: UInt32?) throws { device = id }
}

extension DualDeckAudioEngine {
    /// An engine on two silent outputs that reads WAV files and records WAV files.
    convenience init() {
        self.init(master: SilentOutputHost(), cue: SilentOutputHost(),
                  decoder: WAVAudioFileDecoder(), recordingWriter: WAVRecordingFileWriter())
    }
}

extension LocalDeckPlayer {
    convenience init(targetSampleRate: Double = 48000) {
        self.init(targetSampleRate: targetSampleRate, decoder: WAVAudioFileDecoder())
    }

    static func decode(url: URL, targetSampleRate: Double,
                       maxDuration: Double = LocalDeckPlayer.maximumTrackDuration) async throws -> PreparedLocalTrack {
        try await decode(url: url, targetSampleRate: targetSampleRate, maxDuration: maxDuration,
                         decoder: WAVAudioFileDecoder())
    }

    static func decodePCM(url: URL, targetSampleRate: Double, maxDuration: Double) throws -> LocalDecodedBuffer {
        try decodePCM(url: url, targetSampleRate: targetSampleRate, maxDuration: maxDuration,
                      decoder: WAVAudioFileDecoder())
    }

    static func readMetadata(url: URL, timeout: Duration = .seconds(5)) async -> MetadataTags {
        await readMetadata(url: url, decoder: WAVAudioFileDecoder(), timeout: timeout)
    }
}

extension AnalysisService {
    convenience init(cueStore: CueStore, sampleRate: Double = 48_000,
                     liveEstimate: @escaping (DeckID) -> LiveBeatEstimate?,
                     liveFrame: @escaping (DeckID) -> UInt64) {
        self.init(cueStore: cueStore, sampleRate: sampleRate, decoder: WAVAudioFileDecoder(),
                  liveEstimate: liveEstimate, liveFrame: liveFrame)
    }
}

extension WaveformAnalyzer {
    init(parallelism: Int = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))) {
        self.init(parallelism: parallelism, decoder: WAVAudioFileDecoder())
    }
}

extension MixRecorder {
    convenience init(sampleRate: Double = 48000) {
        self.init(sampleRate: sampleRate, fileWriter: WAVRecordingFileWriter())
    }
}
