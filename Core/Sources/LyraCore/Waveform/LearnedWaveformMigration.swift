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

    // MARK: Removing upsampled summaries (2026-11-29)
    //
    // Until round 2 a stream heard before the overhaul had its 360-slice summary upsampled (`waveform(fromLegacySlices:)`)
    // as the base the learner built on, and that base was then saved as if it had been measured. It is wrong in three
    // ways: it is one value per ~0.8 s (blocky), it is normalised to full scale while real tap columns sit 20-30 dB
    // lower (so the display gain, read from the loudest columns, left the real ones faint), and it made the song look
    // learned, so the pre-scan never ran. These columns are recognisable: every band's peak is exactly its RMS
    // + 3 dB (`legacyPeakFactor`), in at least two bands, and the overall peak is at least the RMS. Real audio hits that for a few
    // columns at most (measured on stored waveforms: never more than 5 in a row); the upsample makes it for thousands.

    /// Shortest run of summary-shaped columns that is treated as an upsampled summary (0.2 s).
    public static let legacyRunMinimumColumns = 30

    /// For each RMS byte, the peak byte `waveform(fromLegacySlices:)` writes next to it.
    private static let legacyPeakForRMS: [UInt8] = (0...255).map { value in
        value == 0 ? 0 : WaveformData.encode(min(1, WaveformData.decode(UInt8(value)) * legacyPeakFactor))
    }

    /// True when the 8 bytes at `o` have the shape of an upsampled summary column.
    @inline(__always)
    static func hasLegacyShape(_ b: UnsafeBufferPointer<UInt8>, at o: Int) -> Bool {
        guard b[o + 6] > 0, b[o + 6] >= b[o + 7] else { return false }
        var band = 0
        var active = 0
        while band < 3 {
            let peak = Int(b[o + 2 * band]), rms = Int(b[o + 2 * band + 1])
            if rms == 0 {
                if peak != 0 { return false }
            } else if abs(peak - Int(legacyPeakForRMS[rms])) > 1 {
                return false
            } else {
                active += 1
            }
            band += 1
        }
        // A steady sine has a 3 dB crest too, so one band alone (a pure tone, its neighbours silent) proves nothing.
        return active >= 2
    }

    /// `data` with every run of at least `legacyRunMinimumColumns` upsampled-summary columns turned back into
    /// "not heard yet" (silent columns). Measured columns are untouched. Returns `data` itself when there is nothing
    /// to remove.
    public static func removingLegacyUpsample(from data: WaveformData) -> WaveformData {
        guard let base = data.levels.first, !base.bytes.isEmpty else { return data }
        var bytes = base.bytes
        let stride = WaveformData.bytesPerColumn
        let count = bytes.count / stride
        var removed = false
        bytes.withUnsafeMutableBufferPointer { buffer in
            let view = UnsafeBufferPointer(buffer)
            var runStart = -1
            func close(_ end: Int) {
                guard runStart >= 0, end - runStart >= legacyRunMinimumColumns else { return }
                for i in (runStart * stride)..<(end * stride) { buffer[i] = 0 }
                removed = true
            }
            for c in 0..<count {
                if hasLegacyShape(view, at: c * stride) {
                    if runStart < 0 { runStart = c }
                } else {
                    close(c)
                    runStart = -1
                }
            }
            close(count)
        }
        guard removed else { return data }
        return WaveformData(duration: data.duration, columnsPerSecond: data.columnsPerSecond, bytes: bytes)
    }

    /// True when `data` has at least one measured (non-silent) column.
    public static func hasMeasuredColumns(_ data: WaveformData) -> Bool {
        guard let base = data.levels.first else { return false }
        let stride = WaveformData.bytesPerColumn
        var o = 6
        while o < base.bytes.count {
            if base.bytes[o] > 0 { return true }
            o += stride
        }
        return false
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
    /// Columns a silent scan measured. They sit exactly where they belong, so playing the song never replaces them.
    private var scanned: [Bool] = []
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
    /// Sound heard just past the end of the song as announced, by column. A deck's clock runs on for a moment after a
    /// song has ended, so it counts only once there is sound too far past the end for that (`longerAfterColumns`).
    private var beyond: [Int: [UInt8]] = [:]
    /// The song goes on past its announced end, or was announced without a length: it grows with what is heard.
    private var isLonger = false
    /// Sound three seconds past the end means a longer song.
    static let longerAfterColumns = Int(WaveformData.columnsPerSecond * 3)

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
            let excess = bytes.count / WaveformData.bytesPerColumn - wanted
            if wanted > 0, excess > Int(WaveformData.columnsPerSecond), soundPast(wanted) <= Self.longerAfterColumns {
                bytes.removeLast(bytes.count - wanted * WaveformData.bytesPerColumn)   // stored too long, with nothing at its end
            } else {
                self.duration = max(self.duration, existing.duration)
            }
        }
        beyond = [:]
        isLonger = wanted == 0
        let columns = max(wanted, bytes.count / WaveformData.bytesPerColumn)
        if bytes.count < columns * WaveformData.bytesPerColumn {
            bytes.append(contentsOf: repeatElement(0, count: columns * WaveformData.bytesPerColumn - bytes.count))
        }
        filled = (0..<columns).map { index in
            let o = index * WaveformData.bytesPerColumn
            return bytes[o..<(o + WaveformData.bytesPerColumn)].contains { $0 != 0 }
        }
        scanned = [Bool](repeating: false, count: columns)
    }

    /// Columns with sound from column `index` on.
    private func soundPast(_ index: Int) -> Int {
        let stride = WaveformData.bytesPerColumn
        return (index..<max(index, bytes.count / stride)).reduce(0) { $0 + (bytes[$1 * stride + 6] > 0 ? 1 : 0) }
    }

    /// Stretches of `existing` (see `begin`) that a silent scan measured: they stay as they are.
    public func keepScanned(_ spans: SongSpans) {
        guard trackID != nil else { return }
        for span in spans.spans {
            let first = max(0, Int((span.start * WaveformData.columnsPerSecond).rounded(.up)))
            let end = min(scanned.count, Int((span.end * WaveformData.columnsPerSecond).rounded(.down)))
            for index in first..<max(first, end) where filled[index] { scanned[index] = true }
        }
    }

    /// Columns a silent scan measured (`WaveformColumn.bytes` order), the first at column `first`. They replace what a
    /// played deck learned there, now and later.
    public func overlay(_ columns: [UInt8], first: Int) {
        let stride = WaveformData.bytesPerColumn
        let count = columns.count / stride
        guard trackID != nil, count > 0, first >= 0, first + count <= WaveformData.maximumColumns else { return }
        if first + count > filled.count { grow(to: first + count) }
        bytes.replaceSubrange((first * stride)..<((first + count) * stride), with: columns[0..<(count * stride)])
        for index in first..<(first + count) {
            filled[index] = true
            scanned[index] = true
        }
        changed = true
        stale = true
        dirty = dirty.map { min($0.lowerBound, first)..<max($0.upperBound, first + count) } ?? first..<(first + count)
    }

    private func grow(to columns: Int) {
        guard columns > filled.count else { return }
        let more = columns - filled.count
        bytes.append(contentsOf: repeatElement(0, count: more * WaveformData.bytesPerColumn))
        filled.append(contentsOf: repeatElement(false, count: more))
        scanned.append(contentsOf: repeatElement(false, count: more))
        structureChanged = true
    }

    public func record(columns: [WaveformColumn], startingAt seconds: Double) {
        guard trackID != nil, !columns.isEmpty, seconds.isFinite else { return }
        let first = Int((seconds * WaveformData.columnsPerSecond).rounded())
        for (k, column) in columns.enumerated() {
            let index = first + k
            guard index >= 0, index < WaveformData.maximumColumns else { continue }
            if index >= filled.count, !isLonger {
                guard column != .silent else { continue }
                beyond[index] = column.bytes
                guard index >= filled.count + Self.longerAfterColumns else { continue }
                isLonger = true
                for (index, bytes) in beyond.sorted(by: { $0.key < $1.key }) { hear(bytes, at: index) }
                beyond = [:]
                continue
            }
            hear(column.bytes, at: index)
        }
    }

    private func hear(_ incoming: [UInt8], at index: Int) {
        if index >= filled.count {
            grow(to: min(WaveformData.maximumColumns, max(index + 1, filled.count + filled.count / 8 + 150)))
        }
        // Silence is what an unheard column already is, and it never replaces one that was heard.
        if scanned[index] || !incoming.contains(where: { $0 != 0 }) { return }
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

    public func finish() -> WaveformData? {
        defer {
            trackID = nil
            bytes = []
            filled = []
            scanned = []
            mips = []
            dirty = nil
            structureChanged = true
            beyond = [:]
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
