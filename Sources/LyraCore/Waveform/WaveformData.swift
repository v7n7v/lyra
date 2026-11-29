import Foundation

// Overhaul FROZEN contract (C0 / waveform plan W0). Fully implemented here: it is plain data.
// Nobody edits this file during the overhaul waves; additions go through the architect.
// See docs/plans/waveforms-plan.md §3 and docs/plans/overhaul-ownership.md.

/// The frequency bands a waveform column describes. `full` is the whole signal.
public enum WaveformBand: Int, CaseIterable, Sendable {
    case low, mid, high, full
}

/// One column of a full-resolution waveform: peak and RMS for the bass, mid and high bands (split by the same
/// 4th-order Linkwitz-Riley crossovers as the isolator EQ, 250 Hz and 2.5 kHz) plus the whole signal.
/// Every value is a `UInt8` on the perceptual curve of `WaveformData.encode(_:)`.
public struct WaveformColumn: Sendable, Equatable, Hashable {
    public var lowPeak: UInt8
    public var lowRMS: UInt8
    public var midPeak: UInt8
    public var midRMS: UInt8
    public var highPeak: UInt8
    public var highRMS: UInt8
    public var peak: UInt8
    public var rms: UInt8

    public init(lowPeak: UInt8 = 0, lowRMS: UInt8 = 0, midPeak: UInt8 = 0, midRMS: UInt8 = 0,
                highPeak: UInt8 = 0, highRMS: UInt8 = 0, peak: UInt8 = 0, rms: UInt8 = 0) {
        self.lowPeak = lowPeak
        self.lowRMS = lowRMS
        self.midPeak = midPeak
        self.midRMS = midRMS
        self.highPeak = highPeak
        self.highRMS = highRMS
        self.peak = peak
        self.rms = rms
    }

    public static let silent = WaveformColumn()

    /// The peak value of `band`.
    public func peak(_ band: WaveformBand) -> UInt8 {
        switch band {
        case .low: return lowPeak
        case .mid: return midPeak
        case .high: return highPeak
        case .full: return peak
        }
    }

    /// The RMS value of `band`.
    public func rms(_ band: WaveformBand) -> UInt8 {
        switch band {
        case .low: return lowRMS
        case .mid: return midRMS
        case .high: return highRMS
        case .full: return rms
        }
    }

    /// The eight values in storage order (low peak, low RMS, mid peak, mid RMS, high peak, high RMS, peak, RMS).
    public var bytes: [UInt8] { [lowPeak, lowRMS, midPeak, midRMS, highPeak, highRMS, peak, rms] }
}

/// A song's waveform at full resolution (150 columns per second) with precomputed mip levels, so every zoom
/// level and the overview read ready-made columns. Value type, `Sendable`, safe to hand to background
/// rasterizers. About 8 bytes per column (290 KB for a 4-minute song at level 0).
public struct WaveformData: Sendable, Equatable {
    /// Bumped when the meaning of the stored values changes (curve, bands, column rate). Caches with another
    /// version are discarded and re-analysed.
    public static let formatVersion = 1
    /// Columns per second of audio at full resolution (level 0).
    public static let columnsPerSecond: Double = 150
    /// Bytes per stored column (see `WaveformColumn.bytes` for the order).
    public static let bytesPerColumn = 8
    /// Band crossovers in Hz (the isolator EQ's split points).
    public static let crossoverLowHz: Double = 250
    public static let crossoverHighHz: Double = 2500
    /// Mip levels halve the column rate until a level has at most this many columns.
    public static let minimumMipColumns = 1000
    /// Dynamic range of the perceptual curve in dB: `encode` maps -48 dBFS…0 dBFS to 1…255 (0 is silence).
    public static let curveRangeDB: Float = 48
    /// Longest waveform accepted when reading untrusted bytes (6 hours at full resolution).
    public static let maximumColumns = Int(columnsPerSecond * 6 * 3600)

    /// One resolution of the waveform.
    public struct Level: Sendable, Equatable {
        public let columnsPerSecond: Double
        /// `columnCount * 8` values, column after column.
        public let bytes: [UInt8]

        public init(columnsPerSecond: Double, bytes: [UInt8]) {
            self.columnsPerSecond = columnsPerSecond.isFinite && columnsPerSecond > 0 ? columnsPerSecond : 0
            let usable = bytes.count - bytes.count % WaveformData.bytesPerColumn
            self.bytes = usable == bytes.count ? bytes : Array(bytes.prefix(usable))
        }

        public var columnCount: Int { bytes.count / WaveformData.bytesPerColumn }

        /// The column at `index` (silent when out of range).
        public func column(at index: Int) -> WaveformColumn {
            guard index >= 0, index < columnCount else { return .silent }
            let o = index * WaveformData.bytesPerColumn
            return WaveformColumn(lowPeak: bytes[o], lowRMS: bytes[o + 1], midPeak: bytes[o + 2], midRMS: bytes[o + 3],
                                  highPeak: bytes[o + 4], highRMS: bytes[o + 5], peak: bytes[o + 6], rms: bytes[o + 7])
        }
    }

    public let version: Int
    /// Song length in seconds.
    public let duration: Double
    /// `levels[0]` is full resolution; each next level halves the column rate.
    public let levels: [Level]

    /// Builds the waveform from full-resolution columns and computes the mip levels.
    public init(duration: Double, columnsPerSecond: Double = WaveformData.columnsPerSecond, columns: [WaveformColumn]) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(columns.count * Self.bytesPerColumn)
        for c in columns { bytes.append(contentsOf: c.bytes) }
        self.init(duration: duration, columnsPerSecond: columnsPerSecond, bytes: bytes)
    }

    /// Builds the waveform from interleaved full-resolution bytes (8 per column) and computes the mip levels.
    public init(duration: Double, columnsPerSecond: Double = WaveformData.columnsPerSecond, bytes: [UInt8]) {
        let capped = bytes.count > Self.maximumColumns * Self.bytesPerColumn
            ? Array(bytes.prefix(Self.maximumColumns * Self.bytesPerColumn)) : bytes
        let base = Level(columnsPerSecond: columnsPerSecond, bytes: capped)
        self.version = Self.formatVersion
        self.duration = duration.isFinite && duration > 0 ? duration : 0
        self.levels = Self.mipLevels(from: base)
    }

    /// An empty waveform (nothing analysed yet).
    public static let empty = WaveformData(duration: 0, bytes: [])

    public var isEmpty: Bool { columnCount == 0 }
    /// Full-resolution column rate.
    public var columnsPerSecond: Double { levels.first?.columnsPerSecond ?? 0 }
    /// Full-resolution column count.
    public var columnCount: Int { levels.first?.columnCount ?? 0 }

    // MARK: Perceptual curve

    private static let decodeTable: [Float] = (0...255).map { v in
        guard v > 0 else { return 0 }
        let db = (Float(v - 1) / 254) * curveRangeDB - curveRangeDB
        return powf(10, db / 20)
    }

    /// Linear amplitude (0…1, clamped) to the stored byte: 0 is silence, 1…255 spans -48…0 dBFS.
    public static func encode(_ linear: Float) -> UInt8 {
        guard linear.isFinite, linear > 0 else { return 0 }
        let db = 20 * log10f(min(linear, 1))
        let position = (db + curveRangeDB) / curveRangeDB
        guard position > 0 else { return 0 }
        return UInt8(1 + (min(position, 1) * 254).rounded())
    }

    /// The stored byte back to a linear amplitude (0…1).
    public static func decode(_ value: UInt8) -> Float { decodeTable[Int(value)] }

    // MARK: Mip levels

    /// `base` followed by halvings (peak = max, RMS = quadratic mean) until a level has at most
    /// `minimumMipColumns` columns.
    public static func mipLevels(from base: Level) -> [Level] {
        var result = [base]
        var current = base
        while current.columnCount > minimumMipColumns {
            let count = current.columnCount
            let nextCount = (count + 1) / 2
            var out = [UInt8](repeating: 0, count: nextCount * bytesPerColumn)
            current.bytes.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    fillMip(from: src, count: count, into: dst, columns: 0..<nextCount)
                }
            }
            current = Level(columnsPerSecond: current.columnsPerSecond / 2, bytes: out)
            result.append(current)
        }
        return result
    }

    /// Writes columns `columns` of the next mip level of `src` (a level of `count` columns) into `dst`: column i
    /// joins source columns 2i and 2i+1 (peak = max, RMS = quadratic mean). Shared by the full build above and the
    /// stream learner's incremental update, so both give the same bytes.
    static func fillMip(from src: UnsafeBufferPointer<UInt8>, count: Int, into dst: UnsafeMutableBufferPointer<UInt8>,
                        columns: Range<Int>) {
        for i in columns {
            let a = 2 * i * bytesPerColumn
            let hasB = 2 * i + 1 < count
            let b = a + bytesPerColumn
            let o = i * bytesPerColumn
            for k in 0..<bytesPerColumn {
                let va = src[a + k]
                if !hasB {
                    dst[o + k] = va
                } else if k % 2 == 0 {
                    dst[o + k] = max(va, src[b + k])                    // peaks
                } else {
                    let x = decode(va), y = decode(src[b + k])          // RMS
                    dst[o + k] = encode(sqrtf((x * x + y * y) / 2))
                }
            }
        }
    }

    /// A waveform from levels that are already built (the stream learner keeps its mip levels up to date itself).
    /// `levels` must be what `mipLevels(from: levels[0])` would give.
    init(duration: Double, prebuiltLevels levels: [Level]) {
        self.version = Self.formatVersion
        self.duration = duration.isFinite && duration > 0 ? duration : 0
        self.levels = levels
    }

    /// The coarsest level that still has at least one column per pixel at `columnsPerPixel` (measured at full
    /// resolution); level 0 when zoomed in further than full resolution.
    public func levelIndex(forColumnsPerPixel columnsPerPixel: Double) -> Int {
        guard columnsPerPixel.isFinite, columnsPerPixel > 1, levels.count > 1 else { return 0 }
        var index = 0
        var cpp = columnsPerPixel
        while index + 1 < levels.count, cpp / 2 >= 1 {
            cpp /= 2
            index += 1
        }
        return index
    }

    // MARK: Reads

    /// Ready columns for the time range `start…end` (seconds) at `pixels` columns: one column per pixel,
    /// read from the matching mip level (peak = max, RMS = quadratic mean of the covered columns). Time outside
    /// the song gives silent columns. Returns `[]` for an empty range or no pixels.
    public func slice(from start: Double, to end: Double, pixels: Int) -> [WaveformColumn] {
        guard pixels > 0, start.isFinite, end.isFinite, end > start else { return [] }
        guard !isEmpty else { return Array(repeating: .silent, count: pixels) }
        let secondsPerPixel = (end - start) / Double(pixels)
        let level = levels[levelIndex(forColumnsPerPixel: secondsPerPixel * columnsPerSecond)]
        let cps = level.columnsPerSecond
        let count = level.columnCount
        var out = [WaveformColumn](repeating: .silent, count: pixels)
        level.bytes.withUnsafeBufferPointer { src in
            for p in 0..<pixels {
                let t0 = start + Double(p) * secondsPerPixel
                let t1 = t0 + secondsPerPixel
                guard t1 > 0 else { continue }
                // A small epsilon keeps exact column boundaries from flooring one column short.
                let i0 = max(0, Int((t0 * cps + 1e-6).rounded(.down)))
                guard i0 < count else { continue }
                let i1 = min(count, max(i0 + 1, Int((t1 * cps + 1e-6).rounded(.down))))
                if i1 - i0 == 1 {
                    let o = i0 * Self.bytesPerColumn
                    out[p] = WaveformColumn(lowPeak: src[o], lowRMS: src[o + 1], midPeak: src[o + 2], midRMS: src[o + 3],
                                            highPeak: src[o + 4], highRMS: src[o + 5], peak: src[o + 6], rms: src[o + 7])
                    continue
                }
                var pk: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
                var sq: (Float, Float, Float, Float) = (0, 0, 0, 0)
                for i in i0..<i1 {
                    let o = i * Self.bytesPerColumn
                    pk.0 = max(pk.0, src[o]); pk.1 = max(pk.1, src[o + 2])
                    pk.2 = max(pk.2, src[o + 4]); pk.3 = max(pk.3, src[o + 6])
                    let r0 = Self.decode(src[o + 1]), r1 = Self.decode(src[o + 3])
                    let r2 = Self.decode(src[o + 5]), r3 = Self.decode(src[o + 7])
                    sq.0 += r0 * r0; sq.1 += r1 * r1; sq.2 += r2 * r2; sq.3 += r3 * r3
                }
                let n = Float(i1 - i0)
                out[p] = WaveformColumn(lowPeak: pk.0, lowRMS: Self.encode(sqrtf(sq.0 / n)),
                                        midPeak: pk.1, midRMS: Self.encode(sqrtf(sq.1 / n)),
                                        highPeak: pk.2, highRMS: Self.encode(sqrtf(sq.2 / n)),
                                        peak: pk.3, rms: Self.encode(sqrtf(sq.3 / n)))
            }
        }
        return out
    }

    /// The whole song at `pixels` columns (the overview).
    public func overview(pixels: Int) -> [WaveformColumn] {
        slice(from: 0, to: max(duration, Double(columnCount) / max(columnsPerSecond, 1)), pixels: pixels)
    }

    // MARK: Serialization (cache files)

    private static let magic: [UInt8] = Array("LYWF".utf8)
    private static let headerSize = 4 + 2 + 8 + 8 + 4

    /// Compact binary form of level 0 (mips are rebuilt on read): "LYWF", version (UInt16), columns per second
    /// (Float64), duration (Float64), column count (UInt32), then the bytes. Little-endian.
    public func serialized() -> Data {
        var data = Data(capacity: Self.headerSize + (levels.first?.bytes.count ?? 0))
        data.append(contentsOf: Self.magic)
        withUnsafeBytes(of: UInt16(version).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: columnsPerSecond.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: duration.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(columnCount).littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: levels.first?.bytes ?? [])
        return data
    }

    /// Reads `serialized()` output. Untrusted input: returns nil for a wrong magic, another format version,
    /// a non-finite header, a size mismatch or more than `maximumColumns` columns.
    public init?(serialized data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.headerSize, Array(bytes[0..<4]) == Self.magic else { return nil }
        func read<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
            var value: T = 0
            for i in 0..<MemoryLayout<T>.size { value |= T(bytes[offset + i]) << (8 * i) }
            return value
        }
        let version = Int(read(UInt16.self, at: 4))
        let cps = Double(bitPattern: read(UInt64.self, at: 6))
        let duration = Double(bitPattern: read(UInt64.self, at: 14))
        let count = Int(read(UInt32.self, at: 22))
        guard version == Self.formatVersion, cps.isFinite, cps > 0, duration.isFinite, duration >= 0,
              count <= Self.maximumColumns,
              bytes.count == Self.headerSize + count * Self.bytesPerColumn else { return nil }
        self.init(duration: duration, columnsPerSecond: cps, bytes: Array(bytes[Self.headerSize...]))
    }
}
