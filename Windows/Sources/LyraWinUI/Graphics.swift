import Foundation
import CLyraWinUI

// The drawing layer: a thin, allocation-light Swift face over the Direct2D host in CLyraWinUI.
// Everything here is main-thread only (the Direct2D device context is single threaded).

/// A colour ramp. The stop collection is created lazily on the GPU and recreated after device loss by the host.
public final class Gradient {
    let handle: OpaquePointer
    public let stops: [(Double, Color)]
    public init(_ stops: [(Double, Color)]) {
        self.stops = stops
        var flat: [Float] = []
        for (p, c) in stops { flat += [Float(p), Float(c.r), Float(c.g), Float(c.b), Float(c.a)] }
        handle = flat.withUnsafeBufferPointer { lw_gradient_create($0.baseAddress, Int32(stops.count)) }
    }
    public convenience init(_ a: Color, _ b: Color) { self.init([(0, a), (1, b)]) }
    deinit { lw_gradient_destroy(handle) }
}

/// What a fill or stroke paints with. Gradient geometry is expressed in the canvas's local coordinates.
public enum Paint {
    case solid(Color)
    case linear(Gradient, from: Point, to: Point)
    case radial(Gradient, center: Point, rx: Double, ry: Double)
}

extension Color {
    public var paint: Paint { .solid(self) }
}

public enum PathElement: Hashable {
    case move(Point)
    case line(Point)
    case cubic(Point, Point, Point)
    case quad(Point, Point)
    case arc(to: Point, rx: Double, ry: Double, rotation: Double, clockwise: Bool, large: Bool)
    case close
}

/// A vector path, built once and drawn many times. Device independent.
public final class Path {
    public private(set) var elements: [PathElement] = []
    private var handle: OpaquePointer?      // borrowed from `owner`'s shared path cache
    private var handleGeneration = 0
    private weak var owner: Graphics?
    public init() {}
    public init(_ build: (Path) -> Void) { build(self) }

    @discardableResult public func move(_ p: Point) -> Path { elements.append(.move(p)); invalidate(); return self }
    @discardableResult public func line(_ p: Point) -> Path { elements.append(.line(p)); invalidate(); return self }
    @discardableResult public func cubic(_ c1: Point, _ c2: Point, _ p: Point) -> Path {
        elements.append(.cubic(c1, c2, p)); invalidate(); return self
    }
    @discardableResult public func quad(_ c: Point, _ p: Point) -> Path { elements.append(.quad(c, p)); invalidate(); return self }
    @discardableResult public func arc(to p: Point, rx: Double, ry: Double, rotation: Double = 0, clockwise: Bool = true,
                                       large: Bool = false) -> Path {
        elements.append(.arc(to: p, rx: rx, ry: ry, rotation: rotation, clockwise: clockwise, large: large)); invalidate(); return self
    }
    @discardableResult public func close() -> Path { elements.append(.close); invalidate(); return self }

    private func invalidate() { handle = nil }

    /// The device geometry for this path. Paths with the same elements share one geometry (kept by `Graphics`), so a path a
    /// view rebuilds every frame (a playhead triangle, a cue flag) reuses the geometry, and the tessellation Direct2D caches
    /// on it, instead of creating a new one per frame.
    func resolve(_ g: Graphics) -> OpaquePointer? {
        if let h = handle, owner === g, handleGeneration == g.pathGeneration { return h }
        let h = g.sharedPath(elements)
        handle = h
        owner = g
        handleGeneration = g.pathGeneration
        return h
    }

    fileprivate static func create(_ elements: [PathElement], _ g: Graphics) -> OpaquePointer? {
        var ops: [UInt8] = []
        var pts: [Float] = []
        func f(_ p: Point) { pts.append(Float(p.x)); pts.append(Float(p.y)) }
        for e in elements {
            switch e {
            case .move(let p): ops.append(0); f(p)
            case .line(let p): ops.append(1); f(p)
            case .cubic(let a, let b, let c): ops.append(2); f(a); f(b); f(c)
            case .close: ops.append(3)
            case .quad(let a, let b): ops.append(4); f(a); f(b)
            case .arc(let p, let rx, let ry, let rot, let cw, let large):
                ops.append(5); f(p); pts += [Float(rx), Float(ry), Float(rot), cw ? 1 : 0, large ? 1 : 0]
            }
        }
        return ops.withUnsafeBufferPointer { o in
            pts.withUnsafeBufferPointer { p in
                lw_path_create(g.handle, o.baseAddress, Int32(ops.count), p.baseAddress, Int32(pts.count))
            }
        }
    }

    /// A rectangle with independently rounded corners and an optional chamfer on the top-left corner
    /// (the keycap outline). Radii and chamfer are clamped to half the shorter side.
    public static func chamferedRect(_ r: Rect, chamfer: Double, radius: Double) -> Path {
        let m = min(r.width, r.height) / 2
        let c = min(chamfer, m), rad = min(radius, m)
        let p = Path()
        if c > 0 { p.move(Point(r.minX + c, r.minY)) } else { p.move(Point(r.minX + rad, r.minY)) }
        p.line(Point(r.maxX - rad, r.minY))
        p.arc(to: Point(r.maxX, r.minY + rad), rx: rad, ry: rad)
        p.line(Point(r.maxX, r.maxY - rad))
        p.arc(to: Point(r.maxX - rad, r.maxY), rx: rad, ry: rad)
        p.line(Point(r.minX + rad, r.maxY))
        p.arc(to: Point(r.minX, r.maxY - rad), rx: rad, ry: rad)
        if c > 0 {
            p.line(Point(r.minX, r.minY + c))
            p.line(Point(r.minX + c, r.minY))
        } else {
            p.line(Point(r.minX, r.minY + rad))
            p.arc(to: Point(r.minX + rad, r.minY), rx: rad, ry: rad)
        }
        return p.close()
    }

    /// An arc (not closed) of an ellipse from `start` to `end` radians (0 = +x, increasing clockwise on screen).
    public static func arcStroke(center: Point, radius: Double, start: Double, end: Double) -> Path {
        let p = Path()
        let sweep = end - start
        func pt(_ a: Double) -> Point { Point(center.x + cos(a) * radius, center.y + sin(a) * radius) }
        p.move(pt(start))
        // Split long sweeps in halves so no single segment reaches 180 degrees.
        let segs = max(1, Int((abs(sweep) / (Double.pi * 0.9)).rounded(.up)))
        for i in 1...segs {
            let a = start + sweep * Double(i) / Double(segs)
            p.arc(to: pt(a), rx: radius, ry: radius, clockwise: sweep >= 0)
        }
        return p
    }
}

public enum TextAlign: Int32 { case leading = 0, center = 1, trailing = 2 }

public struct TextStyle: Hashable {
    public var family: String
    public var size: Double
    public var weight: Int
    public var italic: Bool
    public var align: TextAlign
    public var letterSpacing: Double
    public init(family: String = "Segoe UI Variable Text", size: Double = 13, weight: Int = 400, italic: Bool = false,
                align: TextAlign = .leading, letterSpacing: Double = 0) {
        self.family = family; self.size = size; self.weight = weight; self.italic = italic
        self.align = align; self.letterSpacing = letterSpacing
    }
    public func with(size: Double? = nil, weight: Int? = nil, align: TextAlign? = nil, letterSpacing: Double? = nil) -> TextStyle {
        var s = self
        if let size { s.size = size }
        if let weight { s.weight = weight }
        if let align { s.align = align }
        if let letterSpacing { s.letterSpacing = letterSpacing }
        return s
    }
}

private struct TextKey: Hashable {
    let text: String
    let style: TextStyle
    let maxWidth: Double
    let ellipsis: Bool
}

/// The shared GPU device: D3D11 + D2D device context + DirectWrite. Created once per app.
public final class Graphics {
    let handle: OpaquePointer
    private var textCache: [TextKey: OpaquePointer] = [:]
    private var textMetrics: [TextKey: (Double, Double, Double)] = [:]
    public static let maxCachedLayouts = 1024
    public private(set) var textLayoutsCreated = 0

    public init?(forceWARP: Bool = false) {
        guard let h = lw_gfx_create(forceWARP ? 1 : 0) else { return nil }
        handle = h
    }
    private var pathCache: [[PathElement]: OpaquePointer] = [:]
    /// Bumped when the shared path cache is emptied, so a Path drops the geometry it borrowed.
    fileprivate(set) var pathGeneration = 0
    public static let maxCachedPaths = 512

    fileprivate func sharedPath(_ elements: [PathElement]) -> OpaquePointer? {
        if let h = pathCache[elements] { return h }
        guard let h = Path.create(elements, self) else { return nil }
        pathCache[elements] = h
        return h
    }

    deinit {
        for (_, t) in textCache { lw_text_destroy(t) }
        for (_, p) in pathCache { lw_path_destroy(p) }
        lw_gfx_destroy(handle)
    }

    public var isWARP: Bool { lw_gfx_is_warp(handle) != 0 }
    /// Bumped on every device recreation. Device-dependent caches compare against it.
    public var epoch: UInt64 { lw_gfx_epoch(handle) }
    @discardableResult public func simulateDeviceLoss() -> Bool { lw_gfx_simulate_device_loss(handle) != 0 }

    /// Call between frames. Drops text layouts when the cache grows past its cap.
    public func trimCaches() {
        if pathCache.count > Graphics.maxCachedPaths {
            for (_, p) in pathCache { lw_path_destroy(p) }
            pathCache.removeAll(keepingCapacity: true)
            pathGeneration += 1
        }
        if textCache.count > Graphics.maxCachedLayouts {
            for (_, t) in textCache { lw_text_destroy(t) }
            textCache.removeAll(keepingCapacity: true)
            textMetrics.removeAll(keepingCapacity: true)
        }
    }

    private var familyFallbacks: [String: String] = [:]
    /// The numeral face is Cascadia Mono where installed (Windows 11) and Consolas elsewhere.
    public static let numeralFamily = "Cascadia Mono"
    func resolvedFamily(_ family: String) -> String {
        guard family == Graphics.numeralFamily else { return family }
        if let r = familyFallbacks[family] { return r }
        let r = family.withCString { lw_font_family_exists(handle, $0) } != 0 ? family : "Consolas"
        familyFallbacks[family] = r
        return r
    }

    fileprivate func layout(_ text: String, _ style: TextStyle, maxWidth: Double, ellipsis: Bool) -> OpaquePointer? {
        let key = TextKey(text: text, style: style, maxWidth: maxWidth, ellipsis: ellipsis)
        if let t = textCache[key] { return t }
        let family = resolvedFamily(style.family)
        let t = text.withCString { s in
            family.withCString { f in
                lw_text_create(handle, s, f, Float(style.size), Int32(style.weight), style.italic ? 1 : 0, style.align.rawValue,
                               Float(maxWidth), 0, Float(style.letterSpacing), 0, ellipsis ? 1 : 0)
            }
        }
        if let t {
            textCache[key] = t
            textLayoutsCreated += 1
            var w: Float = 0, h: Float = 0, b: Float = 0
            lw_text_metrics(t, &w, &h, &b)
            textMetrics[key] = (Double(w), Double(h), Double(b))
        }
        return t
    }

    /// Size of single-line text (width, height) in DIPs, and its baseline offset.
    public func measure(_ text: String, _ style: TextStyle, maxWidth: Double = 0) -> (width: Double, height: Double, baseline: Double) {
        let key = TextKey(text: text, style: style, maxWidth: maxWidth, ellipsis: maxWidth > 0)
        if textMetrics[key] == nil { _ = layout(text, style, maxWidth: maxWidth, ellipsis: maxWidth > 0) }
        let m = textMetrics[key] ?? (0, 0, 0)
        return (m.0, m.1, m.2)
    }
}

/// Immediate-mode drawing surface with a local origin. Views receive a Canvas translated to their own
/// top-left, so they draw in local coordinates. Canvases are cheap value types.
public struct Canvas {
    public let graphics: Graphics
    public let originX: Double
    public let originY: Double
    /// Device pixels per DIP of the current target (used to snap cached bitmaps to whole pixels).
    public let scale: Double
    /// The window snapshot (whole window, device pixels, window origin at 0,0) that sits under what a live frame draws on top of
    /// it, and its version; nil when drawing offscreen. Lets a view round the corners of square-drawn content cheaply
    /// (`RoundedCorners`).
    public let backdrop: GPUBitmap?
    public let backdropGeneration: UInt64
    var g: OpaquePointer { graphics.handle }

    public init(graphics: Graphics, originX: Double = 0, originY: Double = 0, scale: Double = 1, backdrop: GPUBitmap? = nil,
                backdropGeneration: UInt64 = 0) {
        self.graphics = graphics; self.originX = originX; self.originY = originY; self.scale = scale; self.backdrop = backdrop
        self.backdropGeneration = backdropGeneration
    }

    public func translated(_ dx: Double, _ dy: Double) -> Canvas {
        Canvas(graphics: graphics, originX: originX + dx, originY: originY + dy, scale: scale, backdrop: backdrop, backdropGeneration: backdropGeneration)
    }

    private func setPaint(_ p: Paint) {
        switch p {
        case .solid(let c): lw_set_brush_solid(g, Float(c.r), Float(c.g), Float(c.b), Float(c.a))
        case .linear(let gr, let a, let b):
            lw_set_brush_linear(g, gr.handle, Float(a.x + originX), Float(a.y + originY), Float(b.x + originX), Float(b.y + originY))
        case .radial(let gr, let c, let rx, let ry):
            lw_set_brush_radial(g, gr.handle, Float(c.x + originX), Float(c.y + originY), Float(rx), Float(ry))
        }
    }

    public func clear(_ c: Color) { lw_clear(g, Float(c.r), Float(c.g), Float(c.b), Float(c.a)) }

    public func fillRect(_ r: Rect, _ p: Paint) {
        setPaint(p)
        lw_fill_rect(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height))
    }
    public func fillRect(_ r: Rect, _ c: Color) { fillRect(r, .solid(c)) }

    public func strokeRect(_ r: Rect, _ p: Paint, width: Double = 1) {
        setPaint(p)
        lw_stroke_rect(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height), Float(width))
    }
    public func strokeRect(_ r: Rect, _ c: Color, width: Double = 1) { strokeRect(r, .solid(c), width: width) }

    public func fillRoundedRect(_ r: Rect, radius: Double, _ p: Paint) {
        setPaint(p)
        lw_fill_rrect(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height), Float(radius), Float(radius))
    }
    public func fillRoundedRect(_ r: Rect, radius: Double, _ c: Color) { fillRoundedRect(r, radius: radius, .solid(c)) }

    public func strokeRoundedRect(_ r: Rect, radius: Double, _ p: Paint, width: Double = 1) {
        setPaint(p)
        lw_stroke_rrect(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height), Float(radius), Float(radius), Float(width))
    }
    public func strokeRoundedRect(_ r: Rect, radius: Double, _ c: Color, width: Double = 1) {
        strokeRoundedRect(r, radius: radius, .solid(c), width: width)
    }

    public func fillEllipse(center: Point, rx: Double, ry: Double, _ p: Paint) {
        setPaint(p)
        lw_fill_ellipse(g, Float(center.x + originX), Float(center.y + originY), Float(rx), Float(ry))
    }
    public func fillCircle(center: Point, radius: Double, _ p: Paint) { fillEllipse(center: center, rx: radius, ry: radius, p) }
    public func fillCircle(center: Point, radius: Double, _ c: Color) { fillEllipse(center: center, rx: radius, ry: radius, .solid(c)) }

    public func strokeEllipse(center: Point, rx: Double, ry: Double, _ p: Paint, width: Double = 1) {
        setPaint(p)
        lw_stroke_ellipse(g, Float(center.x + originX), Float(center.y + originY), Float(rx), Float(ry), Float(width))
    }
    public func strokeCircle(center: Point, radius: Double, _ c: Color, width: Double = 1) {
        strokeEllipse(center: center, rx: radius, ry: radius, .solid(c), width: width)
    }

    public func line(from a: Point, to b: Point, _ p: Paint, width: Double = 1, roundCaps: Bool = false) {
        setPaint(p)
        lw_line(g, Float(a.x + originX), Float(a.y + originY), Float(b.x + originX), Float(b.y + originY), Float(width), roundCaps ? 1 : 0)
    }
    public func line(from a: Point, to b: Point, _ c: Color, width: Double = 1, roundCaps: Bool = false) {
        line(from: a, to: b, .solid(c), width: width, roundCaps: roundCaps)
    }

    public func fill(_ path: Path, at p: Point = .zero, _ paint: Paint) {
        setPaint(paint)
        if let h = path.resolve(graphics) { lw_fill_path(g, h, Float(p.x + originX), Float(p.y + originY)) }
    }
    public func fill(_ path: Path, at p: Point = .zero, _ c: Color) { fill(path, at: p, .solid(c)) }

    public func stroke(_ path: Path, at p: Point = .zero, _ paint: Paint, width: Double = 1, roundJoins: Bool = true) {
        setPaint(paint)
        if let h = path.resolve(graphics) { lw_stroke_path(g, h, Float(p.x + originX), Float(p.y + originY), Float(width), roundJoins ? 1 : 0) }
    }
    public func stroke(_ path: Path, at p: Point = .zero, _ c: Color, width: Double = 1, roundJoins: Bool = true) {
        stroke(path, at: p, .solid(c), width: width, roundJoins: roundJoins)
    }

    // Clips are a strict stack: every push must be matched by one pop (the host pops stragglers at frame end).
    public func pushClip(_ r: Rect) {
        lw_push_clip_rect(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height))
    }
    public func pushRoundedClip(_ r: Rect, radius: Double) {
        lw_push_clip_rrect(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height), Float(radius), Float(radius))
    }
    /// A clip with a hard (aliased) edge, for repainting a region of a cached bitmap on whole device pixels.
    public func pushHardClip(_ r: Rect) {
        lw_push_clip_rect_aliased(g, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height))
    }
    public func popClip() { lw_pop_clip(g) }
    public func pushOpacity(_ o: Double) { lw_push_opacity(g, Float(o)) }
    public func popOpacity() { lw_pop_opacity(g) }

    public func withClip(_ r: Rect, _ body: () -> Void) { pushClip(r); body(); popClip() }
    public func withRoundedClip(_ r: Rect, radius: Double, _ body: () -> Void) { pushRoundedClip(r, radius: radius); body(); popClip() }

    // MARK: Text

    /// Draws one line of text with its top-left at `p`.
    public func text(_ s: String, at p: Point, style: TextStyle, color: Color) {
        guard !s.isEmpty, let t = graphics.layout(s, style, maxWidth: 0, ellipsis: false) else { return }
        lw_set_brush_solid(g, Float(color.r), Float(color.g), Float(color.b), Float(color.a))
        lw_draw_text(g, t, Float(p.x + originX), Float(p.y + originY))
    }

    /// Draws one line inside `r`, honouring `style.align` horizontally and centring vertically. Long text is
    /// trimmed with an ellipsis.
    public func text(_ s: String, in r: Rect, style: TextStyle, color: Color, ellipsis: Bool = true) {
        guard !s.isEmpty, r.width > 0 else { return }
        let m = graphics.measure(s, style)
        let useWidth = ellipsis && m.width > r.width + 0.5
        guard let t = graphics.layout(s, style, maxWidth: useWidth || style.align != .leading ? r.width : 0, ellipsis: useWidth) else { return }
        lw_set_brush_solid(g, Float(color.r), Float(color.g), Float(color.b), Float(color.a))
        let x: Double
        if useWidth || style.align != .leading { x = r.x } else { x = r.x }
        lw_draw_text(g, t, Float(x + originX), Float((r.midY - m.height / 2).rounded() + originY))
    }

    /// Embossed legend: a dark lower edge and a faint upper-left highlight under the glyphs (top-left light).
    public func embossedText(_ s: String, in r: Rect, style: TextStyle, color: Color) {
        text(s, in: r.offsetBy(0, 1), style: style, color: Color(0, 0, 0, 0.65))
        text(s, in: r.offsetBy(0, -0.5), style: style, color: Color(1, 1, 1, 0.12))
        text(s, in: r, style: style, color: color)
    }

    // MARK: Bitmaps

    public func draw(_ bitmap: GPUBitmap, at p: Point, opacity: Double = 1) {
        // Snap to whole device pixels so a 1:1 bitmap blit never resamples.
        let ax = ((p.x + originX) * scale).rounded() / scale, ay = ((p.y + originY) * scale).rounded() / scale
        lw_draw_bitmap(g, bitmap.handle, Float(ax), Float(ay), Float(opacity))
    }
    public func draw(_ bitmap: GPUBitmap, in r: Rect, opacity: Double = 1) {
        lw_draw_bitmap_scaled(g, bitmap.handle, Float(r.x + originX), Float(r.y + originY), Float(r.width), Float(r.height), Float(opacity))
    }
}

/// A GPU bitmap that can be rendered into and drawn like a sprite.
public final class GPUBitmap {
    let handle: OpaquePointer
    public let size: Size
    public let scale: Double
    private unowned let graphics: Graphics

    public init?(graphics: Graphics, size: Size, scale: Double) {
        guard let h = lw_bitmap_create(graphics.handle, Float(size.width), Float(size.height), Float(scale)) else { return nil }
        handle = h
        self.size = size
        self.scale = scale
        self.graphics = graphics
    }

    /// Loads an image file (PNG/JPEG/...) via WIC.
    public init?(graphics: Graphics, file path: String, scale: Double = 1) {
        guard let h = path.withCString({ lw_bitmap_load_file(graphics.handle, $0, Float(scale)) }) else { return nil }
        var w: Int32 = 0, hh: Int32 = 0
        lw_bitmap_pixel_size(h, &w, &hh)
        handle = h
        size = Size(Double(w) / scale, Double(hh) / scale)
        self.scale = scale
        self.graphics = graphics
    }

    /// Decodes image bytes (PNG/JPEG/...) via WIC.
    public init?(graphics: Graphics, imageData: Data, scale: Double = 1) {
        let made: OpaquePointer? = imageData.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return lw_bitmap_load_memory(graphics.handle, base, raw.count, Float(scale))
        }
        guard let h = made else { return nil }
        var w: Int32 = 0, hh: Int32 = 0
        lw_bitmap_pixel_size(h, &w, &hh)
        handle = h
        size = Size(Double(w) / scale, Double(hh) / scale)
        self.scale = scale
        self.graphics = graphics
    }

    /// Uploads premultiplied 8-bit pixels (`rgba: true` = R,G,B,A byte order, swizzled to the GPU's BGRA while copying;
    /// false = already BGRA). `scale` is the device pixels per DIP the image was made for. Nil for empty or short input.
    public init?(graphics: Graphics, pixels: [UInt8], width: Int, height: Int, scale: Double = 1, rgba: Bool = true) {
        guard width > 0, height > 0, scale > 0, pixels.count >= width * height * 4 else { return nil }
        let h: OpaquePointer? = pixels.withUnsafeBufferPointer {
            lw_bitmap_create_from_pixels(graphics.handle, $0.baseAddress, Int32(width), Int32(height), Int32(width * 4), Float(scale), rgba ? 1 : 0)
        }
        guard let h else { return nil }
        handle = h
        size = Size(Double(width) / scale, Double(height) / scale)
        self.scale = scale
        self.graphics = graphics
    }
    deinit { lw_bitmap_destroy(handle) }

    /// False after a device loss until the owner re-renders it.
    public var isValid: Bool { lw_bitmap_valid(handle) != 0 }
    public var pixelSize: (width: Int, height: Int) {
        var w: Int32 = 0, h: Int32 = 0
        lw_bitmap_pixel_size(handle, &w, &h)
        return (Int(w), Int(h))
    }

    /// Renders into the bitmap. Returns false when the bitmap is invalid or a draw is already in flight.
    @discardableResult
    public func render(clear: Color? = .clear, _ body: (Canvas) -> Void) -> Bool {
        let c = clear ?? .clear
        guard lw_bitmap_begin(handle, clear == nil ? 0 : 1, Float(c.r), Float(c.g), Float(c.b), Float(c.a)) != 0 else { return false }
        body(Canvas(graphics: graphics))
        return lw_bitmap_end(handle) != 0
    }

    /// Premultiplied BGRA, row-major, `pixelSize.width * 4` bytes per row.
    public func readPixels() -> [UInt8]? {
        let (w, h) = pixelSize
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let ok = out.withUnsafeMutableBufferPointer { lw_bitmap_read_pixels(handle, $0.baseAddress, Int32(w * 4)) }
        return ok != 0 ? out : nil
    }

    @discardableResult public func savePNG(_ path: String) -> Bool {
        path.withCString { lw_bitmap_save_png(handle, $0) } != 0
    }
}
