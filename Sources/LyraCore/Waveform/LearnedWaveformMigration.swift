import Foundation

// Overhaul ownership: E3 (wave 1). Stream waveform learning and the migration from the 360-slice
// `learnedWaveform` (waveform plan §3 "Streams"). FROZEN: `LearnedWaveformMigration.waveform(fromLegacySlices:
// duration:)` and `WaveformStreamLearner()` with its `WaveformStreamLearning` conformance. E3 owns the bodies.

public enum LearnedWaveformMigration {
    /// The legacy slice count (`CueStore` learned waveforms before the overhaul).
    public static let legacySliceCount = 360

    /// Upsamples old 360-slice learned waveforms to full resolution so nothing is lost. Placeholder: nearest
    /// slice, the slice's band values as both peak and RMS.
    public static func waveform(fromLegacySlices slices: [WaveformSlice], duration: Double) -> WaveformData {
        guard !slices.isEmpty, duration.isFinite, duration > 0 else { return .empty }
        let count = min(WaveformData.maximumColumns, Int((duration * WaveformData.columnsPerSecond).rounded(.up)))
        var bytes = [UInt8](repeating: 0, count: count * WaveformData.bytesPerColumn)
        for i in 0..<count {
            let s = slices[min(slices.count - 1, i * slices.count / max(count, 1))]
            let values = [s.low, s.low, s.mid, s.mid, s.high, s.high, s.peak, s.peak]
            for k in 0..<WaveformData.bytesPerColumn {
                bytes[i * WaveformData.bytesPerColumn + k] = WaveformData.encode(values[k])
            }
        }
        return WaveformData(duration: duration, bytes: bytes)
    }
}

/// Collects a stream's columns while it plays. Placeholder: keeps `existing` and ignores new columns.
@MainActor
public final class WaveformStreamLearner: WaveformStreamLearning {
    public private(set) var current: WaveformData?
    private var trackID: String?

    public init() {}

    public func begin(trackID: String, duration: Double, existing: WaveformData?) {
        self.trackID = trackID
        current = existing
    }

    public func record(columns: [WaveformColumn], startingAt seconds: Double) {}

    public func finish() -> WaveformData? {
        trackID = nil
        return nil
    }
}
