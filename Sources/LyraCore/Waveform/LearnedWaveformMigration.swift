import Foundation

// Overhaul ownership: E3 (wave 1). Stream waveform learning and the migration from the 360-slice
// `learnedWaveform` (waveform plan §3 "Streams"). FROZEN: `LearnedWaveformMigration.waveform(fromLegacySlices:
// duration:)` and `WaveformStreamLearner()` with its `WaveformStreamLearning` conformance.

public enum LearnedWaveformMigration {
    /// The legacy slice count (`CueStore` learned waveforms before the overhaul).
    public static let legacySliceCount = 360
    /// Crest factor assumed when a band's energy has to stand in for its peak (+3 dB).
    static let legacyPeakFactor: Float = 1.41

    /// Upsamples old 360-slice learned waveforms to full resolution so nothing is lost.
    ///
    /// Slice values were smoothed band energies, so each becomes that band's RMS (`slice.mid` is the mid band's
    /// RMS) and its peak is estimated 3 dB above it; the slice's own `peak` is the overall peak. Between two
    /// learned slices the values are interpolated linearly (a slice is centred on its time span), so the old
    /// waveform does not look like 360 steps; next to a gap (a part that was never heard) the nearest slice is
    /// used and the gap stays silent.
    public static func waveform(fromLegacySlices slices: [WaveformSlice], duration: Double) -> WaveformData {
        guard !slices.isEmpty, duration.isFinite, duration > 0 else { return .empty }
        let count = min(WaveformData.maximumColumns, Int((duration * WaveformData.columnsPerSecond).rounded(.up)))
        guard count > 0 else { return .empty }
        let n = slices.count
        func learned(_ s: WaveformSlice) -> Bool { s.peak >= 0.005 || s.low > 0 || s.mid > 0 || s.high > 0 }
        var bytes = [UInt8](repeating: 0, count: count * WaveformData.bytesPerColumn)
        for i in 0..<count {
            // Position in slice units, 0 at the centre of slice 0.
            let position = (Double(i) + 0.5) / Double(count) * Double(n) - 0.5
            let lower = min(n - 1, max(0, Int(position.rounded(.down))))
            let upper = min(n - 1, lower + 1)
            let nearest = min(n - 1, max(0, Int(position.rounded())))
            let a = slices[lower], b = slices[upper]
            let s: WaveformSlice
            if learned(a), learned(b), lower != upper, position > 0 {
                let t = Float(min(1, max(0, position - Double(lower))))
                s = WaveformSlice(low: a.low + (b.low - a.low) * t, mid: a.mid + (b.mid - a.mid) * t,
                                  high: a.high + (b.high - a.high) * t, peak: a.peak + (b.peak - a.peak) * t)
            } else {
                s = slices[nearest]
            }
            guard learned(s) else { continue }
            let low = max(0, s.low), mid = max(0, s.mid), high = max(0, s.high)
            let peak = max(0, s.peak)
            let rms = min(1, (low * low + mid * mid + high * high).squareRoot())
            let o = i * WaveformData.bytesPerColumn
            bytes[o] = WaveformData.encode(min(1, low * legacyPeakFactor))
            bytes[o + 1] = WaveformData.encode(low)
            bytes[o + 2] = WaveformData.encode(min(1, mid * legacyPeakFactor))
            bytes[o + 3] = WaveformData.encode(mid)
            bytes[o + 4] = WaveformData.encode(min(1, high * legacyPeakFactor))
            bytes[o + 5] = WaveformData.encode(high)
            bytes[o + 6] = WaveformData.encode(max(peak, rms))
            bytes[o + 7] = WaveformData.encode(rms)
        }
        return WaveformData(duration: duration, bytes: bytes)
    }

    /// The 360-slice summary of a full-resolution waveform, in the legacy scale (band RMS relative to the loudest
    /// RMS in the song, overall peak as is). It keeps the old overview views and `TrackMemory.hasLearnedWaveform`
    /// working, and costs 360 slices in the library file instead of the whole waveform.
    public static func legacySlices(from waveform: WaveformData, count: Int = legacySliceCount) -> [WaveformSlice] {
        guard !waveform.isEmpty, count > 0 else { return [] }
        let columns = waveform.overview(pixels: count)
        var maxRMS: Float = 0.0001
        for c in columns { maxRMS = max(maxRMS, WaveformData.decode(c.rms)) }
        return columns.map { c in
            WaveformSlice(low: min(1, WaveformData.decode(c.lowRMS) / maxRMS),
                          mid: min(1, WaveformData.decode(c.midRMS) / maxRMS),
                          high: min(1, WaveformData.decode(c.highRMS) / maxRMS),
                          peak: min(1, WaveformData.decode(c.peak)))
        }
    }
}

/// Collects a stream's columns while it plays and merges them with what an earlier listen learned. A column
/// that was never heard stays silent; hearing a position again replaces its column (never with silence, so a
/// pause or a buffering gap cannot erase good data).
@MainActor
public final class WaveformStreamLearner: WaveformStreamLearning {
    private var trackID: String?
    private var bytes: [UInt8] = []
    private var filled: [Bool] = []
    private var duration: Double = 0
    private var changed = false          // something was learned since `begin`
    private var stale = true             // `cache` no longer matches `bytes`
    private var cache: WaveformData?
    /// Mip levels 1... of `bytes`, kept up to date incrementally: a publish rebuilds only the columns over the range
    /// heard since the last one (`dirty`), so it costs a few hundred columns, not the whole song.
    private var mips: [[UInt8]] = []
    /// Base columns changed since `cache` was built.
    private var dirty: Range<Int>?
    /// The column count changed (begin, a grown stream): the next build is a full one.
    private var structureChanged = true

    public init() {}

    /// The track being learned (nil before `begin` and after `finish`).
    public var activeTrackID: String? { trackID }

    /// Fraction of the song heard so far, 0…1.
    public var coverage: Double {
        guard !filled.isEmpty else { return 0 }
        return Double(filled.reduce(0) { $0 + ($1 ? 1 : 0) }) / Double(filled.count)
    }

    public var current: WaveformData? {
        guard trackID != nil else { return nil }
        if stale || cache == nil {
            cache = buildCurrent()
            stale = false
        }
        return cache
    }

    public func begin(trackID: String, duration: Double, existing: WaveformData?) {
        self.trackID = trackID
        mips = []
        dirty = nil
        structureChanged = true
        self.duration = duration.isFinite ? max(0, duration) : 0
        changed = false
        stale = true
        cache = nil
        let wanted = min(WaveformData.maximumColumns, Int((self.duration * WaveformData.columnsPerSecond).rounded(.up)))
        bytes = []
        if let existing, !existing.isEmpty, let level = existing.levels.first {
            if abs(level.columnsPerSecond - WaveformData.columnsPerSecond) < 0.001 {
                bytes = level.bytes
            } else {
                // Another column rate: nearest column at full rate.
                let n = Int((existing.duration * WaveformData.columnsPerSecond).rounded(.up))
                bytes = [UInt8](repeating: 0, count: min(n, WaveformData.maximumColumns) * WaveformData.bytesPerColumn)
                for i in 0..<(bytes.count / WaveformData.bytesPerColumn) {
                    let src = min(level.columnCount - 1, Int(Double(i) * level.columnsPerSecond / WaveformData.columnsPerSecond))
                    let o = src * WaveformData.bytesPerColumn
                    for k in 0..<WaveformData.bytesPerColumn { bytes[i * WaveformData.bytesPerColumn + k] = level.bytes[o + k] }
                }
            }
            self.duration = max(self.duration, existing.duration)
        }
        let columns = max(wanted, bytes.count / WaveformData.bytesPerColumn)
        if bytes.count < columns * WaveformData.bytesPerColumn {
            bytes.append(contentsOf: repeatElement(0, count: columns * WaveformData.bytesPerColumn - bytes.count))
        }
        filled = (0..<columns).map { index in
            let o = index * WaveformData.bytesPerColumn
            return bytes[o..<(o + WaveformData.bytesPerColumn)].contains { $0 != 0 }
        }
    }

    public func record(columns: [WaveformColumn], startingAt seconds: Double) {
        guard trackID != nil, !columns.isEmpty, seconds.isFinite else { return }
        let first = Int((seconds * WaveformData.columnsPerSecond).rounded())
        for (k, column) in columns.enumerated() {
            let index = first + k
            guard index >= 0, index < WaveformData.maximumColumns else { continue }
            if index >= filled.count {
                // A stream longer than announced (or announced late): grow.
                let grown = min(WaveformData.maximumColumns, max(index + 1, filled.count + filled.count / 8 + 150))
                bytes.append(contentsOf: repeatElement(0, count: (grown - filled.count) * WaveformData.bytesPerColumn))
                filled.append(contentsOf: repeatElement(false, count: grown - filled.count))
                structureChanged = true
            }
            // Silence is what an unheard column already is, and it never replaces one that was heard.
            if column == .silent { continue }
            let incoming = column.bytes
            let o = index * WaveformData.bytesPerColumn
            var differs = !filled[index]
            for b in 0..<WaveformData.bytesPerColumn where bytes[o + b] != incoming[b] {
                bytes[o + b] = incoming[b]
                differs = true
            }
            filled[index] = true
            if differs {
                changed = true
                stale = true
                dirty = dirty.map { min($0.lowerBound, index)..<max($0.upperBound, index + 1) } ?? index..<(index + 1)
            }
        }
    }

    public func finish() -> WaveformData? {
        defer {
            trackID = nil
            bytes = []
            filled = []
            mips = []
            dirty = nil
            structureChanged = true
            cache = nil
            stale = true
            changed = false
        }
        guard trackID != nil, changed, filled.contains(true) else { return nil }
        return WaveformData(duration: max(duration, Double(filled.count) / WaveformData.columnsPerSecond), bytes: bytes)
    }

    /// The waveform of `bytes`: a full build after a structural change, else only the mip columns over `dirty`.
    private func buildCurrent() -> WaveformData {
        let totalDuration = max(duration, Double(filled.count) / WaveformData.columnsPerSecond)
        let cps = WaveformData.columnsPerSecond
        let base = WaveformData.Level(columnsPerSecond: cps, bytes: bytes)
        if structureChanged || bytes.count > WaveformData.maximumColumns * WaveformData.bytesPerColumn {
            let full = WaveformData(duration: totalDuration, bytes: bytes)
            mips = full.levels.dropFirst().map(\.bytes)
            structureChanged = false
            dirty = nil
            return full
        }
        if let changedColumns = dirty {
            var range = changedColumns
            var sourceCount = base.columnCount
            for level in 0..<mips.count {
                let nextCount = (sourceCount + 1) / 2
                let lower = range.lowerBound / 2
                let upper = min(nextCount, (range.upperBound + 1) / 2)
                if lower < upper {
                    if level == 0 {
                        bytes.withUnsafeBufferPointer { src in
                            mips[0].withUnsafeMutableBufferPointer { dst in
                                WaveformData.fillMip(from: src, count: sourceCount, into: dst, columns: lower..<upper)
                            }
                        }
                    } else {
                        let source = mips[level - 1]
                        source.withUnsafeBufferPointer { src in
                            mips[level].withUnsafeMutableBufferPointer { dst in
                                WaveformData.fillMip(from: src, count: sourceCount, into: dst, columns: lower..<upper)
                            }
                        }
                    }
                }
                range = lower..<max(lower, upper)
                sourceCount = nextCount
            }
            dirty = nil
        }
        var levels = [base]
        var rate = cps
        for level in mips {
            rate /= 2
            levels.append(WaveformData.Level(columnsPerSecond: rate, bytes: level))
        }
        return WaveformData(duration: totalDuration, prebuiltLevels: levels)
    }

    /// True when columns were learned since `begin` or the last `markPersisted()`.
    public var hasNewColumns: Bool { changed }

    /// The caller saved `current`; `hasNewColumns` is false until something new is heard. Learning goes on.
    public func markPersisted() { changed = false }
}
