import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// Building blocks of the Settings tabs: cards, a title with its explanation, a title with a control at the right.

/// One tab of Settings: a column that can re-read the model.
protocol SettingsTab: View, OvSizable, Sendable {
    func refresh()
    /// Stores what is still being edited (called when the tab or the window closes).
    func commitPending()
}

extension SettingsTab {
    func commitPending() {}
}

/// A settings card: `flat.track` fill, radius 10, padding 14.
func ovCard(_ spacing: Double = 10, _ children: [View] = []) -> OvColumn {
    let c = OvColumn(spacing: spacing, insets: Insets(14), fill: OvStyle.trackFill, cornerRadius: 10)
    for v in children { c.add(v) }
    return c
}

/// A title (13 / 600) with an optional explanation (11) under it.
final class OvTitleBlock: View, OvSizable, @unchecked Sendable {
    let title: OvParagraph
    let detail: OvParagraph?

    init(_ title: String, _ detail: String? = nil, titleSize: Double = 13) {
        self.title = OvParagraph(title, style: OvStyle.ui(titleSize, weight: 600), color: OvStyle.primary)
        self.detail = detail.map { OvParagraph($0, style: OvStyle.ui(11), color: OvStyle.tertiary) }
        super.init(frame: .zero)
        isHitTestable = false
        addSubview(self.title)
        if let d = self.detail { addSubview(d) }
    }

    func fittingHeight(width: Double) -> Double {
        title.fittingHeight(width: width) + (detail.map { 2 + $0.fittingHeight(width: width) } ?? 0)
    }

    override func layoutSubviews() {
        let th = title.fittingHeight(width: bounds.width)
        title.frame = Rect(0, 0, bounds.width, th)
        if let d = detail { d.frame = Rect(0, th + 2, bounds.width, d.fittingHeight(width: bounds.width)) }
    }
}

/// A title block at the left and a fixed-size control at the right.
final class OvTitledControl: View, OvSizable, @unchecked Sendable {
    let block: OvTitleBlock
    let control: View
    let controlWidth: Double

    init(_ title: String, _ detail: String?, control: View, width: Double) {
        block = OvTitleBlock(title, detail)
        self.control = control
        controlWidth = width
        super.init(frame: .zero)
        addSubview(block); addSubview(control)
    }

    func fittingHeight(width: Double) -> Double {
        max(block.fittingHeight(width: max(0, width - controlWidth - 16)), control.frame.height)
    }

    override func layoutSubviews() {
        let tw = max(0, bounds.width - controlWidth - 16)
        block.frame = Rect(0, 0, tw, block.fittingHeight(width: tw))
        control.frame = Rect(bounds.width - controlWidth, 0, controlWidth, control.frame.height)
    }
}

/// A labelled row: a short label (68 dp) and a control filling the rest.
final class OvLabeledRow: View, OvSizable, @unchecked Sendable {
    let label: Label
    let control: View
    var labelWidth: Double
    var trailing: View? { didSet { if let t = trailing { addSubview(t) } } }
    var controlMaxWidth: Double?

    init(_ title: String, control: View, labelWidth: Double = 68) {
        label = Label(title, style: OvStyle.ui(12, weight: 500), color: OvStyle.secondary)
        self.control = control
        self.labelWidth = labelWidth
        super.init(frame: Rect(0, 0, 0, max(26, control.frame.height)))
        addSubview(label); addSubview(control)
    }

    func fittingHeight(width: Double) -> Double { max(26, control.frame.height) }

    override func layoutSubviews() {
        label.frame = Rect(0, (bounds.height - 16) / 2, labelWidth, 16)
        var right = bounds.width
        if let t = trailing {
            right -= t.frame.width
            t.frame = Rect(right, (bounds.height - t.frame.height) / 2, t.frame.width, t.frame.height)
            right -= 8
        }
        let w = min(controlMaxWidth ?? .infinity, max(0, right - labelWidth - 8))
        control.frame = Rect(labelWidth + 8, (bounds.height - control.frame.height) / 2, w, control.frame.height)
    }
}

/// A row of buttons that wraps never: left to right.
final class OvButtonStrip: View, OvSizable, @unchecked Sendable {
    var buttons: [OvButton] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; buttons.forEach { addSubview($0) }; setNeedsLayout() } }
    var spacing = 4.0
    init() { super.init(frame: Rect(0, 0, 0, 24)) }
    func fittingHeight(width: Double) -> Double { 24 }
    override func layoutSubviews() {
        var x = 0.0
        for b in buttons { b.frame = Rect(x, 0, b.fittingWidth, 24); x += b.fittingWidth + spacing }
    }
}

/// A one-line message with a status dot (6 dp, in the status colour): test results and problems. Plain text, no light.
final class OvNote: View, OvSizable, @unchecked Sendable {
    private let text: OvParagraph
    var dot: Color? { didSet { setNeedsDisplay() } }

    init(_ text: String = "", dot: Color? = nil) {
        self.text = OvParagraph(text, style: OvStyle.ui(11), color: OvStyle.secondary)
        self.dot = dot
        super.init(frame: .zero)
        isHitTestable = false
        isHidden = text.isEmpty
        addSubview(self.text)
    }

    var message: String { get { text.text } set { text.text = newValue; isHidden = newValue.isEmpty } }

    func fittingHeight(width: Double) -> Double { text.fittingHeight(width: max(0, width - (dot == nil ? 0 : 11))) }

    override func layoutSubviews() {
        let x = dot == nil ? 0.0 : 11.0
        text.frame = Rect(x, 0, max(0, bounds.width - x), text.fittingHeight(width: max(0, bounds.width - x)))
    }

    override func draw(_ canvas: Canvas) {
        if let dot { LEDPainter.draw(canvas, rect: Rect(0, 4, 7, 7), color: dot, on: true, shape: .dot) }
    }
}
