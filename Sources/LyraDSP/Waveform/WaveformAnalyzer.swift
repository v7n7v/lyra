import Foundation
import LyraCore

// Overhaul ownership: E3 (wave 1). Scaffold placeholder for the full-resolution analysis (waveform plan §3 Analysis:
// LR4 250 Hz / 2.5 kHz bands, peak + RMS per band at 150 columns per second, background chunks, < 1 s for a
// 4-minute song on an M1). FROZEN: `WaveformAnalyzer()`, the `WaveformAnalyzing` conformance,
// `WaveformAnalysisError`, `WaveformAnalyzer.cacheKey(for:)`.

public enum WaveformAnalysisError: Error, Equatable, Sendable {
    case unreadable
    case cancelled
    case notImplemented
}

public struct WaveformAnalyzer: WaveformAnalyzing {
    public init() {}

    /// Placeholder: not built yet (the decks keep using the 600-column overview from `LocalDeckPlayer`).
    public func analyze(fileURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> WaveformData {
        throw WaveformAnalysisError.notImplemented
    }

    /// The cache key of a file (size + modification time; E3 adds the content hash). Nil when unreadable.
    public static func cacheKey(for fileURL: URL) -> WaveformCacheKey? {
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        return WaveformCacheKey(contentHash: "", byteSize: Int64(size),
                                modificationTime: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }
}
