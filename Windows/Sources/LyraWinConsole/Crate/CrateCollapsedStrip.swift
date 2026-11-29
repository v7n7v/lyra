import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/CrateShellParts.swift (`CrateCollapsedStrip`). The collapsed crate: one 40 dp line (spec §2.7):
// `[⌃ toggle] [search field 250, "Search everything"  Ctrl+K]  UP NEXT ● <title> · <BPM> · <key>  …  ● AI DJ · mix in 1:25  …
// <analysis line>  412 songs · 6 queued`. A click on the Up next text opens the crate on Up next; the field opens it in Browse
// with the caret in the box.

public final class CrateCollapsedStrip: View {
    public let model: StudioViewModel
    public let search: CrateSearchField
    private let toggle = CrateIconButton(.chevronUp, size: Size(26, 24))
    private var next: UpNextRow?
    private var card = AIDJCardModel.off
    private var importLine: String?
    private var counts = ""
    private var hoverUpNext = false
    private var upNextRect = Rect.zero

    public init(model: StudioViewModel) {
        self.model = model
        search = CrateSearchField(model: model, isActive: false)
        super.init(frame: .zero)
        addSubview(search)
        addSubview(toggle)
        MainActor.assumeIsolated { toggle.onTap = { [weak model] in model?.openCrateFromStrip(nil) } }
    }

    @MainActor
    func refresh() {
        let newNext = model.crateNextUpRow()
        let newCard = model.crateAICard(next: nil)
        let newImport = CrateStripText.importLine(model.trackLibrary.importProgress)
        let newCounts = CrateStripText.counts(songs: model.localLibraryFiles.count, queued: model.queue.upcoming.count)
        search.syncFromModel()
        // Model publishes arrive every couple of seconds while a deck plays: repaint only when the strip's text changed.
        guard newNext != next || newCard != card || newImport != importLine || newCounts != counts else { return }
        next = newNext; card = newCard; importLine = newImport; counts = newCounts
        setNeedsLayout()
        setNeedsDisplay()
    }

    public override func layoutSubviews() {
        let h = bounds.height
        toggle.frame = Rect(12, (h - 24) / 2, 26, 24)
        search.frame = Rect(48, (h - 32) / 2, 250, 32)
        upNextRect = Rect(search.frame.maxX + 14, 0, max(0, bounds.width - search.frame.maxX - 14 - 380), h)
    }

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawStrip(canvas) }
    }

    @MainActor
    private func drawStrip(_ canvas: Canvas) {
        let h = bounds.height
        canvas.fillRoundedRect(bounds, radius: 12, CrateStyle.stripFill)
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 11.5, CrateStyle.hairline, width: 1)
        // UP NEXT ● title · bpm · key
        var x = upNextRect.x
        canvas.caption("Up next", in: Rect(x, 0, 60, h))
        x += 66
        if let next {
            canvas.fitLight(next.fitLight, center: Point(x + 3, h / 2), radius: 3)
            x += 12
            canvas.text(CrateStripText.next(next) ?? "", in: Rect(x, 0, max(0, upNextRect.maxX - x), h),
                        style: Theme.text(12, weight: 600), color: hoverUpNext ? Theme.text : CrateStyle.primaryText)
        } else {
            canvas.text("Nothing queued", in: Rect(x, 0, max(0, upNextRect.maxX - x), h), style: Theme.text(12, weight: 500), color: CrateStyle.tertiaryText)
        }
        // Right side: counts, the analysis line, the AI DJ readout.
        let g = canvas.graphics
        var right = bounds.width - 14
        let countStyle = Theme.text(11.5, weight: 500, align: .trailing)
        let cw = g.measure(counts, countStyle).width.rounded(.up)
        canvas.text(counts, in: Rect(right - cw, 0, cw + 2, h), style: countStyle, color: CrateStyle.tertiaryText)
        right -= cw + 16
        if let line = importLine {
            let style = Theme.text(11, align: .trailing)
            let w = min(230, g.measure(line, style).width.rounded(.up))
            canvas.text(line, in: Rect(right - w, 0, w + 2, h), style: style, color: CrateStyle.tertiaryText)
            right -= w + 16
        }
        if card.isOn {
            let text = card.countdown.map { "AI DJ · \($0)" } ?? "AI DJ"
            let style = TextStyle(family: Theme.fontFamily, size: 12, weight: 600, align: .trailing)
            let w = g.measure(text, style).width.rounded(.up)
            canvas.text(text, in: Rect(right - w, 0, w + 2, h), style: style, color: CrateStyle.primaryText)
            canvas.fillCircle(center: Point(right - w - 11, h / 2), radius: 3.5, CrateStyle.ledColor(card.light))
        }
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let inside = Rect(upNextRect.x, 0, min(upNextRect.width, 300), bounds.height).contains(e.location)
        if inside != hoverUpNext { hoverUpNext = inside; setNeedsDisplay() }
    }

    public override func mouseExited() { hoverUpNext = false; setNeedsDisplay() }
    public override var cursor: Cursor { hoverUpNext ? .hand : .arrow }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            guard e.button == .left else { return }
            if Rect(upNextRect.x, 0, min(upNextRect.width, 300), bounds.height).contains(e.location) {
                model.openCrateFromStrip(.upNext)
            } else if !search.frame.contains(e.location), !toggle.frame.contains(e.location) {
                model.openCrateFromStrip(nil)
            }
        }
    }
}
