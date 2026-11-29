import Foundation
import LyraCore
import LyraDSPCore

// The Mac defaults for Core's injected file reading and recording: the initializers and functions the app (and the
// Mac tests) called before the split, now passing the AVFoundation decoder or the AVAudioFile writer to Core.

public extension LocalDeckPlayer {
    /// A player that reads files with AVFoundation.
    convenience init(targetSampleRate: Double = 48000) {
        self.init(targetSampleRate: targetSampleRate, decoder: AVFoundationAudioFileDecoder())
    }

    /// `decode(url:targetSampleRate:maxDuration:decoder:)` with the AVFoundation decoder.
    static func decode(
        url: URL,
        targetSampleRate: Double,
        maxDuration: Double = LocalDeckPlayer.maximumTrackDuration
    ) async throws -> PreparedLocalTrack {
        try await decode(url: url, targetSampleRate: targetSampleRate, maxDuration: maxDuration,
                         decoder: AVFoundationAudioFileDecoder())
    }
}

public extension AnalysisService {
    /// Engine-free initializer (tests, tools) that reads files with AVFoundation.
    convenience init(cueStore: CueStore, sampleRate: Double = 48_000,
                     liveEstimate: @escaping (DeckID) -> LiveBeatEstimate?,
                     liveFrame: @escaping (DeckID) -> UInt64) {
        self.init(cueStore: cueStore, sampleRate: sampleRate, decoder: AVFoundationAudioFileDecoder(),
                  liveEstimate: liveEstimate, liveFrame: liveFrame)
    }
}

public extension WaveformAnalyzer {
    /// The analyzer the app uses (`WaveformAnalyzer()`): files read with AVFoundation.
    init(parallelism: Int = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))) {
        self.init(parallelism: parallelism, decoder: AVFoundationAudioFileDecoder())
    }
}

public extension MixRecorder {
    /// A recorder writing `AVAudioFile`s.
    convenience init(sampleRate: Double = 48000) {
        self.init(sampleRate: sampleRate, fileWriter: AVAudioFileRecordingWriter())
    }
}
