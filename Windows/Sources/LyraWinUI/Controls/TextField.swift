import CLyraWinUI

/// Single-line text entry. The toolkit draws the chrome and placeholder; the text itself is a native Win32
/// EDIT control (IME, selection, clipboard, accessibility all come from the OS) positioned over the field.
/// The EDIT exists only while the field has focus; otherwise the field draws its text (or placeholder) itself.
public final class TextField: View {
    public var placeholder: String { didSet { setNeedsDisplay() } }
    public var onChange: ((String) -> Void)?
    public var onCommit: ((String) -> Void)?
    public var onCancel: (() -> Void)?
    /// Called when the field loses keyboard focus (after any commit), so a host can store what was typed.
    public var onBlur: (() -> Void)?
    public var isPassword = false { didSet { if let e = edit { lw_edit_set_password(e, isPassword ? 1 : 0) } } }
    public var textInsets = Insets(horizontal: 10, vertical: 0)

    public var text: String {
        get {
            if let e = edit, let p = lw_edit_get_text(e) {
                defer { lw_free(p) }
                return String(cString: p)
            }
            return cachedText
        }
        set {
            cachedText = newValue
            if let e = edit {
                suppressChange = true
                newValue.withCString { lw_edit_set_text(e, $0) }
                suppressChange = false
            }
            syncNativeFrame()
            setNeedsDisplay()
        }
    }

    private var cachedText = ""
    private var edit: OpaquePointer?
    private var suppressChange = false
    private var lastNativeFrame: Rect?
    private var lastVisible = false
    private var hovering = false

    public init(frame: Rect = Rect(0, 0, 220, 32), placeholder: String = "", text: String = "") {
        self.placeholder = placeholder
        self.cachedText = text
        super.init(frame: frame)
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .ibeam }
    public override func mouseEntered() { hovering = true; setNeedsDisplay() }
    public override func mouseExited() { hovering = false; setNeedsDisplay() }

    public override func windowDidChange(from old: Window?) {
        if let e = edit, let old { old.unregisterEdit(e); edit = nil; lastNativeFrame = nil }
        if let w = window, !w.isHeadless, let e = w.registerEdit(self) {
            edit = e
            lw_edit_set_font(e, Theme.fontFamily, 13)
            lw_edit_set_colors(e, Theme.text.rgbHex, 0x15171C)
            lw_edit_set_password(e, isPassword ? 1 : 0)
            suppressChange = true
            cachedText.withCString { lw_edit_set_text(e, $0) }
            suppressChange = false
            syncNativeFrame()
        }
    }

    private var effectivelyVisible: Bool {
        var v: View? = self
        while let c = v { if c.isHidden { return false }; v = c.superview }
        return window != nil
    }

    /// Positions and shows/hides the native control to match this view. Called by the window every frame.
    func syncNativeFrame() {
        guard let e = edit else { return }
        let origin = convertToWindow(.zero)
        let f = Rect(origin.x + textInsets.left, origin.y + textInsets.top, max(0, bounds.width - textInsets.left - textInsets.right),
                     max(0, bounds.height - textInsets.top - textInsets.bottom))
        let showEdit = effectivelyVisible && isEnabled && isFirstResponder
        if f != lastNativeFrame {
            lw_edit_set_frame(e, Float(f.x), Float(f.y), Float(f.width), Float(f.height))
            lastNativeFrame = f
        }
        if showEdit != lastVisible {
            lw_edit_set_visible(e, showEdit ? 1 : 0)
            lastVisible = showEdit
        }
    }

    public override func becomeFirstResponder() {
        syncNativeFrame()
        if let e = edit { lw_edit_focus(e); lw_edit_select_all(e) }
    }

    public override func resignFirstResponder() { syncNativeFrame(); onBlur?() }

    public override func mouseDown(_ e: MouseEvent) {
        // Reached only while the EDIT is hidden (unfocused); focusing shows it.
        makeFirstResponder()
    }

    func handleEdit(type: Int, modifiers: Modifiers) {
        switch type {
        case Int(LW_EV_EDIT_CHANGED):
            if suppressChange { return }
            setNeedsDisplay()
            onChange?(text)
        case Int(LW_EV_EDIT_COMMIT):
            onCommit?(text)
            window?.makeFirstResponder(nil)
        case Int(LW_EV_EDIT_CANCEL):
            onCancel?()
            window?.makeFirstResponder(nil)
        case Int(LW_EV_EDIT_TAB):
            window?.focusNext(reverse: modifiers.contains(.shift))
        case Int(LW_EV_EDIT_FOCUS):
            if window?.firstResponder !== self { makeFirstResponder() }
        case Int(LW_EV_EDIT_BLUR):
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        default: break
        }
    }

    public override func draw(_ canvas: Canvas) {
        let focused = isFirstResponder
        canvas.fillRoundedRect(bounds, radius: 7, Color(hex: 0x15171C))
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 6.5,
                                 focused ? Theme.accentA : (hovering ? Theme.flatBorder.lighter(0.15) : Theme.flatBorder), width: 1)
        // Inner shadow along the top edge: the field is recessed.
        let g = Gradient([(0, Color(0, 0, 0, 0.45)), (1, Color(0, 0, 0, 0))])
        canvas.withRoundedClip(bounds.inset(1), radius: 6) {
            canvas.fillRect(Rect(1, 1, bounds.width - 2, 5), .linear(g, from: Point(0, 1), to: Point(0, 6)))
        }
        if edit == nil || !focused {
            let shown = edit == nil ? cachedText : text
            let r = bounds.inset(Insets(top: 0, left: textInsets.left, bottom: 0, right: textInsets.right))
            if shown.isEmpty {
                canvas.text(placeholder, in: r, style: Theme.text(13), color: Theme.textDim)
            } else {
                canvas.text(isPassword ? String(repeating: "\u{2022}", count: shown.count) : shown, in: r, style: Theme.text(13), color: Theme.text)
            }
        }
    }
}
