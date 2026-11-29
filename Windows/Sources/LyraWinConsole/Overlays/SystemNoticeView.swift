import Foundation
import LyraWinUI
import LyraWinAppModel

// A first-run problem the user has to act on (no sound output, no WebView2 runtime): a card at the bottom of the
// window with the explanation and the button that fixes it. It stays until the problem is gone or the user dismisses
// it, unlike the header strip's messages. It never blocks the console: only the card itself takes clicks.

final class SystemNoticeView: View {
    let model: StudioViewModel
    private let title = OvParagraph("", style: OvStyle.ui(14, weight: 700), color: OvStyle.title)
    private let body = OvParagraph("", style: OvStyle.ui(12.5), color: Color(1, 1, 1, 0.74))
    private let buttons = [OvButton(""), OvButton(""), OvButton("")]
    private let observer = ModelObserver()
    private var notice: SystemNotice?
    static let cardWidth = 460.0

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        isHitTestable = false
        addSubview(title); addSubview(body)
        for b in buttons { addSubview(b) }
        for (i, b) in buttons.enumerated() {
            b.onTap = { [weak self] in
                guard let self, let notice = self.notice, i < notice.actions.count else { return }
                self.model.performSystemNotice(notice.actions[i], for: notice.kind)
            }
        }
        observer.watch(model)
        observer.watch(model.tourOffer)
        observer.onChange = { [weak self] in self?.refresh() }
        isHidden = true
        refresh()
    }

    /// Shown only once the first-run choice and the tour offer are out of the way.
    func refresh() {
        var current = model.systemNotice
        if model.needsInterfaceModeChoice || model.tourOffer.isVisible { current = nil }
        notice = current
        isHidden = current == nil
        if let n = current {
            title.text = n.title
            body.text = n.detail
            for (i, b) in buttons.enumerated() {
                b.isHidden = i >= n.actions.count
                if i < n.actions.count {
                    b.title = n.actions[i].title
                    b.prominent = i == 0 && n.actions[i] != .dismiss
                    b.sizeToFit()
                }
            }
        }
        needsLayout = true
        setNeedsDisplay()
    }

    var cardRect: Rect {
        let w = min(Self.cardWidth, max(280, bounds.width - 40))
        let h = 16 + 22 + 6 + body.fittingHeight(width: w - 40) + 14 + 28 + 16
        return Rect((bounds.width - w) / 2, bounds.height - h - 28, w, h)
    }

    override func layoutSubviews() {
        let c = cardRect
        title.frame = Rect(c.x + 20, c.y + 16, c.width - 40, 22)
        body.frame = Rect(c.x + 20, c.y + 16 + 22 + 6, c.width - 40, body.fittingHeight(width: c.width - 40))
        // Buttons from the right: the last (dismiss) rightmost, the call to action leftmost.
        var x = c.maxX - 20
        let y = c.maxY - 16 - 28
        for b in buttons.reversed() where !b.isHidden {
            b.sizeToFit()
            x -= b.frame.width
            b.frame = Rect(x, y, b.frame.width, 28)
            x -= 8
        }
    }

    override func draw(_ canvas: Canvas) {
        guard notice != nil else { return }
        let c = cardRect
        canvas.fillRoundedRect(Rect(c.x, c.y + 3, c.width, c.height), radius: 14, Color(0, 0, 0, 0.35))
        canvas.fillRoundedRect(c, radius: 14, Color(hex: 0x15171B))
        canvas.strokeRoundedRect(c.inset(0.5), radius: 13.5, Color(1, 1, 1, 0.14), width: 0.75)
        canvas.fillRoundedRect(Rect(c.x, c.y + 14, 3, c.height - 28), radius: 1.5, OvStyle.amber)
    }

    override func hitTest(_ point: Point) -> View? {
        guard !isHidden, cardRect.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }
}
