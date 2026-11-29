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
        if !force { while let c = cur { if c.isHidden { return }; cur = c.superview }; cur = v }
        while let c = cur { if c.isDynamic { dynamic = true; break }; cur = c.superview }
        if !dynamic {
            staticDirty = true
            if Window.traceStaticInvalidation { let what = Mirror(reflecting: v).children.first { $0.label == "legend" || $0.label == "text" }.map { "\($0.value)" } ?? ""
                print("static dirtied by \(type(of: v)) '\(what)' \(Int(v.frame.x)),\(Int(v.frame.y)) \(Int(v.frame.width))x\(Int(v.frame.height)) @\(Int(monotonicSeconds()))") }
        }
        needsDisplay = true
        if let h = handle { lw_window_request_frame(h) }
    }

    nonisolated(unsafe) static var traceStaticInvalidation = ProcessInfo.processInfo.environment["LYRA_TRACE_STATIC"] != nil

    /// Number of times the static snapshot has been re-rendered (tests, diagnostics).
    public private(set) var staticRenderCount = 0
    private var staticDirty = true
    private var staticBitmap: GPUBitmap?

    /// Brings the static snapshot up to date. Runs outside the frame's draw session.
    private func prepareStatic() {
        let valid = staticBitmap?.isValid ?? false
        let fits = staticBitmap.map { $0.size == size && $0.scale == scale } ?? false
        if !staticDirty && valid && fits { return }
        if !valid || !fits { staticBitmap = GPUBitmap(graphics: graphics, size: size, scale: scale) }
        guard let bmp = staticBitmap else { return }
        let root = rootView, bg = backgroundColor, sc = scale
        if bmp.render(clear: bg, { c in root.drawTree(Canvas(graphics: c.graphics, scale: sc), pass: .staticOnly) }) {
            staticDirty = false
            staticRenderCount += 1
        }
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
        if let h = handle {
            if profiled("ui.beginFrame", { lw_window_begin_frame(h) }) != 0 {
                let canvas = Canvas(graphics: graphics, scale: scale)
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
        if isHeadless || duration <= 0 { update(1); return }
        animations.append(Animation(start: lw_time_seconds(), duration: duration, update: update))
        setNeedsDisplay()
    }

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

    public func dispatchKeyUp(_ e: KeyEvent) {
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
