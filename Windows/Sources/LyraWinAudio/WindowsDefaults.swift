#if os(Windows)
import Foundation
import LyraCore
import LyraDSPCore

// The Windows defaults for Core's injected file reading and recording: the same convenience initializers the Mac package
// has (`MacDefaults.swift`), passing the Media Foundation decoder or the WAV writer to Core, so call sites read alike.

public extension LocalDeckPlayer {
    /// A player that reads files with Media Foundation.
    convenience init(targetSampleRate: Double = 48000) {
        self.init(targetSampleRate: targetSampleRate, decoder: MFAudioFileDecoder())
    }

    /// `decode(url:targetSampleRate:maxDuration:decoder:)` with the Media Foundation decoder.
    static func decode(
        url: URL,
        targetSampleRate: Double,
        maxDuration: Double = LocalDeckPlayer.maximumTrackDuration
    ) async throws -> PreparedLocalTrack {
        try await decode(url: url, targetSampleRate: targetSampleRate, maxDuration: maxDuration,
                         decoder: MFAudioFileDecoder())
    }
}

public extension AnalysisService {
    /// Engine-free initializer (tests, tools) that reads files with Media Foundation.
    convenience init(cueStore: CueStore, sampleRate: Double = 48_000,
                     liveEstimate: @escaping (DeckID) -> LiveBeatEstimate?,
                     liveFrame: @escaping (DeckID) -> UInt64) {
        self.init(cueStore: cueStore, sampleRate: sampleRate, decoder: MFAudioFileDecoder(),
                  liveEstimate: liveEstimate, liveFrame: liveFrame)
    }
}

public extension WaveformAnalyzer {
    /// The analyzer the app uses (`WaveformAnalyzer()`): files read with Media Foundation.
    init(parallelism: Int = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))) {
        self.init(parallelism: parallelism, decoder: MFAudioFileDecoder())
    }
}

public extension MixRecorder {
    /// A recorder writing WAV files.
    convenience init(sampleRate: Double = 48000) {
        self.init(sampleRate: sampleRate, fileWriter: WAVRecordingFileWriter())
    }
}

public extension SoundCatalog {
    /// The sound library with Media Foundation reading the length of an imported file (Core's own reader knows WAV only).
    static func windows(resourcesDirectory: URL? = Bundle.main.resourceURL, importDirectory: URL? = nil) -> SoundCatalog {
        SoundCatalog(resourcesDirectory: resourcesDirectory, importDirectory: importDirectory,
                     durationReader: { MFAudioFileDecoder.durationSeconds(of: $0) })
    }
}
#endif
