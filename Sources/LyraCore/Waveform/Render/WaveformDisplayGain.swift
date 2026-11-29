import Foundation

// Display normalisation for the waveform lanes and overviews (stream waveform fix, 2026-11-28).
//
// Streams are learned from the process tap at the tap's raw level, which is often 20–30 dB below an analysed local
// file (the page's volume, the service's loudness normalisation). Drawn at that level the envelope is a few points
// high and, because brightness follows loudness, faint. So the renderer scales each song for display: its loud parts
// (the 98th-percentile column peak of what is known so far) reach about 90 % of the lane's half height. The gain is
// never below 1 and snaps to 1 within `unityBand` (a loud local master looks exactly as before), and it is capped, with a floor on the reference, so a
// nearly silent song is not blown up into noise.
//
// The gain is applied in the stored byte domain: the bytes are a dB scale (`WaveformData.encode`), so a gain is a
// constant offset on every non-silent byte, done with a 256-entry table. Band RMS values move with it, so the colour
// and the brightness of a quiet stream match those of the same song played from a file.

public enum WaveformDisplayGain {
    /// Fraction of the lane's half height the song's loud parts (the reference peak) should reach.
    public static let targetHeight: Float = 0.90
    /// The percentile of known column peaks used as the song's loud level (robust to a few stray transients).
    public static let referencePercentile: Double = 0.98
    /// References below this level (dBFS) are treated as this level: near-silence is not scaled up to full height.
    public static let referenceFloorDB: Float = -32
    /// The largest display gain in dB.
    public static let maximumGainDB: Float = 32
    /// At least this many known (non-silent) columns are needed before the song is scaled.
    public static let minimumKnownColumns = 24
    /// The reference is read from the first mip level with at most this many columns (cheap on the main thread).
    public static let maximumSampledColumns = 16_384
    /// Gains up to this are drawn as 1: a mastered local file peaks within about 1 dB of the target, and it should
    /// look exactly as it did before display normalisation existed.
    public static let unityBand: Float = 1.15
    /// A new gain replaces the one in use only when it differs by more than this fraction (tiles are re-rasterized
    /// on a change, so it must not follow every small step while a stream is learned).
    public static let changeThreshold: Float = 0.10

    /// The linear peak that lands at `targetHeight` of the half height, through the rasterizer's height curve.
    public static var targetPeakLinear: Float {
        let envelope = targetHeight / WaveformTileRasterizer.fillFraction
        return powf(min(1, envelope), 1 / WaveformColorMath.heightExponent)
    }

    /// The song's loud level (linear, 0…1): the `referencePercentile` of the peaks of the known columns. Silent
    /// columns are "not known yet" (a stream that has not been heard there) and are skipped. Nil when fewer than
    /// `minimumKnownColumns` columns are known.
    public static func referencePeak(of data: WaveformData) -> Float? {
        guard !data.levels.isEmpty else { return nil }
        let level = data.levels.first { $0.columnCount <= maximumSampledColumns } ?? data.levels[data.levels.count - 1]
        var histogram = [Int](repeating: 0, count: 256)
        var known = 0
        level.bytes.withUnsafeBufferPointer { src in
            let stride = WaveformData.bytesPerColumn
            var o = 6   // the whole signal's peak
            while o < src.count {
                let peak = Int(src[o])
                if peak > 0 {
                    histogram[peak] += 1
                    known += 1
                }
                o += stride
            }
        }
        guard known >= minimumKnownColumns else { return nil }
        // The smallest value with at least `referencePercentile` of the known columns at or below it.
        let wanted = Int((Double(known) * referencePercentile).rounded(.up))
        var running = 0
        for value in 1...255 {
            running += histogram[value]
            if running >= wanted { return WaveformData.decode(UInt8(value)) }
        }
        return WaveformData.decode(255)
    }

    /// The display gain for a reference peak (linear): `targetPeakLinear / reference`, with the reference floored
    /// at `referenceFloorDB`, 1 when it is at most `unityBand`, and at most `maximumGainDB`.
    public static func gain(forReferencePeak reference: Float?) -> Float {
        guard let reference, reference.isFinite, reference > 0 else { return 1 }
        let floor = powf(10, referenceFloorDB / 20)
        let raw = targetPeakLinear / max(reference, floor)
        let cap = powf(10, maximumGainDB / 20)
        guard raw > unityBand else { return 1 }
        return min(cap, raw)
    }

    /// The display gain for everything known of `data` so far (1 when too little is known).
    public static func gain(for data: WaveformData?) -> Float {
        guard let data, !data.isEmpty else { return 1 }
        return gain(forReferencePeak: referencePeak(of: data))
    }

    /// The byte table for `gain`: silence stays silence, every other byte moves up by the gain in curve steps
    /// (clamped at 255). Nil for a gain of about 1 (nothing to do).
    public static func table(forGain gain: Float) -> [UInt8]? {
        guard gain.isFinite, gain > 1.001 else { return nil }
        let steps = 20 * log10f(gain) * 254 / WaveformData.curveRangeDB
        return (0...255).map { value in
            guard value > 0 else { return 0 }
            return UInt8(min(255, max(1, (Float(value) + steps).rounded())))
        }
    }

    /// `columns` with every value passed through `table`.
    public static func apply(_ table: [UInt8], to columns: inout [WaveformColumn]) {
        guard table.count == 256 else { return }
        table.withUnsafeBufferPointer { t in
            for i in columns.indices {
                var c = columns[i]
                guard c.peak > 0 || c.rms > 0 else { continue }
                c.lowPeak = t[Int(c.lowPeak)]
                c.lowRMS = t[Int(c.lowRMS)]
                c.midPeak = t[Int(c.midPeak)]
                c.midRMS = t[Int(c.midRMS)]
                c.highPeak = t[Int(c.highPeak)]
                c.highRMS = t[Int(c.highRMS)]
                c.peak = t[Int(c.peak)]
                c.rms = t[Int(c.rms)]
                columns[i] = c
            }
        }
    }

    /// Keeps the gain in use steady while a stream's reference grows: a new gain is adopted only when it differs
    /// from the current one by more than `changeThreshold`. Pure state, one per lane or overview.
    public struct Tracker: Sendable, Equatable {
        public private(set) var applied: Float = 1
        private var hasValue = false

        public init() {}

        /// Offers the gain for the data now known. Returns true when `applied` changed (the caller re-rasterizes).
        @discardableResult
        public mutating func update(proposed: Float) -> Bool {
            let proposed = proposed.isFinite && proposed > 0 ? proposed : 1
            if !hasValue {
                hasValue = true
                let changed = abs(proposed - applied) > 1e-6
                applied = proposed
                return changed
            }
            guard abs(proposed / applied - 1) > WaveformDisplayGain.changeThreshold else { return false }
            applied = proposed
            return true
        }

        /// Forget the song (a new track): the next proposal is adopted as is.
        public mutating func reset() {
            applied = 1
            hasValue = false
        }
    }
}

/// How the renderer draws one song beyond its style: the display gain, and whether silent columns mean "not known
/// yet" (a stream that has not been heard there) and get the quiet placeholder line.
public struct WaveformDisplayOptions: Sendable, Hashable {
    public var gain: Float
    public var unknownPlaceholder: Bool

    public init(gain: Float = 1, unknownPlaceholder: Bool = false) {
        self.gain = gain.isFinite && gain > 0 ? gain : 1
        self.unknownPlaceholder = unknownPlaceholder
    }

    public static let standard = WaveformDisplayOptions()
}

/// Which lane tiles a waveform update touches, and how often one tile may be re-rasterized (a stream being learned
/// live, or pre-scanned ahead of the playhead, changes a few columns many times a second).
public enum WaveformTileInvalidation {
    /// Columns of slack around a change (mip levels merge neighbouring columns, so a change reaches a little further).
    public static let slackColumns = 64
    /// Shortest time between two rasterizations of the same tile.
    public static let minimumInterval: Double = 0.25

    /// The song-time range a change of full-resolution columns `columns` affects, with the slack.
    public static func secondsRange(ofColumns columns: ClosedRange<Int>, columnsPerSecond: Double) -> ClosedRange<Double> {
        let cps = max(columnsPerSecond, 1)
        let start = max(0, Double(columns.lowerBound - slackColumns) / cps)
        let end = Double(columns.upperBound + 1 + slackColumns) / cps
        return start...max(start, end)
    }

    /// True when a tile covering `tileStart ..< tileStart + tileSpan` seconds overlaps `changed`.
    public static func tileIsAffected(tileStart: Double, tileSpan: Double, changed: ClosedRange<Double>) -> Bool {
        tileStart < changed.upperBound && tileStart + tileSpan > changed.lowerBound
    }

    /// The tile indices (of `layout`) a change of `columns` touches.
    public static func affectedTiles(columns: ClosedRange<Int>, columnsPerSecond: Double,
                                     layout: WaveformTileLayout) -> ClosedRange<Int> {
        let range = secondsRange(ofColumns: columns, columnsPerSecond: columnsPerSecond)
        let first = layout.tileIndex(containing: range.lowerBound)
        let last = max(first, layout.tileIndex(containing: max(range.lowerBound, range.upperBound - 1e-9)))
        return first...last
    }

    /// Per-tile throttle: remembers when each tile last started rasterizing.
    public struct Throttle: Sendable, Equatable {
        private var lastStart: [Int: Double] = [:]
        public let interval: Double

        public init(interval: Double = WaveformTileInvalidation.minimumInterval) {
            self.interval = interval
        }

        /// The earliest time tile `index` may start again (nil: now).
        public func nextAllowed(_ index: Int, now: Double) -> Double? {
            guard let last = lastStart[index], now - last < interval else { return nil }
            return last + interval
        }

        /// A tile that has never been drawn, or one with no image yet, is never held back.
        public func canStart(_ index: Int, now: Double, hasImage: Bool) -> Bool {
            !hasImage || nextAllowed(index, now: now) == nil
        }

        public mutating func didStart(_ index: Int, now: Double) {
            lastStart[index] = now
        }

        public mutating func forget(_ index: Int) {
            lastStart[index] = nil
        }

        public mutating func removeAll() {
            lastStart.removeAll()
        }
    }
}

/// What a stage lane shows for a deck, decided from plain facts so it is tested (LyraApp's `StageLaneInput` asks it).
public struct WaveformLanePresentation: Equatable, Sendable {
    /// The previous live lane stands in: a local file still being analysed (its coarse overview), an empty deck, or a
    /// stream that plays without the tap (nothing will be learned; the live meter is all there is).
    public var showsLiveFallback: Bool
    /// Silent columns mean "not learned yet": the tiles (or, with no waveform, one lane-level line) draw the quiet
    /// placeholder line.
    public var showsUnknownPlaceholder: Bool
    /// Beat and bar lines, cues, the playhead and the lane gestures.
    public var showsMarkings: Bool

    public init(hasWaveform: Bool, isStream: Bool, isLocal: Bool, isPlaying: Bool, tapActive: Bool) {
        let fallback = !hasWaveform && (isLocal || !isStream || (isPlaying && !tapActive))
        showsLiveFallback = fallback
        showsUnknownPlaceholder = isStream && !isLocal && !fallback
        showsMarkings = hasWaveform || showsUnknownPlaceholder
    }
}
