import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Overhaul ownership: E4 (wave 1). Tile rasterization for the waveform lanes, overviews and mini waveforms
// (waveform plan §2 Shape, §4 Rendering).
// FROZEN: `WaveformTileRasterizer()` with its `WaveformTileRendering` conformance. Lives in LyraCore so tests (which
// cannot import LyraApp) can rasterize and time it; everything but the final `CGImage` wrap is plain byte math.
//
// Shape: a continuous, filled, symmetric envelope, one column per pixel, drawn edge to edge. Each column draws its
// peak (outer, lighter) and its RMS (inner body, full colour). Vertical edges are anti-aliased by pixel coverage;
// nothing is smoothed horizontally, so transients stay sharp. Silent columns stay transparent. There is no glow,
// shadow or blur of any kind (the light rule): colour lives only inside the envelope.

/// A premultiplied RGBA bitmap (sRGB, row-major, top row first). Plain data so it can be tested and hashed.
public struct WaveformBitmap: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.pixels = pixels
    }

    /// The premultiplied RGBA of one pixel (zeros outside the bitmap).
    public func pixel(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        guard x >= 0, x < width, y >= 0, y < height else { return (0, 0, 0, 0) }
        let o = (y * width + x) * 4
        return (pixels[o], pixels[o + 1], pixels[o + 2], pixels[o + 3])
    }

#if canImport(CoreGraphics)
    /// The bitmap as a `CGImage` (sRGB, premultiplied alpha), or nil when it is empty.
    public var cgImage: CGImage? {
        guard width > 0, height > 0, pixels.count == width * height * 4,
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
#endif
}

/// Rasterizes lane tiles. Pure and thread-safe: call it on a background queue.
public struct WaveformTileRasterizer: WaveformTileRendering {
    /// Fraction of the lane's half height the loudest column may use (a little air above and below the envelope).
    public static let fillFraction: Float = 0.94
    /// Opacities of the 3-band style's stacked envelopes.
    public static let bandBodyOpacity: Float = 0.92
    public static let bandOuterOpacity: Float = 0.38

    public init() {}

    /// Placeholder for columns not known yet (a stream not heard there): a thin centre line, white at this opacity,
    /// this many pixels either side of the centre. Quiet on purpose: it only says "not learned yet".
    public static let placeholderOpacity: Float = 0.16
    public static let placeholderHalfPixels: Float = 1

#if canImport(CoreGraphics)
    public func render(_ request: WaveformTileRequest, data: WaveformData) -> CGImage? {
        bitmap(for: request, data: data).cgImage
    }

    /// `render` with the display gain and the not-known-yet placeholder (additive).
    public func render(_ request: WaveformTileRequest, data: WaveformData, display: WaveformDisplayOptions) -> CGImage? {
        bitmap(for: request, data: data, display: display).cgImage
    }
#endif

    /// The tile as a bitmap with the standard display options (the platform-neutral `WaveformTileRendering` requirement).
    public func bitmap(for request: WaveformTileRequest, data: WaveformData) -> WaveformBitmap {
        bitmap(for: request, data: data, display: .standard)
    }

    /// The tile as a bitmap: `widthPixels` columns read from the matching mip level of `data` (one column per
    /// pixel), drawn at `heightPixels`.
    public func bitmap(for request: WaveformTileRequest, data: WaveformData,
                       display: WaveformDisplayOptions = .standard) -> WaveformBitmap {
        let columns = data.slice(from: request.startSeconds, to: request.endSeconds, pixels: request.widthPixels)
        // Beyond the song's known length nothing is drawn, not even the placeholder.
        let songEnd = max(data.duration, Double(data.columnCount) / max(data.columnsPerSecond, 1))
        // Pixel counts from a time span, clamped to the tile (a zero, negative or non-finite scale counts nothing).
        let scale = request.secondsPerPixel
        let validScale = scale.isFinite && scale > 0
        func pixels(_ seconds: Double, _ rule: FloatingPointRoundingRule) -> Int {
            guard validScale, seconds.isFinite else { return 0 }
            return Int(min(Double(columns.count), max(0, (seconds / scale).rounded(rule))))
        }
        let knownPixels = validScale ? pixels(songEnd - request.startSeconds, .up) : columns.count
        let leadingPixels = request.startSeconds < 0 ? pixels(-request.startSeconds, .down) : 0
        return Self.bitmap(columns: columns, height: request.heightPixels, style: request.style, tint: request.tint,
                           display: display, placeholderRange: leadingPixels..<max(leadingPixels, min(columns.count, knownPixels)))
    }

#if canImport(CoreGraphics)
    /// The whole song as one image of `pixelsWide × pixelsHigh` (overviews and mini waveforms), made from the
    /// overview read of the waveform (peak = max, RMS = quadratic mean of the covered columns).
    public static func overviewImage(data: WaveformData, pixelsWide: Int, pixelsHigh: Int,
                                     style: WaveformStyle, tint: WaveformRGB) -> CGImage? {
        overviewImage(data: data, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, style: style, tint: tint, display: .standard)
    }

    /// `overviewImage` with the display gain and the not-known-yet placeholder (additive).
    public static func overviewImage(data: WaveformData, pixelsWide: Int, pixelsHigh: Int,
                                     style: WaveformStyle, tint: WaveformRGB, display: WaveformDisplayOptions) -> CGImage? {
        guard pixelsWide > 0, pixelsHigh > 0, !data.isEmpty else { return nil }
        let columns = data.overview(pixels: pixelsWide)
        return bitmap(columns: columns, height: pixelsHigh, style: style, tint: tint, display: display).cgImage
    }
#endif

    /// The whole song as one bitmap of `pixelsWide × pixelsHigh` (platform-neutral; `overviewImage` wraps it on the Mac).
    public static func overviewBitmap(data: WaveformData, pixelsWide: Int, pixelsHigh: Int, style: WaveformStyle,
                                      tint: WaveformRGB, display: WaveformDisplayOptions = .standard) -> WaveformBitmap? {
        guard pixelsWide > 0, pixelsHigh > 0, !data.isEmpty else { return nil }
        return bitmap(columns: data.overview(pixels: pixelsWide), height: pixelsHigh, style: style, tint: tint, display: display)
    }

    /// Rasterizes `columns` with the display options: the gain is applied to the columns first (see
    /// `WaveformDisplayGain`), and with `unknownPlaceholder` every silent column inside `placeholderRange` (all of
    /// them when nil) gets the thin centre line.
    public static func bitmap(columns: [WaveformColumn], height: Int, style: WaveformStyle, tint: WaveformRGB,
                              display: WaveformDisplayOptions, placeholderRange: Range<Int>? = nil) -> WaveformBitmap {
        var scaled = columns
        if let table = WaveformDisplayGain.table(forGain: display.gain) {
            WaveformDisplayGain.apply(table, to: &scaled)
        }
        var result = bitmap(columns: scaled, height: height, style: style, tint: tint)
        guard display.unknownPlaceholder, result.width > 0 else { return result }
        let range = placeholderRange ?? 0..<scaled.count
        let line = Span(half: placeholderHalfPixels, r: 1, g: 1, b: 1, a: placeholderOpacity)
        let h = result.height, w = result.width
        result.pixels.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for x in range where x >= 0 && x < w {
                let c = scaled[x]
                guard c.peak == 0, c.rms == 0 else { continue }
                paint(line, column: x, width: w, height: h, into: base)
            }
        }
        return result
    }

    // MARK: Core

    /// One filled symmetric span of a column, drawn with "over" compositing.
    private struct Span {
        var half: Float
        var r: Float
        var g: Float
        var b: Float
        var a: Float
    }

    /// Rasterizes `columns` (one per pixel) at `height` pixels.
    public static func bitmap(columns: [WaveformColumn], height: Int, style: WaveformStyle, tint: WaveformRGB) -> WaveformBitmap {
        let width = columns.count
        let h = max(1, height)
        guard width > 0 else { return WaveformBitmap(width: 0, height: h, pixels: []) }
        var pixels = [UInt8](repeating: 0, count: width * h * 4)
        let halfMax = Float(h) / 2 * fillFraction
        var spans = [Span](repeating: Span(half: 0, r: 0, g: 0, b: 0, a: 0), count: 6)
        pixels.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            spans.withUnsafeMutableBufferPointer { spanBuffer in
                guard let spanBase = spanBuffer.baseAddress else { return }
                for x in 0..<width {
                    let column = columns[x]
                    guard column.peak > 0 || column.rms > 0 else { continue }
                    let count: Int
                    switch style {
                    case .rgb, .simple:
                        count = fillSingle(column, style: style, tint: tint, halfMax: halfMax, into: spanBase)
                    case .threeBand:
                        count = fillBands(column, halfMax: halfMax, into: spanBase)
                    }
                    for s in 0..<count {
                        paint(spanBase[s], column: x, width: width, height: h, into: base)
                    }
                }
            }
        }
        return WaveformBitmap(width: width, height: h, pixels: pixels)
    }

    /// RGB and Simple: the lighter outer peak, then the RMS body on top. Returns the span count.
    private static func fillSingle(_ column: WaveformColumn, style: WaveformStyle, tint: WaveformRGB,
                                   halfMax: Float, into spans: UnsafeMutablePointer<Span>) -> Int {
        let (rgb, brightness) = WaveformColorMath.color(for: column, style: style, tint: tint)
        guard brightness > 0 else { return 0 }
        let peakHalf = WaveformColorMath.envelopeHeight(column.peak) * halfMax
        let rmsHalf = min(WaveformColorMath.envelopeHeight(column.rms) * halfMax, peakHalf)
        var n = 0
        if peakHalf > rmsHalf {
            let o = WaveformColorMath.outer(of: rgb)
            spans[n] = Span(half: peakHalf, r: o.r, g: o.g, b: o.b, a: brightness * WaveformColorMath.outerOpacity)
            n += 1
        }
        if rmsHalf > 0 {
            spans[n] = Span(half: rmsHalf, r: rgb.r, g: rgb.g, b: rgb.b, a: brightness)
            n += 1
        }
        return n
    }

    /// 3-band: each band's peak as a pale outer envelope and its RMS as a body in the band's colour, drawn from the
    /// tallest to the shortest so every band stays visible. Band heights use the same tilt as the colour mix and
    /// never exceed the whole signal's peak.
    private static func fillBands(_ column: WaveformColumn, halfMax: Float, into spans: UnsafeMutablePointer<Span>) -> Int {
        let tilt = WaveformColorMath.bandHeightTilt
        let cap = WaveformColorMath.envelopeHeight(column.peak) * halfMax
        guard cap > 0 else { return 0 }
        func height(_ value: UInt8, _ gain: Float) -> Float {
            min(cap, WaveformColorMath.envelopeHeight(linear: min(1, WaveformData.decode(value) * gain)) * halfMax)
        }
        let colours = [WaveformRGB.bass, WaveformRGB.mids, WaveformRGB.highs]
        var n = 0
        // Two passes (peaks, then RMS bodies), tallest first. Three bands: sort by index with a tiny network.
        for pass in 0..<2 {
            let values: (Float, Float, Float) = pass == 0
                ? (height(column.lowPeak, tilt.low), height(column.midPeak, tilt.mid), height(column.highPeak, tilt.high))
                : (height(column.lowRMS, tilt.low), height(column.midRMS, tilt.mid), height(column.highRMS, tilt.high))
            var order = (0, 1, 2)
            let v = [values.0, values.1, values.2]
            if v[order.0] < v[order.1] { swap(&order.0, &order.1) }
            if v[order.1] < v[order.2] { swap(&order.1, &order.2) }
            if v[order.0] < v[order.1] { swap(&order.0, &order.1) }
            for band in [order.0, order.1, order.2] where v[band] > 0.05 {
                let rgb = colours[band]
                if pass == 0 {
                    let o = WaveformColorMath.outer(of: rgb)
                    spans[n] = Span(half: v[band], r: o.r, g: o.g, b: o.b, a: bandOuterOpacity)
                } else {
                    spans[n] = Span(half: v[band], r: rgb.r, g: rgb.g, b: rgb.b, a: bandBodyOpacity)
                }
                n += 1
            }
        }
        return n
    }

    /// Composites one symmetric span into column `x` ("over", premultiplied). Rows are covered by their pixel
    /// coverage, which anti-aliases the top and bottom edges. Only the upper half is computed and mirrored.
    @inline(__always)
    private static func paint(_ span: Span, column x: Int, width: Int, height: Int, into base: UnsafeMutablePointer<UInt8>) {
        guard span.half > 0, span.a > 0 else { return }
        let centre = Float(height) / 2
        let lastUpper = (height - 1) / 2
        let firstRow = max(0, Int(centre - span.half - 1))
        guard firstRow <= lastUpper else { return }
        let stride = width * 4
        for y in firstRow...lastUpper {
            let distance = centre - (Float(y) + 0.5)
            let coverage = min(max(span.half - distance + 0.5, 0), 1)
            guard coverage > 0 else { continue }
            let a = span.a * coverage
            let sr = span.r * a, sg = span.g * a, sb = span.b * a
            let inv = 1 - a
            let top = base + y * stride + x * 4
            over(top, sr, sg, sb, a, inv)
            let mirror = height - 1 - y
            if mirror != y { over(base + mirror * stride + x * 4, sr, sg, sb, a, inv) }
        }
    }

    @inline(__always)
    private static func over(_ p: UnsafeMutablePointer<UInt8>, _ sr: Float, _ sg: Float, _ sb: Float, _ sa: Float, _ inv: Float) {
        p[0] = UInt8(min(255, sr * 255 + Float(p[0]) * inv + 0.5))
        p[1] = UInt8(min(255, sg * 255 + Float(p[1]) * inv + 0.5))
        p[2] = UInt8(min(255, sb * 255 + Float(p[2]) * inv + 0.5))
        p[3] = UInt8(min(255, sa * 255 + Float(p[3]) * inv + 0.5))
    }
}
