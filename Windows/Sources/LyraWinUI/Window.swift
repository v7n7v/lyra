import CLyraWinUI
import Foundation

/// What was dropped on a window.
public enum DropPayload: Equatable, Sendable {
    case files([String])
    case text(String)
}

/// Timing collected over the frames a window has drawn.
public struct FrameStats {
    public var frames = 0
    /// Total CPU-side time spent preparing, drawing and presenting.
    public var drawSeconds = 0.0
    public var maxDrawSeconds = 0.0
    public var firstFrameTime = 0.0
    public var lastFrameTime = 0.0
    public var averageDrawMilliseconds: Double { frames > 0 ? drawSeconds / Double(frames) * 1000 : 0 }
    public var averageIntervalMilliseconds: Double {
        frames > 1 ? (lastFrameTime - firstFrameTime) / Double(frames - 1) * 1000 : 0
    }
    public var framesPerSecond: Double {
        frames > 1 && lastFrameTime > firstFrameTime ? Double(frames - 1) / (lastFrameTime - firstFrameTime) : 0
    }
}

/// A top-level window: owns the view tree, routes input, and runs the frame loop. A "headless" window has
/// no HWND (tests, offscreen rendering) but routes input and renders identically.
@MainActor
public final class Window {
    public let graphics: Graphics
    public let rootView: View
    public private(set) var scale: Double
    public private(set) var size: Size
    public var backgroundColor = Theme.background

    /// Called at the start of every frame with the time since the previous frame, before layout and drawing.
    public var onFrame: ((Double) -> Void)?
    /// Return true to veto closing.
    public var onClose: (() -> Bool)?
    public var onDeviceReset: (() -> Void)?
    /// Windows is ending the session (logoff, shutdown, restart). Finish saving and shutting down synchronously: the
    /// process is terminated right after this returns.
    public var onEndSession: (() -> Void)?
    /// Files or text dropped on the window (after `enableDrop()`), at a window point.
    public var onDrop: ((Point, DropPayload) -> Void)?
    /// A drag is over the window at a point, or nil when it left (for drop-target highlights).
    public var onDragOver: ((Point?) -> Void)?
    /// Keep drawing every display refresh (animations). When false, frames are drawn only when something is invalidated.
    public var continuousFrames = false { didSet { if continuousFrames { setNeedsDisplay() } } }

    public private(set) var firstResponder: View?
    public private(set) var stats = FrameStats()
    public private(set) var needsDisplay = true

    nonisolated(unsafe) var handle: OpaquePointer?
    private var mouseTarget: View?
    private var hoverView: View?
    private var lastFrameTime = 0.0
    private var inFrame = false
    private struct Animation { let start: Double; let duration: Double; let update: (Double) -> Void }
    private var animations: [Animation] = []
    private(set) var edits: [OpaquePointer: TextField] = [:]

    // MARK: Creation

    /// A native window.
    public init?(graphics: Graphics, title: String, size: Size) {
        self.graphics = graphics
        self.size = size
        self.scale = 1
        rootView = View(frame: Rect(0, 0, size.width, size.height))
        guard let h = title.withCString({ lw_window_create(graphics.handle, $0, Float(size.width), Float(size.height), windowEventCallback,
                                                           Unmanaged.passUnretained(self).toOpaque()) }) else { return nil }
        handle = h
        scale = Double(lw_window_scale(h))
        var w: Float = 0, hh: Float = 0
        lw_window_size(h, &w, &hh)
        self.size = Size(Double(w), Double(hh))
        rootView.frame = Rect(0, 0, self.size.width, self.size.height)
        rootView.window = self
    }

    /// A window with no HWND.
    public init(headlessGraphics graphics: Graphics, size: Size, scale: Double = 1) {
        self.graphics = graphics
        self.size = size
        self.scale = scale
        rootView = View(frame: Rect(0, 0, size.width, size.height))
        rootView.window = self
    }

    deinit {
        if let h = handle { lw_window_destroy(h) }
    }

    public var isHeadless: Bool { handle == nil }

    public func show() {
        if let h = handle { lw_window_show(h) }
        setNeedsDisplay()
    }

    /// Posts a left click through the native message queue (for automated checks of the real input path).
    public func postClick(at p: Point) { if let h = handle { lw_window_post_click(h, Float(p.x), Float(p.y)) } }

    public func close() { if let h = handle { lw_window_close(h) } }

    /// Smallest client size the user can resize to, in DIPs.
    public func setMinimumSize(_ s: Size) { if let h = handle { lw_window_set_min_size(h, Float(s.width), Float(s.height)) } }

    /// Accepts dropped files and text; they arrive through `onDrop` (and `onDragOver` while hovering).
    public func enableDrop() { if let h = handle { lw_window_enable_drop(h) } }

    public var isDropEnabled: Bool { handle.map { lw_window_drop_enabled($0) != 0 } ?? false }

    /// Drives the registered OLE drop target with a synthetic drop, as the shell would (tests). Returns false when the
    /// window cannot take drops.
    @discardableResult
    public func simulateDrop(_ payload: DropPayload, at p: Point) -> Bool {
        guard let h = handle else { return false }
        switch payload {
        case .files(let paths): return paths.joined(separator: "\n").withCString { lw_window_debug_drop(h, 1, $0, Float(p.x), Float(p.y)) } != 0
        case .text(let text): return text.withCString { lw_window_debug_drop(h, 0, $0, Float(p.x), Float(p.y)) } != 0
        }
    }

    public func dispatchDragOver(at p: Point?) { onDragOver?(p) }
    public func dispatchDrop(at p: Point, _ payload: DropPayload) {
        onDragOver?(nil)
        onDrop?(p, payload)
    }

    public var title: String = "" {
        didSet { if let h = handle { title.withCString { lw_window_set_title(h, $0) } } }
    }

    public var nativeHandle: UnsafeMutableRawPointer? { handle.map { lw_window_hwnd($0) } }
    /// The owner for modal system dialogs (nil for a headless window).
    var dialogHandle: UnsafeMutableRawPointer? { nativeHandle }

    /// Resizes a headless window (native windows resize through the OS).
    public func setHeadlessSize(_ s: Size) {
        size = s
        rootView.frame = Rect(0, 0, s.width, s.height)
    }

    public func setNeedsDisplay() {
        staticDirty = true
        needsDisplay = true
        if let h = handle { lw_window_request_frame(h) }
    }

    /// A view changed. Static views dirty the snapshot; dynamic ones only ask for a frame. A view that is hidden, or sits under a hidden one, draws nothing, so changes to it cost nothing now: showing it
    /// again (`force`) re-renders. Without this a model sync that touches every control (Lite, overlays) re-rasterised the
    /// whole static layer every couple of seconds while a deck played.
    func invalidate(_ v: View, force: Bool = false) {
        var cur: View? = v
        var dynamic = false
        var retained: View?
        if !force { while let c = cur { if c.isHidden { return }; cur = c.superview }; cur = v }
        while let c = cur {
            if c.isDynamic {
                if c.isRetained { if retained == nil { retained = c } } else { dynamic = true; break }
            }
            cur = c.superview
        }
        if dynamic {
            // Drawn every frame on top of the snapshot: nothing to dirty.
        } else if let r = retained {
            // Lives in the snapshot but changes alone: repaint just its region (found when the next frame prepares the tree).
            r.rasterStale = true
            if force, let old = r.rasterRegion { markRegionDirty(old); r.rasterRegion = nil }
        } else {
            staticDirty = true
            if Window.traceStaticInvalidation { let what = Mirror(reflecting: v).children.first { $0.label == "legend" || $0.label == "text" }.map { "\($0.value)" } ?? ""
                print("static dirtied by \(type(of: v)) '\(what)' \(Int(v.frame.x)),\(Int(v.frame.y)) \(Int(v.frame.width))x\(Int(v.frame.height)) @\(Int(monotonicSeconds()))") }
        }
        needsDisplay = true
        if let h = handle { lw_window_request_frame(h) }
    }

    /// Called while the frame prepares the tree, for every visible retained view: queues a repaint of its region of the snapshot
    /// when its content key, stale mark or place in the window changed since it was last rasterized.
    func refreshRetained(_ v: View) {
        var a = v.superview
        while let c = a { if c.isDynamic && !c.isRetained { return }; a = c.superview }
        guard v.frame.width > 0, v.frame.height > 0 else { return }
        let o = v.convertToWindow(.zero)
        let region = Rect(o.x, o.y, v.frame.width, v.frame.height).inset(-v.dynamicContentBleed)
        let key = v.dynamicContentKey
        let changed: Bool
        if v.rasterRegion != region { changed = true }
        else if let key { changed = v.rasterKey != key }
        else { changed = v.rasterStale }
        guard changed else { return }
        if let old = v.rasterRegion, old != region { markRegionDirty(old) }
        markRegionDirty(region)
    }

    /// Queues a window-space rectangle for repaint in the snapshot. Overlapping rectangles merge; past a handful (or a large
    /// share of the window) the whole snapshot is simply re-rendered.
    func markRegionDirty(_ r: Rect) {
        if staticDirty { return }
        var rect = r
        var i = 0
        while i < dirtyRegions.count {
            if dirtyRegions[i].inset(-1).intersects(rect) { rect = rect.union(dirtyRegions[i]); dirtyRegions.remove(at: i); i = 0 } else { i += 1 }
        }
        dirtyRegions.append(rect)
        let area = dirtyRegions.reduce(0) { $0 + $1.width * $1.height }
        if dirtyRegions.count > 8 || area > size.width * size.height * 0.35 { staticDirty = true; dirtyRegions.removeAll() }
    }

    nonisolated(unsafe) static var traceStaticInvalidation = ProcessInfo.processInfo.environment["LYRA_TRACE_STATIC"] != nil
    nonisolated(unsafe) static var verifyRegions = ProcessInfo.processInfo.environment["LYRA_VERIFY_REGIONS"] != nil

    /// Number of times the static snapshot has been re-rendered (tests, diagnostics).
    public private(set) var staticRenderCount = 0
    /// Number of times only regions of the snapshot were repainted.
    public private(set) var staticRegionRenderCount = 0
    private var staticDirty = true
    private var dirtyRegions: [Rect] = []
    private var staticBitmap: GPUBitmap?
    var snapshotForTesting: GPUBitmap? { staticBitmap }
    /// The window snapshot under the live frame (nil until the first render or while invalid), and a counter bumped whenever any
    /// part of it was re-rendered.
    public var backdrop: GPUBitmap? { staticBitmap.flatMap { $0.isValid ? $0 : nil } }
    public private(set) var backdropGeneration: UInt64 = 0

    /// Brings the static snapshot up to date. Runs outside the frame's draw session.
    private func prepareStatic() {
        let valid = staticBitmap?.isValid ?? false
        let fits = staticBitmap.map { $0.size == size && $0.scale == scale } ?? false
        if !staticDirty && valid && fits {
            if !dirtyRegions.isEmpty, let bmp = staticBitmap { repaintRegions(in: bmp) }
            return
        }
        dirtyRegions.removeAll()
        if !valid || !fits { staticBitmap = GPUBitmap(graphics: graphics, size: size, scale: scale) }
        guard let bmp = staticBitmap else { return }
        let root = rootView, bg = backgroundColor, sc = scale
        if bmp.render(clear: bg, { c in root.drawTree(Canvas(graphics: c.graphics, scale: sc), pass: .staticOnly) }) {
            staticDirty = false
            staticRenderCount += 1
            backdropGeneration += 1
        }
    }

    /// Repaints the queued regions of the snapshot: per region, clear to the background inside a hard clip on whole device
    /// pixels and redraw the static tree there (only the views that reach it draw).
    private func repaintRegions(in bmp: GPUBitmap) {
        let s = scale
        let limit = Rect(0, 0, size.width, size.height)
        let regions: [Rect] = dirtyRegions.compactMap { r in
            let x0 = (r.minX * s).rounded(.down) / s, y0 = (r.minY * s).rounded(.down) / s
            let x1 = (r.maxX * s).rounded(.up) / s, y1 = (r.maxY * s).rounded(.up) / s
            let out = Rect(x0, y0, x1 - x0, y1 - y0).intersection(limit)
            return out.isEmpty ? nil : out
        }
        dirtyRegions.removeAll()
        if regions.isEmpty { return }
        let root = rootView, bg = backgroundColor
        let ok = bmp.render(clear: nil) { c in
            let canvas = Canvas(graphics: c.graphics, scale: s)
            for r in regions {
                canvas.pushHardClip(r)
                canvas.clear(bg)
                root.drawTree(canvas, pass: .staticOnly, cull: r)
                canvas.popClip()
            }
        }
        if ok { staticRegionRenderCount += 1; backdropGeneration += 1 } else { staticDirty = true }
        if ok && Window.verifyRegions { verifySnapshot(bmp, regions: regions) }
    }

    /// Diagnostics (LYRA_VERIFY_REGIONS): a retained view is drawn in the snapshot, under every per-frame dynamic view. Reports
    /// retained views that used to draw above a dynamic view they overlap.
    private func verifyRetainedOrdering() {
        var earlier: [(String, Rect)] = []
        func walk(_ v: View, _ origin: Point) {
            if v.isHidden { return }
            let o = Point(origin.x + v.frame.x, origin.y + v.frame.y)
            let r = Rect(o.x, o.y, v.frame.width, v.frame.height)
            if v.isRetained {
                for (name, e) in earlier where e.intersects(r) { print("verify-order: retained \(type(of: v)) \(r) overlaps earlier dynamic \(name) \(e)") }
                return
            }
            if v.isDynamic { earlier.append((String(describing: type(of: v)), r)); return }
            for s in v.subviews { walk(s, o) }
        }
        walk(rootView, Point(-rootView.frame.x, -rootView.frame.y))
    }

    /// Diagnostics (LYRA_VERIFY_REGIONS): a region repaint must give exactly what a full render gives.
    private func verifySnapshot(_ bmp: GPUBitmap, regions: [Rect]) {
        guard let ref = GPUBitmap(graphics: graphics, size: size, scale: scale) else { return }
        let root = rootView, bg = backgroundColor, sc = scale
        guard ref.render(clear: bg, { c in root.drawTree(Canvas(graphics: c.graphics, scale: sc), pass: .staticOnly) }),
              let a = bmp.readPixels(), let b = ref.readPixels() else { return }
        let w = bmp.pixelSize.width
        var bad = 0, minX = Int.max, minY = Int.max, maxX = 0, maxY = 0
        for i in stride(from: 0, to: min(a.count, b.count), by: 4) where a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] || a[i + 3] != b[i + 3] {
            bad += 1
            let px = (i / 4) % w, py = (i / 4) / w
            minX = min(minX, px); minY = min(minY, py); maxX = max(maxX, px); maxY = max(maxY, py)
        }
        print("verify-regions: \(regions.count) region(s), mismatching pixels \(bad)" + (bad > 0 ? " in px (\(minX),\(minY))-(\(maxX),\(maxY))" : ""))
    }

    public func setCursor(_ c: Cursor) { if let h = handle { lw_window_set_cursor(h, c.rawValue) } }

    /// Screen capture of the window region as the desktop compositor shows it (includes native EDIT controls).
    @discardableResult public func captureScreenPNG(_ path: String) -> Bool {
        guard let h = handle else { return false }
        return path.withCString { lw_window_capture_screen_png(h, $0) } != 0
    }

    // MARK: Frames

    /// Runs one frame: onFrame, layout, prepare layers, draw, present. Safe to call directly.
    public func renderFrame() {
        guard !inFrame else { return }
        inFrame = true
        defer { inFrame = false }
        let t0 = lw_time_seconds()
        let dt = lastFrameTime == 0 ? 1.0 / 60 : t0 - lastFrameTime
        lastFrameTime = t0
        needsDisplay = false
        profiled("ui.trimCaches+anim") { graphics.trimCaches(); advanceAnimations(now: t0) }
        profiled("ui.onFrame") { onFrame?(dt) }
        profiled("ui.layout") { rootView.layoutIfNeeded(); for field in edits.values { field.syncNativeFrame() } }
        profiled("ui.prepareTree") { rootView.prepareTree(graphics: graphics, scale: scale) }
        profiled("ui.prepareStatic") { prepareStatic() }
        if Window.verifyRegions, stats.frames % 120 == 0 { verifyRetainedOrdering() }
        if let h = handle {
            if profiled("ui.beginFrame", { lw_window_begin_frame(h) }) != 0 {
                let canvas = Canvas(graphics: graphics, scale: scale, backdrop: backdrop, backdropGeneration: backdropGeneration)
                profiled("ui.staticBlit") { if let s = staticBitmap, s.isValid { canvas.draw(s, at: .zero) } else { canvas.clear(backgroundColor); rootView.drawTree(canvas, pass: .staticOnly) } }
                profiled("ui.dynamicDraw") { rootView.drawTree(canvas, pass: .dynamicOnly) }
                _ = profiled("ui.endFrame (EndDraw+Present)") { lw_window_end_frame(h) }
            }
        }
        let t1 = lw_time_seconds()
        if stats.frames == 0 { stats.firstFrameTime = t1 }
        stats.lastFrameTime = t1
        stats.frames += 1
        stats.drawSeconds += t1 - t0
        stats.maxDrawSeconds = max(stats.maxDrawSeconds, t1 - t0)
        if continuousFrames || needsDisplay, let h = handle { lw_window_request_frame(h) }
    }

    public func resetStats() { stats = FrameStats(); if lw_prof_enabled() != 0 { lw_prof_reset() } }

    /// Runs `update` with eased progress 0...1 over `duration` seconds on the frame loop (headless windows jump to the end).
    public func animate(duration: Double, update: @escaping (Double) -> Void) {
        if (isHeadless && animationClock == nil) || duration <= 0 { update(1); return }
        animations.append(Animation(start: animationClock?() ?? lw_time_seconds(), duration: duration, update: update))
        setNeedsDisplay()
    }

    /// Tests: a clock (seconds) that lets a headless window run animations over time instead of jumping to their end;
    /// `stepAnimations()` advances them to the clock's current time.
    public var animationClock: (() -> Double)?
    public func stepAnimations() { advanceAnimations(now: animationClock?() ?? lw_time_seconds()) }

    private func advanceAnimations(now: Double) {
        guard !animations.isEmpty else { return }
        let running = animations
        animations = []
        for a in running {
            let t = min(1, max(0, (now - a.start) / a.duration))
            a.update(t * t * (3 - 2 * t))
            if t < 1 { animations.append(a) }
        }
        if !animations.isEmpty { needsDisplay = true }
    }

    /// Renders the whole tree into an offscreen bitmap (screenshots, tests). Works for headless windows.
    public func renderToBitmap() -> GPUBitmap? {
        rootView.frame = Rect(0, 0, size.width, size.height)
        rootView.layoutIfNeeded()
        rootView.prepareTree(graphics: graphics, scale: scale)
        guard let bmp = GPUBitmap(graphics: graphics, size: size, scale: scale) else { return nil }
        let bg = backgroundColor
        let root = rootView
        let sc = scale
        bmp.render(clear: bg) { c in
            root.drawTree(Canvas(graphics: c.graphics, scale: sc), pass: .all)
        }
        return bmp
    }

    // MARK: Focus

    public func makeFirstResponder(_ v: View?) {
        if firstResponder === v { return }
        let old = firstResponder
        firstResponder = nil
        old?.resignFirstResponder()
        old?.setNeedsDisplay()
        if old is TextField, !(v is TextField), let h = handle { lw_window_focus(h) }
        if let v, v.acceptsFirstResponder, v.window === self {
            firstResponder = v
            v.becomeFirstResponder()
            v.setNeedsDisplay()
        }
    }

    func viewWillLeave(_ v: View) {
        if let f = firstResponder, f.isDescendant(of: v) || f === v { makeFirstResponder(nil) }
        if let m = mouseTarget, m === v || m.isDescendant(of: v) { mouseTarget = nil }
        if let hv = hoverView, hv === v || hv.isDescendant(of: v) { hoverView = nil }
    }

    func focusNext(reverse: Bool) {
        var list: [View] = []
        rootView.collectFocusable(into: &list)
        guard !list.isEmpty else { return }
        let idx = firstResponder.flatMap { f in list.firstIndex { $0 === f } }
        let next: Int
        if let idx { next = (idx + (reverse ? list.count - 1 : 1)) % list.count } else { next = reverse ? list.count - 1 : 0 }
        makeFirstResponder(list[next])
    }

    // MARK: Input routing (window coordinates)

    public func dispatchMouseDown(at p: Point, button: MouseButton = .left, clicks: Int = 1, modifiers: Modifiers = []) {
        guard let target = rootView.hitTest(p) else { return }
        if target.acceptsFirstResponder && target.isEnabled { makeFirstResponder(target) } else if !(firstResponder?.isDescendant(of: target) ?? false) {
            // clicking elsewhere drops text focus
            if firstResponder is TextField { makeFirstResponder(nil) }
        }
        mouseTarget = target
        if target.isEnabled { target.mouseDown(MouseEvent(location: target.convertFromWindow(p), button: button, clickCount: clicks, modifiers: modifiers)) }
    }

    public func dispatchMouseUp(at p: Point, button: MouseButton = .left, modifiers: Modifiers = []) {
        let target = mouseTarget ?? rootView.hitTest(p)
        mouseTarget = nil
        if let t = target, t.isEnabled { t.mouseUp(MouseEvent(location: t.convertFromWindow(p), button: button, modifiers: modifiers)) }
        updateHover(at: p, modifiers: modifiers)
    }

    public func dispatchMouseMove(at p: Point, modifiers: Modifiers = []) {
        if let t = mouseTarget {
            if t.isEnabled { t.mouseDragged(MouseEvent(location: t.convertFromWindow(p), modifiers: modifiers)) }
            return
        }
        updateHover(at: p, modifiers: modifiers)
    }

    private func updateHover(at p: Point, modifiers: Modifiers) {
        let hit = rootView.hitTest(p)
        if hit !== hoverView {
            hoverView?.mouseExited()
            hoverView = hit
            if hit?.isEnabled ?? false { hit?.mouseEntered() }
        }
        if let hit, hit.isEnabled {
            hit.mouseMoved(MouseEvent(location: hit.convertFromWindow(p), modifiers: modifiers))
            setCursor(hit.cursor)
        } else {
            setCursor(.arrow)
        }
    }

    public func dispatchMouseLeave() {
        if mouseTarget == nil { hoverView?.mouseExited(); hoverView = nil }
    }

    public func dispatchMouseCancel() {
        mouseTarget?.mouseCancelled()
        mouseTarget = nil
        // A cancel means pointer ownership changed hands (capture lost, focus moved into a native EDIT): hover is
        // re-derived from the next move instead of trusting what was recorded before.
        hoverView?.mouseExited()
        hoverView = nil
    }

    /// Whether a press is currently routed to a view (tests, diagnostics).
    var hasMouseTarget: Bool { mouseTarget != nil }

    public func dispatchScroll(at p: Point, dx: Double, dy: Double, modifiers: Modifiers = []) {
        var v = rootView.hitTest(p)
        while let cur = v {
            if cur.isEnabled, cur.scrollWheel(ScrollEvent(location: cur.convertFromWindow(p), dx: dx, dy: dy, modifiers: modifiers)) { return }
            v = cur.superview
        }
    }

    /// Sees every key press before the focused control (the console's global shortcuts). Return true to consume it.
    public var keyInterceptor: ((KeyEvent) -> Bool)?

    /// Borderless fullscreen on the current monitor, and back (F11).
    public func toggleFullscreen() { if let h = handle { lw_window_toggle_fullscreen(h) } }

    public func dispatchKeyDown(_ e: KeyEvent) {
        if let keyInterceptor, keyInterceptor(e) { return }
        var v = firstResponder
        while let cur = v {
            if cur.keyDown(e) { return }
            v = cur.superview
        }
        if e.keyCode == Key.tab { focusNext(reverse: e.modifiers.contains(.shift)) }
    }

    /// Sees every key release before the focused control (the console's held sound-pad keys). Return true to consume it.
    public var keyUpInterceptor: ((KeyEvent) -> Bool)?

    public func dispatchKeyUp(_ e: KeyEvent) {
        if let keyUpInterceptor, keyUpInterceptor(e) { return }
        var v = firstResponder
        while let cur = v {
            if cur.keyUp(e) { return }
            v = cur.superview
        }
    }

    // MARK: Native event entry point

    func handle(event ev: LWEvent) -> Int32 {
        let mods = Modifiers(rawValue: ev.modifiers)
        let p = Point(Double(ev.x), Double(ev.y))
        switch Int(ev.type) {
        case Int(LW_EV_MOUSE_DOWN): dispatchMouseDown(at: p, button: MouseButton(rawValue: ev.button) ?? .left, clicks: Int(ev.clicks), modifiers: mods)
        case Int(LW_EV_MOUSE_UP): dispatchMouseUp(at: p, button: MouseButton(rawValue: ev.button) ?? .left, modifiers: mods)
        case Int(LW_EV_MOUSE_MOVE): dispatchMouseMove(at: p, modifiers: mods)
        case Int(LW_EV_MOUSE_LEAVE): dispatchMouseLeave()
        case Int(LW_EV_MOUSE_CANCEL): dispatchMouseCancel()
        case Int(LW_EV_MOUSE_WHEEL): dispatchScroll(at: p, dx: Double(ev.dx), dy: Double(ev.dy), modifiers: mods)
        case Int(LW_EV_KEY_DOWN): dispatchKeyDown(KeyEvent(keyCode: ev.keycode, modifiers: mods, isRepeat: ev.is_repeat != 0))
        case Int(LW_EV_KEY_UP): dispatchKeyUp(KeyEvent(keyCode: ev.keycode, modifiers: mods))
        case Int(LW_EV_RESIZE):
            size = Size(Double(ev.x), Double(ev.y))
            scale = Double(ev.scale)
            rootView.frame = Rect(0, 0, size.width, size.height)
            setNeedsDisplay()
        case Int(LW_EV_DPI):
            scale = Double(ev.scale)
            if let h = handle {
                var w: Float = 0, hh: Float = 0
                lw_window_size(h, &w, &hh)
                size = Size(Double(w), Double(hh))
                rootView.frame = Rect(0, 0, size.width, size.height)
            }
            setNeedsDisplay()
        case Int(LW_EV_DROP_OVER): dispatchDragOver(at: p)
        case Int(LW_EV_DROP_LEAVE): dispatchDragOver(at: nil)
        case Int(LW_EV_DROP):
            let text = ev.text.map { String(cString: $0) } ?? ""
            if ev.button == 1 {
                dispatchDrop(at: p, .files(text.split(separator: "\n").map(String.init)))
            } else {
                dispatchDrop(at: p, .text(text))
            }
        case Int(LW_EV_FRAME): renderFrame()
        case Int(LW_EV_DEVICE_RESET):
            onDeviceReset?()
            setNeedsDisplay()
        case Int(LW_EV_END_SESSION): onEndSession?()
        case Int(LW_EV_CLOSE): return (onClose?() ?? false) ? 1 : 0
        case Int(LW_EV_EDIT_CHANGED), Int(LW_EV_EDIT_COMMIT), Int(LW_EV_EDIT_CANCEL), Int(LW_EV_EDIT_TAB),
             Int(LW_EV_EDIT_FOCUS), Int(LW_EV_EDIT_BLUR):
            if getenvFlag("LYRA_UI_TRACE") { print("edit event", ev.type, firstResponder.map { String(describing: type(of: $0)) } ?? "nil") }
            if let e = ev.edit, let field = edits[e] { field.handleEdit(type: Int(ev.type), modifiers: mods) }
        default: break
        }
        return 0
    }

    // MARK: Native edit registry (used by TextField)

    func registerEdit(_ field: TextField) -> OpaquePointer? {
        guard let h = handle, let e = lw_edit_create(h) else { return nil }
        edits[e] = field
        return e
    }

    func unregisterEdit(_ e: OpaquePointer) {
        edits[e] = nil
        lw_edit_destroy(e)
    }
}

private let windowEventCallback: LWEventCallback = { user, _, event in
    guard let user, let event else { return 0 }
    // The Win32 loop runs on the main thread (inside `MainActor.assumeIsolated` in the app entry point).
    nonisolated(unsafe) let userPtr = user
    nonisolated(unsafe) let eventPtr = event
    return MainActor.assumeIsolated {
        let window = Unmanaged<Window>.fromOpaque(userPtr).takeUnretainedValue()
        return window.handle(event: eventPtr.pointee)
    }
}

/// Times `body` into the LYRA_FRAME_PROFILE report (a no-op unless the variable is set).
@inline(__always)
func profiled<T>(_ name: StaticString, _ body: () -> T) -> T {
    guard lw_prof_enabled() != 0 else { return body() }
    let w0 = lw_time_seconds(), c0 = lw_thread_cpu_seconds()
    let r = body()
    name.withUTF8Buffer { buf in
        buf.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buf.count) { lw_prof_add($0, lw_time_seconds() - w0, lw_thread_cpu_seconds() - c0) }
    }
    return r
}
