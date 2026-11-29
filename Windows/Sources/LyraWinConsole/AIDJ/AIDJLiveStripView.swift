import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

/// The AI DJ live strip (Mac: AIDJ/AIDJLiveStrip.swift, `.slim`): one row, 36 dp, radius 9, `flat.track` fill. It is on
/// screen for every AI DJ run (queue-only mixing included) and hides itself when none runs: status LED, the headline
/// (the newest DJ note), the co-pilot's decision (Next <title> with the countdown and Approve / Swap / Remove, or the
/// three swap options), the steering buttons (no Surprise me for a queue run), Panel and Stop / Turn off / Close.
///
/// The shell places it above the crate (`AIDJStripModel.showsStripAboveCrate` says when there is room) and can ask for
/// it with `ConsoleOverlays.liveStrip(for:)`.
public final class AIDJLiveStripView: View, @unchecked Sendable {
    public let model: StudioViewModel
    public static let height = 36.0

    private let led = LED(frame: Rect(0, 0, 8, 8), color: OvStyle.green, isOn: false)
    private let headline = Label("", style: OvStyle.ui(12, weight: 500), color: Color(1, 1, 1, 0.7))
    private var decision: [View] = []
    private var steering: [OvButton] = []
    private var steeringTitles: [String] = []
    private let panelButton = OvButton("Panel", glyph: .list)
    private let stopButton = OvButton("Stop", glyph: .stop)
    private let observer = ModelObserver()
    private var signature = ""
    private var iconsOnly = false
    private var stripModel: AIDJStripModel?
    /// The strip's current model (for tests and the shell).
    var current: AIDJStripModel? { stripModel }

    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: Rect(0, 0, 0, Self.height))
        onMain { self.build() }
    }

    @MainActor private func build() {
        for v in [led, headline, panelButton, stopButton] as [View] { addSubview(v) }
        panelButton.onTap = { [model] in model.openAIDJLivePanel() }
        stopButton.onTap = { [model] in model.aiDJSession.stop() }
        observer.watch(model.aiDJSession)
        observer.watch(model)
        observer.onChange = { [weak self] in self?.refresh() }
        isHidden = true
        refresh()
    }

    public func refresh() { onMain { refreshFromModel() } }

    @MainActor private func refreshFromModel() {
        let session = model.aiDJSession
        isHidden = !session.isActive
        guard session.isActive else { signature = ""; return }
        let m = AIDJStripModel(phase: session.phase, statusLine: session.statusLine, notes: session.notes,
                               proposals: session.proposals, swappingVideoID: session.swappingVideoID,
                               swapOptions: session.swapOptions, coPilotCountdown: session.coPilotCountdown,
                               isCoPilot: session.isCoPilot, isQueueDriven: session.isQueueDriven)
        let sig = "\(m)|\(session.energyShift)|\(session.surpriseArmed)"
        guard sig != signature else { return }
        signature = sig
        stripModel = m

        switch m.led {
        case .playing: led.color = OvStyle.green
        case .warmingUp: led.color = OvStyle.amber
        case .failed: led.color = OvStyle.red
        case .off: led.color = OvStyle.green
        }
        led.isOn = m.led != .off
        headline.text = m.headline
        headline.color = Color(1, 1, 1, m.isFailed ? 0.88 : 0.7)

        decision.forEach { $0.removeFromSuperview() }
        decision = buildDecision(m, session)
        decision.forEach { addSubview($0) }

        steering.forEach { $0.removeFromSuperview() }
        steering = []
        steeringTitles = []
        if !m.isFailed {
            func add(_ title: String, _ glyph: OvGlyph, on: Bool, _ action: @escaping () -> Void) {
                let b = OvButton(title, glyph: glyph, onTap: action)
                b.isOn = on
                b.isEnabled = m.steeringEnabled
                steering.append(b)
                steeringTitles.append(title)
                addSubview(b)
            }
            add("More energy", .energy, on: session.energyShift > 0) { session.send(.moreEnergy) }
            add("Chill", .chill, on: session.energyShift < 0) { session.send(.chill) }
            if m.showsSurprise { add("Surprise me", .surprise, on: session.surpriseArmed) { session.send(.surpriseMe) } }
            add("Love", .heart, on: false) { session.send(.love) }
            add("Skip", .skip, on: false) { session.send(.skip) }
        }
        panelButton.isHidden = m.isFailed
        stopButton.title = m.isFailed ? "Close" : (m.isQueueDriven ? "Turn off" : "Stop")
        stopButton.glyph = m.isFailed ? .cross : .stop
        stopButton.sizeToFit()
        applySteeringLabels()
        setNeedsLayout()
        setNeedsDisplay()
    }

    private func applySteeringLabels() {
        let icons = AIDJStripModel.steeringLayout(width: bounds.width, stacked: false, showsDecision: stripModel?.showsDecision ?? false) == .iconOnly
        iconsOnly = icons
        for (b, title) in zip(steering, steeringTitles) { b.title = icons ? "" : title; b.sizeToFit() }
    }

    // MARK: Decision area

    private func label(_ text: String, _ style: TextStyle, _ color: Color, maxWidth: Double? = nil) -> Label {
        let l = Label(text, style: style, color: color)
        let w = OvMetrics.width(text, style)
        l.frame = Rect(0, 0, min(w, maxWidth ?? w), 16)
        return l
    }

    @MainActor private func buildDecision(_ m: AIDJStripModel, _ session: AIDJSessionController) -> [View] {
        var out: [View] = []
        func tag(_ seconds: Int) -> View {
            let t = StripTag(text: "\(seconds) s", color: OvStyle.amber)
            return t
        }
        switch m.decision {
        case .none:
            break
        case .proposal(let p):
            out.append(label("NEXT", OvStyle.ui(10.5, weight: 600, spacing: 0.6), Color(1, 1, 1, 0.45)))
            let text = p.artist.isEmpty ? p.title : "\(p.title) · \(p.artist)"
            out.append(label(text, OvStyle.ui(12, weight: 600), Color(1, 1, 1, 0.92), maxWidth: 230))
            if let s = p.countdownSeconds { out.append(tag(s)) }
            let id = p.videoID
            let approve = OvButton("Approve", glyph: .check, prominent: true) { session.approve(id) }
            out.append(approve)
            out.append(OvButton("Swap", glyph: .swap) { session.requestSwap(id) })
            out.append(OvButton("Remove", glyph: .cross) { session.remove(id) })
        case .swapping(_, let options, let countdown):
            if let s = countdown { out.append(tag(s)) }
            out.append(label("SWAP FOR", OvStyle.ui(10.5, weight: 600, spacing: 0.6), Color(1, 1, 1, 0.45)))
            if options.isEmpty { out.append(label("Finding alternatives…", OvStyle.ui(11.5), Color(1, 1, 1, 0.5))) }
            for o in options {
                let b = OvButton(o.title) { session.chooseSwap(o.id) }
                b.frame.width = min(130, b.fittingWidth)
                out.append(b)
            }
            out.append(OvButton("", glyph: .cross) { session.cancelSwap() })
        }
        return out
    }

    // MARK: Layout

    public override func frameSizeDidChange() { applySteeringLabels(); setNeedsLayout() }

    public override func layoutSubviews() {
        let h = bounds.height
        led.frame = Rect(12, (h - 8) / 2, 8, 8)
        var right = bounds.width - 12
        stopButton.frame = Rect(right - stopButton.fittingWidth, 6, stopButton.fittingWidth, 24)
        right = stopButton.frame.x - 2
        if !panelButton.isHidden {
            panelButton.frame = Rect(right - panelButton.fittingWidth, 6, panelButton.fittingWidth, 24)
            right = panelButton.frame.x - 10
        }
        for b in steering.reversed() {
            b.frame = Rect(right - b.fittingWidth, 6, b.fittingWidth, 24)
            right = b.frame.x - 2
        }
        if !steering.isEmpty { right -= 8 }
        // The decision area sits between the headline and the steering buttons.
        var dx = right
        for v in decision.reversed() {
            let w = v.frame.width
            dx -= w
            v.frame = Rect(dx, v is Label ? (h - 16) / 2 : (v is StripTag ? (h - 18) / 2 : 6), w, v.frame.height)
            dx -= 6
        }
        let left = 28.0
        let decisionLeft = decision.isEmpty ? right : dx + 6
        headline.frame = Rect(left, (h - 16) / 2, max(0, decisionLeft - left - 10), 16)
    }

    public override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 9, OvStyle.trackFill)
    }
}

/// A small tag on the strip (the co-pilot countdown): height 18, radius 5, mono 10.5 / 600, fill = text colour at 8 %.
final class StripTag: View, @unchecked Sendable {
    let text: String
    let color: Color
    init(text: String, color: Color) {
        self.text = text; self.color = color
        super.init(frame: Rect(0, 0, OvMetrics.width(text, OvStyle.mono(10.5)) + 14, 18))
        isHitTestable = false
    }
    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 5, color.withAlpha(0.08))
        canvas.text(text, in: bounds.inset(Insets(horizontal: 7, vertical: 0)), style: OvStyle.mono(10.5), color: color)
    }
}
