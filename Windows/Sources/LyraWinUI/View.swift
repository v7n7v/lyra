import CLyraWinUI
/// Base class of the retained view tree. Main thread only.
///
/// Coordinates: every view draws and hit-tests in its own local space (origin at its top-left);
/// `frame` positions it inside its superview. Static content should live in a `CachedLayer`
/// (rendered in `prepare`, blitted in `draw`); only genuinely moving parts draw every frame.
@MainActor
open class View {
    public var frame: Rect {
        didSet {
            if frame != oldValue {
                if frame.size != oldValue.size {
                    needsLayout = true
                    for s in subviews where s.fillsSuperview { s.frame = bounds }
                    frameSizeDidChange()
                }
                setNeedsDisplay()
            }
        }
    }
    /// When true the view always covers its superview's bounds (set when it is added and whenever the superview resizes),
    /// like the window's root content following the window size.
    public var fillsSuperview = false {
        didSet { if fillsSuperview, let s = superview { frame = s.bounds } }
    }
    public var bounds: Rect { Rect(0, 0, frame.width, frame.height) }
    public internal(set) weak var superview: View?
    public private(set) var subviews: [View] = []
    public internal(set) weak var window: Window? {
        didSet { if window !== oldValue { for s in subviews { s.window = window }; windowDidChange(from: oldValue) } }
    }

    public var isHidden = false { didSet { if isHidden != oldValue { window?.invalidate(self, force: true) } } }
    /// Disabled controls draw dimmed and ignore interaction.
    public var isEnabled = true { didSet { if isEnabled != oldValue { setNeedsDisplay() } } }
    /// When false the view is transparent to the mouse (hit testing falls through to what is behind).
    public var isHitTestable = true
    public var clipsToBounds = false
    /// Opacity of this view and its subtree (1 = opaque). Used for cross-fades; changing it re-renders the static layer.
    public var alpha = 1.0 { didSet { if alpha != oldValue { setNeedsDisplay() } } }
    public var needsLayout = true
    /// For stack layouts: the size this view wants along the stack axis (nil = take the proposed size).
    public var intrinsicSize: Size?
    /// For stack layouts: share of the leftover space (0 = fixed at its intrinsic size).
    public var flex: Double = 0

    public init(frame: Rect = .zero) { self.frame = frame }

    // MARK: Hierarchy

    public func addSubview(_ v: View) {
        v.removeFromSuperview()
        v.superview = self
        subviews.append(v)
        if v.fillsSuperview { v.frame = bounds }
        v.window = window
        needsLayout = true
        setNeedsDisplay()
    }

    public func removeFromSuperview() {
        guard let s = superview else { return }
        s.subviews.removeAll { $0 === self }
        superview = nil
        window?.viewWillLeave(self)
        window = nil
        s.needsLayout = true
        s.setNeedsDisplay()
    }

    public func isDescendant(of v: View) -> Bool {
        var cur: View? = self
        while let c = cur { if c === v { return true }; cur = c.superview }
        return false
    }

    // MARK: Overridables

    open func frameSizeDidChange() {}
    open func windowDidChange(from old: Window?) {}
    open func layoutSubviews() {}
    /// Draws this view's own content (before its children).
    open func draw(_ canvas: Canvas) {}
    /// Draws on top of the children.
    open func drawOverlay(_ canvas: Canvas) {}
    /// Render cached layers here. Called every frame before drawing, outside the frame's draw session.
    open func prepare(graphics: Graphics, scale: Double) {}
    open var cursor: Cursor { .arrow }
    open var acceptsFirstResponder: Bool { false }
    open func becomeFirstResponder() {}
    open func resignFirstResponder() {}

    open func mouseDown(_ e: MouseEvent) {}
    open func mouseUp(_ e: MouseEvent) {}
    open func mouseDragged(_ e: MouseEvent) {}
    open func mouseMoved(_ e: MouseEvent) {}
    open func mouseEntered() {}
    open func mouseExited() {}
    /// A mouse gesture was interrupted (capture lost); abandon any drag in progress.
    open func mouseCancelled() {}
    /// Return true if handled; otherwise the event bubbles to the superview.
    open func scrollWheel(_ e: ScrollEvent) -> Bool { false }
    /// Return true if handled; otherwise the event bubbles to the superview.
    open func keyDown(_ e: KeyEvent) -> Bool { false }
    open func keyUp(_ e: KeyEvent) -> Bool { false }

    // MARK: Display

    /// Dynamic views (meters, fader caps, playheads) are drawn every frame on top of the cached static snapshot of the rest
    /// of the tree and never invalidate it; static views re-render the snapshot only when they change.
    public var isDynamic = false

    /// Opt-in for a `isDynamic` view whose pixels change rarely (knobs, faders, readouts): its output is rasterized into the window's
    /// snapshot like a static view, and a change repaints only the small region it covers (clear, then redraw the static tree
    /// there) instead of drawing it again on every frame. Frames where it did not change cost it nothing.
    /// Invalidation: `setNeedsDisplay()` marks it stale; if `dynamicContentKey` is non-nil it is the exact state key instead
    /// (stale marks are ignored while the key and the window rect are unchanged). A change of device, scale or window size
    /// repaints the whole snapshot, which repaints the view too.
    public var cachesDynamicContent = false
    /// A key for everything that affects this view's pixels (value, state, colours, size...), or nil to rely on `setNeedsDisplay()`.
    open var dynamicContentKey: Int? { nil }
    /// How far (DIPs) the view may paint beyond its bounds (focus rings, shadows); the repainted region is grown by this.
    public var dynamicContentBleed = 4.0
    var isRetained: Bool { isDynamic && cachesDynamicContent }
    /// Window-space region and key last rasterized into the snapshot (nil = never / needs a repaint).
    var rasterRegion: Rect?
    var rasterKey: Int?
    var rasterStale = true

    public func setNeedsDisplay() { window?.invalidate(self) }
    public func setNeedsLayout() { needsLayout = true; setNeedsDisplay() }

    /// Lays out this subtree where needed.
    public func layoutIfNeeded() {
        if needsLayout { needsLayout = false; layoutSubviews() }
        for s in subviews { s.layoutIfNeeded() }
    }

    func prepareTree(graphics: Graphics, scale: Double) {
        if isHidden { return }
        prepare(graphics: graphics, scale: scale)
        if isRetained { window?.refreshRetained(self) }
        for s in subviews { s.prepareTree(graphics: graphics, scale: scale) }
    }

    enum DrawPass { case all, staticOnly, dynamicOnly }

    /// Draws this subtree. `cull`, when set, is a window-space rectangle: only views that can touch it draw (repainting one
    /// region of the snapshot). `windowSpaceRect` of a view is its frame in window coordinates, which is the canvas origin.
    func drawTree(_ canvas: Canvas, pass: DrawPass = .all, cull: Rect? = nil) {
        if isHidden { return }
        let retained = isRetained
        if pass == .staticOnly && isDynamic && !retained { return }
        // A retained view lives in the snapshot: the per-frame pass never draws it.
        if pass == .dynamicOnly && retained { return }
        let local = canvas.translated(frame.x, frame.y)
        if let cull, !Rect(local.originX, local.originY, frame.width, frame.height).inset(-View.cullMargin).intersects(cull) { return }
        if retained && pass == .staticOnly {
            // Remember what the snapshot now holds for this view.
            rasterRegion = Rect(local.originX, local.originY, frame.width, frame.height).inset(-dynamicContentBleed)
            rasterKey = dynamicContentKey
            rasterStale = false
        }
        if clipsToBounds { local.pushClip(bounds) }
        if alpha < 1 { local.pushOpacity(alpha) }
        if pass == .dynamicOnly && isDynamic {
            if lw_prof_enabled() != 0 {
                let w0 = lw_time_seconds(), c0 = lw_thread_cpu_seconds(), p0 = lw_prof_primitives()
                draw(local)
                lw_prof_add2("dyn." + String(describing: type(of: self)), lw_time_seconds() - w0, lw_thread_cpu_seconds() - c0, lw_prof_primitives() - p0)
            } else {
                draw(local)
            }
            for s in subviews { s.drawTree(local, pass: .all) }
            drawOverlay(local)
        } else if retained {
            // Inside the snapshot a retained view brings its whole subtree.
            draw(local)
            for s in subviews { s.drawTree(local, pass: .all, cull: cull) }
            drawOverlay(local)
        } else {
            if pass != .dynamicOnly { draw(local) }
            for s in subviews { s.drawTree(local, pass: pass, cull: cull) }
            if pass != .dynamicOnly { drawOverlay(local) }
        }
        if alpha < 1 { local.popOpacity() }
        if clipsToBounds { local.popClip() }
    }

    /// Views are assumed to paint within this distance of their frame when a region of the snapshot is repainted.
    static let cullMargin = 24.0

    // MARK: Hit testing and coordinates

    /// `point` is in this view's local space. Returns the deepest visible, hit-testable view containing it.
    open func hitTest(_ point: Point) -> View? {
        guard !isHidden, bounds.contains(point) else { return nil }
        for s in subviews.reversed() {
            if let h = s.hitTest(Point(point.x - s.frame.x, point.y - s.frame.y)) { return h }
        }
        return isHitTestable ? self : nil
    }

    /// The point in window coordinates for a local point.
    public func convertToWindow(_ p: Point) -> Point {
        var q = p
        var cur: View? = self
        while let c = cur { q = Point(q.x + c.frame.x, q.y + c.frame.y); cur = c.superview }
        return q
    }

    public func convertFromWindow(_ p: Point) -> Point {
        let o = convertToWindow(.zero)
        return Point(p.x - o.x, p.y - o.y)
    }

    public func convert(_ p: Point, to other: View) -> Point { other.convertFromWindow(convertToWindow(p)) }

    /// Focusable views in tree order (for Tab navigation).
    func collectFocusable(into out: inout [View]) {
        if isHidden || !isEnabled { return }
        if acceptsFirstResponder { out.append(self) }
        for s in subviews { s.collectFocusable(into: &out) }
    }

    public var isFirstResponder: Bool { window?.firstResponder === self }
    public func makeFirstResponder() { window?.makeFirstResponder(self) }
}

// MARK: - Layout helpers

/// Lays children out in a row or column. Children with `flex > 0` share the leftover space in proportion;
/// others take their `intrinsicSize` (along the axis) or their current frame size.
public final class StackView: View {
    public enum Axis { case horizontal, vertical }
    public enum CrossAlignment { case fill, start, center, end }
    public var axis: Axis { didSet { setNeedsLayout() } }
    public var spacing: Double { didSet { setNeedsLayout() } }
    public var insets: Insets { didSet { setNeedsLayout() } }
    public var crossAlignment: CrossAlignment { didSet { setNeedsLayout() } }

    public init(axis: Axis, spacing: Double = 8, insets: Insets = .zero, crossAlignment: CrossAlignment = .fill,
                frame: Rect = .zero) {
        self.axis = axis; self.spacing = spacing; self.insets = insets; self.crossAlignment = crossAlignment
        super.init(frame: frame)
    }

    /// Frames for `children` sizes inside `bounds`, as a pure function (used by tests and `layoutSubviews`).
    public static func computeFrames(axis: Axis, bounds: Rect, insets: Insets, spacing: Double,
                                     crossAlignment: CrossAlignment, items: [(length: Double, flex: Double, cross: Double)]) -> [Rect] {
        let inner = bounds.inset(insets)
        let total = axis == .horizontal ? inner.width : inner.height
        let crossTotal = axis == .horizontal ? inner.height : inner.width
        let fixed = items.reduce(0) { $0 + ($1.flex > 0 ? 0 : $1.length) } + spacing * Double(max(0, items.count - 1))
        let flexSum = items.reduce(0) { $0 + $1.flex }
        let leftover = max(0, total - fixed)
        var pos = axis == .horizontal ? inner.x : inner.y
        var out: [Rect] = []
        for it in items {
            let len = it.flex > 0 && flexSum > 0 ? leftover * it.flex / flexSum : it.length
            var cross = crossTotal
            var crossPos = axis == .horizontal ? inner.y : inner.x
            if crossAlignment != .fill {
                cross = min(it.cross, crossTotal)
                switch crossAlignment {
                case .start, .fill: break
                case .center: crossPos += (crossTotal - cross) / 2
                case .end: crossPos += crossTotal - cross
                }
            }
            out.append(axis == .horizontal ? Rect(pos, crossPos, len, cross) : Rect(crossPos, pos, cross, len))
            pos += len + spacing
        }
        return out
    }

    public override func layoutSubviews() {
        let items = subviews.filter { !$0.isHidden }.map { v -> (length: Double, flex: Double, cross: Double) in
            let isize = v.intrinsicSize ?? v.frame.size
            return axis == .horizontal ? (isize.width, v.flex, isize.height) : (isize.height, v.flex, isize.width)
        }
        let frames = StackView.computeFrames(axis: axis, bounds: bounds, insets: insets, spacing: spacing,
                                             crossAlignment: crossAlignment, items: items)
        for (v, f) in zip(subviews.filter { !$0.isHidden }, frames) { v.frame = f }
    }
}

/// A plain container with a fill, border and corner radius drawn from a cached layer.
public final class Panel: View {
    public var fill: Color? { didSet { layer.invalidate(); setNeedsDisplay() } }
    public var border: Color? { didSet { layer.invalidate(); setNeedsDisplay() } }
    public var cornerRadius: Double { didSet { layer.invalidate(); setNeedsDisplay() } }
    /// The raised console material: subtle top-left to bottom-right gradient and a top-left rim light.
    public var material: Bool { didSet { layer.invalidate(); setNeedsDisplay() } }
    /// The Mac's anodised console panel (HardwareSurface): a top-to-bottom gradient and a rim that goes from a light
    /// top edge to a dark bottom edge. Overrides `fill`/`border`/`material`.
    public var hardware = false { didSet { layer.invalidate(); setNeedsDisplay() } }
    private var layer: CachedLayer!

    public init(frame: Rect = .zero, fill: Color? = Theme.panel, border: Color? = Theme.panelBorder, cornerRadius: Double = 16,
                material: Bool = false) {
        self.fill = fill; self.border = border; self.cornerRadius = cornerRadius; self.material = material
        super.init(frame: frame)
        isHitTestable = false
        layer = CachedLayer { [unowned self] c, size in self.renderBackground(c, size) }
    }

    private func renderBackground(_ c: Canvas, _ size: Size) {
        let r = Rect(0, 0, size.width, size.height)
        if hardware {
            let g = Gradient([(0, Color(hex: 0x1C1F24)), (0.5, Color(hex: 0x15171B)), (1, Color(hex: 0x111216))])
            c.fillRoundedRect(r, radius: cornerRadius, .linear(g, from: Point(0, 0), to: Point(0, size.height)))
            let rim = Gradient([(0, Color(1, 1, 1, 0.12)), (0.5, Color(1, 1, 1, 0.03)), (1, Color(0, 0, 0, 0.55))])
            c.strokeRoundedRect(r.inset(0.5), radius: cornerRadius - 0.5, .linear(rim, from: Point(0, 0), to: Point(0, size.height)), width: 1)
            return
        }
        if let fill {
            if material {
                let g = Gradient([(0, fill.lighter(0.035)), (1, fill.darker(0.12))])
                c.fillRoundedRect(r, radius: cornerRadius, .linear(g, from: Point(0, 0), to: Point(size.width, size.height)))
            } else {
                c.fillRoundedRect(r, radius: cornerRadius, fill)
            }
        }
        if let border { c.strokeRoundedRect(r.inset(0.5), radius: cornerRadius - 0.5, border, width: 1) }
        if material {
            // Rim light on the upper-left edges only.
            c.withClip(Rect(0, 0, size.width, size.height)) {
                let rim = Gradient([(0, Color(1, 1, 1, 0.07)), (0.5, Color(1, 1, 1, 0.0)), (1, Color(1, 1, 1, 0))])
                c.strokeRoundedRect(r.inset(1.5), radius: max(0, cornerRadius - 1.5),
                                    .linear(rim, from: Point(0, 0), to: Point(size.width * 0.6, size.height * 0.6)), width: 1)
            }
        }
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        layer.size = bounds.size
        layer.prepare(graphics: graphics, scale: scale)
    }
    public override func draw(_ canvas: Canvas) { layer.draw(in: canvas) }
}
