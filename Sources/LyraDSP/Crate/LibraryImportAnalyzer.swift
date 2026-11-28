import Foundation
import LyraCore

// Overhaul ownership: E2 (wave 1). Scaffold placeholder for analysis on import (crate plan §5: BPM, key, energy and
// waveform of added files in the background, low priority, pausing while a deck loads, cached).
// FROZEN: `LibraryImportAnalyzer(analysis:waveforms:cache:)`, the `LibraryImportAnalyzing` conformance and
// `onRecordAnalyzed`. The placeholder does nothing.

@MainActor
public final class LibraryImportAnalyzer: LibraryImportAnalyzing {
    public private(set) var progress: ImportAnalysisProgress = .idle
    /// Called on the main actor for each analysed file with what was learned (E2 feeds the track index).
    public var onRecordAnalyzed: ((URL, TrackAnalysis?, WaveformData?) -> Void)?

    public let analysis: AnalysisService
    public let waveforms: any WaveformAnalyzing
    public let cache: any WaveformCaching

    public init(analysis: AnalysisService, waveforms: any WaveformAnalyzing, cache: any WaveformCaching) {
        self.analysis = analysis
        self.waveforms = waveforms
        self.cache = cache
    }

    public func enqueue(_ urls: [URL]) {}
    public func pause() { progress.isPaused = true }
    public func resume() { progress.isPaused = false }
    public func cancelAll() { progress = .idle }
}
