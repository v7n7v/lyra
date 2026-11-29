import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// The Live tab of the AI DJ panel (Mac: AIDJ/AIDJPanelView.swift, AIDJCoPilotCard.swift, AIDJNotesView.swift): status,
// now / next / plan, the energy curve (a set only), steering, the co-pilot card, DJ notes, the token line and
// Stop / Turn off. Flat controls only; the only light is the LEDs.

// MARK: - Small pieces

/// A row of tags (height 18, radius 5, mono 10.5 / 600, fill = text colour at 8 %).
final class OvTagRow: View, OvSizable, @unchecked Sendable {
    var tags: [(text: String, color: Color)] = [] { didSet { setNeedsDisplay() } }
    init() { super.init(frame: Rect(0, 0, 0, 18)); isHitTestable = false }
    func fittingHeight(width: Double) -> Double { 18 }
    override func draw(_ canvas: Canvas) {
        var x = 0.0
        for t in tags {
            let w = OvMetrics.width(t.text, OvStyle.mono(10.5)) + 14
            canvas.fillRoundedRect(Rect(x, 0, w, 18), radius: 5, t.color.withAlpha(0.08))
            canvas.text(t.text, in: Rect(x + 7, 0, w - 14, 18), style: OvStyle.mono(10.5), color: t.color)
            x += w + 6
        }
    }
}

/// "ENERGY" with the target readout and the set's curve (54 dp tall; a 2 dp "you are here" marker with an 8 dp dot).
final class AIDJEnergyStrip: View, OvSizable, @unchecked Sendable {
    var points: [ArcPoint] = [] { didSet { setNeedsDisplay() } }
    var fraction = 0.0 { didSet { setNeedsDisplay() } }
    var target = 5.0 { didSet { setNeedsDisplay() } }

    init() { super.init(frame: Rect(0, 0, 0, 76)); isHitTestable = false }
    func fittingHeight(width: Double) -> Double { 76 }

    /// Vertical position for an energy of 1...10 (10 near the top, 1 near the bottom, with a small margin).
    static func y(forEnergy energy: Double, height: Double) -> Double {
        let e = min(max(energy, 1), 10)
        return height - height * ((e - 1) / 9) * 0.9 - height * 0.05
    }

    override func draw(_ canvas: Canvas) {
        canvas.text("ENERGY", in: Rect(0, 0, 100, 14), style: OvStyle.ui(10, weight: 600, spacing: 0.8), color: OvStyle.tertiary)
        canvas.text("Target now " + String(format: "%.1f", target), in: Rect(bounds.width - 140, 0, 140, 14),
                    style: OvStyle.mono(10.5, weight: 400, align: .trailing), color: Color(1, 1, 1, 0.5))
        let r = Rect(0, 22, bounds.width, 54)
        canvas.fillRoundedRect(r, radius: 6, OvStyle.trackFill)
        guard let first = points.first else { return }
        func pt(_ p: ArcPoint) -> Point {
            Point(r.x + r.width * min(max(p.position, 0), 1), r.y + Self.y(forEnergy: p.energy, height: r.height))
        }
        let area = Path { path in
            let s = pt(first)
            path.move(Point(s.x, r.maxY)); path.line(s)
            for p in points.dropFirst() { path.line(pt(p)) }
            if let l = points.last { path.line(Point(pt(l).x, r.maxY)) }
            path.close()
        }
        canvas.fill(area, Color(1, 1, 1, 0.08))
        let line = Path { path in
            path.move(pt(first))
            for p in points.dropFirst() { path.line(pt(p)) }
        }
        canvas.stroke(line, Color(1, 1, 1, 0.55), width: 1.5)
        let x = r.x + r.width * min(max(fraction, 0), 1)
        canvas.fillRect(Rect(x - 1, r.y, 2, r.height), OvStyle.blue)
        canvas.fillCircle(center: Point(x, r.y + Self.y(forEnergy: target, height: r.height)), radius: 4, OvStyle.blue)
    }
}

/// NOW / NEXT / PLAN: what is on air, what comes next and how the mix is planned (the readout of the AI DJ key).
final class AIDJNowNextCard: View, OvSizable, @unchecked Sendable {
    struct Row: Equatable { var caption: String; var text: String; var warning = false }
    var rows: [Row] = [] { didSet { if rows != oldValue { invalidateLayoutChain() } } }
    private let pad = 10.0
    private let captionWidth = 44.0
    private let style = OvStyle.ui(12)

    init() { super.init(frame: .zero); isHitTestable = false }

    private func textWidth(_ w: Double) -> Double { max(0, w - pad * 2 - captionWidth) }

    func fittingHeight(width: Double) -> Double {
        guard !rows.isEmpty else { return 0 }
        let tw = textWidth(width)
        return pad * 2 - 2 + rows.reduce(0) { $0 + Double(OvMetrics.wrap($1.text, style: style, width: tw).count) * 17 + 2 }
    }

    override func draw(_ canvas: Canvas) {
        guard !rows.isEmpty else { return }
        canvas.fillRoundedRect(bounds, radius: 8, OvStyle.trackFill)
        var y = pad
        let tw = textWidth(bounds.width)
        for row in rows {
            let lines = OvMetrics.wrap(row.text, style: style, width: tw)
            canvas.text(row.caption, in: Rect(pad, y, captionWidth, 17), style: OvStyle.ui(9.5, weight: 700, spacing: 0.8), color: OvStyle.quiet)
            for (i, l) in lines.enumerated() {
                canvas.text(l, in: Rect(pad + captionWidth, y + Double(i) * 17, tw, 17), style: style,
                            color: row.warning ? OvStyle.amber : Color(1, 1, 1, 0.82))
            }
            y += Double(lines.count) * 17 + 2
        }
    }
}

/// The steering buttons in one flat track (More energy, Chill, Surprise me for a set, Skip, Love).
final class AIDJSteeringRow: View, OvSizable, @unchecked Sendable {
    struct Item { var title: String; var glyph: OvGlyph; var isOn: Bool; var action: () -> Void }
    private var buttons: [OvButton] = []
    var iconsOnly = false { didSet { if iconsOnly != oldValue { relabel() } } }
    private var items: [Item] = []

    init() { super.init(frame: Rect(0, 0, 0, 28)); }

    func fittingHeight(width: Double) -> Double { 28 }

    func set(items: [Item], enabled: Bool) {
        if items.map({ $0.title }) != self.items.map({ $0.title }) {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = items.map { item in
                let b = OvButton(item.title, glyph: item.glyph)
                b.onTap = { item.action() }
                addSubview(b)
                return b
            }
        }
        self.items = items
        for (b, item) in zip(buttons, items) {
            b.isOn = item.isOn
            b.onTap = item.action
            b.isEnabled = enabled
        }
        relabel()
    }

    private func relabel() {
        for (b, item) in zip(buttons, items) {
            b.title = iconsOnly ? "" : item.title
            b.sizeToFit()
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        var x = 2.0
        for b in buttons {
            b.frame = Rect(x, 2, b.fittingWidth, 24)
            x += b.fittingWidth + 2
        }
    }

    override func draw(_ canvas: Canvas) { canvas.fillRoundedRect(bounds, radius: 8, OvStyle.trackFill) }
}

// MARK: - Co-pilot

/// Co-pilot: the next songs the AI proposes, with reasons. Approve queues one; Swap offers three alternatives; Remove
/// drops it. A countdown shows what happens when it ends.
final class AIDJCoPilotCard: View, OvSizable, @unchecked Sendable {
    let session: AIDJSessionController
    private let column = OvColumn(spacing: 8, insets: Insets(10), fill: OvStyle.trackFill, cornerRadius: 8)
    private var signature = ""

    init(session: AIDJSessionController) {
        self.session = session
        super.init(frame: .zero)
        addSubview(column)
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        onMain { rebuildIfNeeded() }
    }

    @MainActor private func rebuildIfNeeded() {
        let sig = [session.coPilotCountdown.map(String.init) ?? "-", session.swappingVideoID ?? "-",
                   session.proposals.map(\.id).joined(separator: ","), session.swapOptions.map(\.id).joined(separator: ",")].joined(separator: "|")
        guard sig != signature else { return }
        signature = sig
        column.subviews.forEach { $0.removeFromSuperview() }
        let head = OvColumn(spacing: 0)
        head.add(ovSectionTitle("Next up: your call"))
        column.add(head)
        if let seconds = session.coPilotCountdown {
            column.add(ovCaption(session.coPilotTimeout == .playAIPick
                                 ? "No answer in \(seconds) s: the AI's top pick plays."
                                 : "No answer in \(seconds) s: your queue plays."))
        }
        if session.proposals.isEmpty {
            column.add(OvParagraph("Looking for the next songs…", style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.45)))
        }
        for p in session.proposals {
            column.add(proposalBlock(p))
            if session.swappingVideoID == p.id { column.add(swapBlock()) }
        }
        invalidateLayoutChain()
    }

    @MainActor private func proposalBlock(_ p: AIDJProposal) -> View {
        let box = OvColumn(spacing: 3)
        box.add(OvParagraph(p.candidate.title, style: OvStyle.ui(12.5, weight: 600), color: Color(1, 1, 1, 0.92), maxLines: 1))
        box.add(OvParagraph(p.candidate.artist, style: OvStyle.ui(11), color: Color(1, 1, 1, 0.55), maxLines: 1))
        box.add(OvParagraph(p.reason, style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.75)))
        if let t = p.transitionNote, !t.isEmpty {
            box.add(OvParagraph("Transition: \(t)", style: OvStyle.ui(11), color: Color(1, 1, 1, 0.55)))
        }
        let buttons = ButtonRow()
        let id = p.id
        buttons.add(OvButton("Approve", glyph: .check, prominent: true) { [session] in session.approve(id) })
        buttons.add(OvButton("Swap", glyph: .swap) { [session] in session.requestSwap(id) })
        buttons.add(OvButton("Remove", glyph: .cross) { [session] in session.remove(id) })
        box.add(buttons)
        return box
    }

    @MainActor private func swapBlock() -> View {
        let box = OvColumn(spacing: 4, insets: Insets(8), fill: Color(1, 1, 1, 0.05), cornerRadius: 6)
        box.add(ovSectionTitle("Swap for"))
        for option in session.swapOptions {
            let row = ButtonRow()
            row.leading = OvParagraph("\(option.candidate.title) · \(option.candidate.artist)", style: OvStyle.ui(11.5), color: OvStyle.primary, maxLines: 1)
            let id = option.id
            row.add(OvButton("Use this") { [session] in session.chooseSwap(id) })
            box.add(row)
        }
        let cancel = ButtonRow()
        cancel.add(OvButton("Cancel") { [session] in session.cancelSwap() })
        box.add(cancel)
        return box
    }
}

/// Buttons left to right (optionally with a leading text that takes the remaining width).
final class ButtonRow: View, OvSizable, @unchecked Sendable {
    var leading: OvParagraph? { didSet { if let l = leading { addSubview(l) } } }
    func add(_ b: OvButton) { addSubview(b) }
    func fittingHeight(width: Double) -> Double { 24 }
    override func layoutSubviews() {
        let buttons = subviews.compactMap { $0 as? OvButton }
        if leading != nil {
            var x = bounds.width
            for b in buttons.reversed() { x -= b.fittingWidth; b.frame = Rect(x, 0, b.fittingWidth, 24); x -= 4 }
            leading?.frame = Rect(0, 4, max(0, x - 4), 16)
        } else {
            var x = 0.0
            for b in buttons { b.frame = Rect(x, 0, b.fittingWidth, 24); x += b.fittingWidth + 2 }
        }
    }
}

// MARK: - Notes and tokens

/// DJ notes: why each song and transition was chosen, and when the AI was unavailable. Newest first; at most 150 dp.
final class AIDJNotesView: View, OvSizable, @unchecked Sendable {
    private let title = ovSectionTitle("DJ notes")
    private let empty = OvParagraph("Notes about each pick appear here.", style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.45))
    private let list = OvColumn(spacing: 7)
    private let scroll: OvScroll
    private var ids: [UUID] = []
    static let maxHeight = 150.0

    init() {
        scroll = OvScroll(content: list)
        super.init(frame: .zero)
        addSubview(title); addSubview(empty); addSubview(scroll)
    }

    static func label(for kind: AIDJNote.Kind) -> String {
        switch kind {
        case .song: return "Why this song"
        case .transition: return "Why this transition"
        case .fallback: return "AI unavailable"
        case .info: return "Note"
        }
    }

    func update(notes: [AIDJNote]) {
        let new = notes.map(\.id)
        guard new != ids else { return }
        ids = new
        list.subviews.forEach { $0.removeFromSuperview() }
        for n in notes {
            let box = OvColumn(spacing: 1)
            box.add(OvParagraph(Self.label(for: n.kind), style: OvStyle.ui(10, weight: 600), color: n.kind == .fallback ? OvStyle.amber : Color(1, 1, 1, 0.45)))
            box.add(OvParagraph(n.text, style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.82)))
            list.add(box)
        }
        empty.isHidden = !notes.isEmpty
        scroll.isHidden = notes.isEmpty
        invalidateLayoutChain()
    }

    private func listHeight(_ width: Double) -> Double { list.fittingHeight(width: max(0, width - 10)) }

    func fittingHeight(width: Double) -> Double {
        if ids.isEmpty { return 14 + 6 + empty.fittingHeight(width: width) }
        return 14 + 6 + min(Self.maxHeight, listHeight(width))
    }

    override func layoutSubviews() {
        title.frame = Rect(0, 0, bounds.width, 14)
        let top = 20.0
        if ids.isEmpty {
            empty.frame = Rect(0, top, bounds.width, empty.fittingHeight(width: bounds.width))
        } else {
            let lh = listHeight(bounds.width)
            scroll.frame = Rect(0, top, bounds.width, min(Self.maxHeight, lh))
            scroll.contentHeight = lh
            list.frame = Rect(0, 0, max(0, bounds.width - 10), lh)
        }
    }
}

// MARK: - The Live tab

final class AIDJLiveView: View, OvSizable, @unchecked Sendable {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)
    private let tags = OvTagRow()
    private let status = OvParagraph("", style: OvStyle.ui(12), color: Color(1, 1, 1, 0.6), maxLines: 3)
    private let nowNext = AIDJNowNextCard()
    private let energy = AIDJEnergyStrip()
    private let keepingRow = AIDJKeepingItRow()
    private let steering = AIDJSteeringRow()
    private var coPilot: AIDJCoPilotCard!
    private let notes = AIDJNotesView()
    private let tokenLine = OvParagraph("", style: OvStyle.ui(11), color: Color(1, 1, 1, 0.5))
    private let footer = ButtonRow()
    private let closeButton = OvButton("Close", glyph: .cross)
    private let failedRow = ButtonRow()
    private let stopButton = OvButton("Stop", glyph: .stop)

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        onMain { self.build() }
    }

    @MainActor private func build() {
        let session = model.aiDJSession
        coPilot = AIDJCoPilotCard(session: session)
        keepingRow.onPick = { [model] g in model.setAIDJContinuationGenre(g) }
        stopButton.onTap = { [session] in session.stop() }
        closeButton.onTap = { [session] in session.stop() }
        footer.leading = tokenLine
        footer.add(stopButton)
        failedRow.leading = OvParagraph("")
        failedRow.add(closeButton)
        for v in [tags, status, nowNext, energy, keepingRow, steering, coPilot!, notes, footer, failedRow] as [View] { column.add(v) }
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        onMain {
            let session = model.aiDJSession
            guard session.isActive else { return }
            var failed = false
            if case .failed = session.phase { failed = true }
            var t: [(String, Color)] = []
            if session.isQueueDriven {
                t = model.aiDJLiveQueueTags.map { ($0, OvStyle.secondary) }
            } else if let r = session.request {
                t = [(r.genre.displayName.uppercased(), OvStyle.secondary), (r.mode == .coPilot ? "CO-PILOT" : "HANDS-FREE", OvStyle.secondary)]
            }
            tags.tags = t
            status.text = session.statusLine
            status.color = Color(1, 1, 1, failed ? 0.85 : 0.6)

            // Everything below the status is for a run that is going, not a failed one.
            failedRow.isHidden = !failed
            for v in [nowNext, energy, keepingRow, steering, coPilot!, notes, footer] as [View] { v.isHidden = failed }
            if !failed {
                nowNext.rows = nowNextRows(session)
                nowNext.isHidden = nowNext.rows.isEmpty
                let showsCurve = model.aiDJLiveShowsEnergyCurve
                energy.isHidden = !showsCurve
                if showsCurve { energy.points = session.curvePoints; energy.fraction = session.elapsedFraction; energy.target = session.currentTargetEnergy }
                keepingRow.isHidden = !model.aiDJContinuationPickerIsVisible
                keepingRow.setGenre(name: model.aiDJContinuationGenreName)
                var items: [AIDJSteeringRow.Item] = [
                    .init(title: "More energy", glyph: .energy, isOn: session.energyShift > 0) { session.send(.moreEnergy) },
                    .init(title: "Chill", glyph: .chill, isOn: session.energyShift < 0) { session.send(.chill) }
                ]
                if !session.isQueueDriven {
                    items.append(.init(title: "Surprise me", glyph: .surprise, isOn: session.surpriseArmed) { session.send(.surpriseMe) })
                }
                items.append(.init(title: "Skip", glyph: .skip, isOn: false) { session.send(.skip) })
                items.append(.init(title: "Love", glyph: .heart, isOn: false) { session.send(.love) })
                steering.set(items: items, enabled: session.phase == .playing)
                coPilot.isHidden = !session.isCoPilot
                if session.isCoPilot { coPilot.refresh() }
                notes.update(notes: session.notes)
                tokenLine.text = tokenText(session)
                tokenLine.isHidden = session.budget == nil
                stopButton.title = session.isQueueDriven ? "Turn off" : "Stop"
                stopButton.sizeToFit()
            }
            invalidateLayoutChain()
        }
    }

    @MainActor private func nowNextRows(_ session: AIDJSessionController) -> [AIDJNowNextCard.Row] {
        var rows: [AIDJNowNextCard.Row] = []
        if let now = session.nowPlaying {
            rows.append(.init(caption: "NOW", text: now.artist.isEmpty ? now.title : "\(now.title) · \(now.artist)"))
        }
        if session.isCoPilot, let p = session.proposals.first {
            rows.append(.init(caption: "NEXT", text: "\(p.candidate.title) · \(p.candidate.artist)"))
        } else if let next = model.autopilot.nextItem {
            rows.append(.init(caption: "NEXT", text: next.artist.isEmpty ? next.title : "\(next.title) · \(next.artist)"))
        }
        if let plan = model.autopilot.planSummary, !plan.isEmpty { rows.append(.init(caption: "PLAN", text: plan)) }
        return rows
    }

    @MainActor private func tokenText(_ session: AIDJSessionController) -> String {
        guard let budget = session.budget else { return "" }
        let used = AIDJLiveView.grouped(budget.used.total)
        return budget.cap == 0 ? "AI tokens used: \(used)" : "AI tokens used: \(used) of \(AIDJLiveView.grouped(budget.cap))"
    }

    static func grouped(_ n: Int) -> String {
        let s = String(abs(n))
        var out = ""
        for (i, ch) in s.reversed().enumerated() {
            if i > 0 && i % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + String(out.reversed())
    }
}
