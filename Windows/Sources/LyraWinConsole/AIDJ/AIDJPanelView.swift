import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

/// The setup's connection line (Mac: `AIDJConnectionLine`): an LED and what it means, with Retry / Settings / Open
/// Settings when something is wrong. The words come from the model's `AIDJConnectionLine`.
final class AIDJConnectionLineView: View, OvSizable, @unchecked Sendable {
    private let led = LED(frame: Rect(0, 0, 9, 9), color: OvStyle.green, isOn: false)
    private let headline = Label("", style: OvStyle.ui(12, weight: 600), color: Color(1, 1, 1, 0.88))
    private let detail = OvParagraph("", style: OvStyle.ui(11), color: Color(1, 1, 1, 0.58))
    private var buttons: [OvButton] = []
    var onRetry: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    private(set) var status: AIDJConnectionStatus = .notConfigured

    init() {
        super.init(frame: .zero)
        addSubview(led); addSubview(headline); addSubview(detail)
    }

    func update(_ status: AIDJConnectionStatus) {
        self.status = status
        led.color = ledColor(AIDJConnectionLine.led(status))
        led.isOn = AIDJConnectionLine.isLit(status)
        headline.text = AIDJConnectionLine.headline(status)
        headline.color = status.isReady ? OvStyle.green : Color(1, 1, 1, 0.88)
        let d = AIDJConnectionLine.detail(status)
        detail.text = d ?? ""
        detail.isHidden = d == nil
        buttons.forEach { $0.removeFromSuperview() }
        buttons = AIDJConnectionLine.actions(status).map { action in
            switch action {
            case .retry: return OvButton("Retry") { [weak self] in self?.onRetry?() }
            case .openSettings:
                let title: String
                if case .failed = status { title = "Settings" } else { title = "Open Settings" }
                return OvButton(title) { [weak self] in self?.onOpenSettings?() }
            }
        }
        buttons.forEach { addSubview($0) }
        setNeedsLayout()
        setNeedsDisplay()
    }

    private func ledColor(_ led: AIDJConnectionLine.LED) -> Color {
        switch led { case .green: return OvStyle.green; case .amber: return OvStyle.amber; case .red: return OvStyle.red }
    }

    private var buttonsWidth: Double { buttons.reduce(0) { $0 + $1.fittingWidth + 2 } }
    private func textWidth(_ w: Double) -> Double { max(0, w - 10 - 19 - 8 - buttonsWidth - 4) }

    func fittingHeight(width: Double) -> Double {
        16 + 16 + (detail.isHidden ? 0 : 2 + detail.fittingHeight(width: textWidth(width)))
    }

    override func layoutSubviews() {
        let tw = textWidth(bounds.width)
        led.frame = Rect(10, 12, 9, 9)
        headline.frame = Rect(28, 8, tw, 16)
        detail.frame = Rect(28, 26, tw, detail.fittingHeight(width: tw))
        var x = bounds.width - 8
        for b in buttons.reversed() { x -= b.fittingWidth; b.frame = Rect(x, 5, b.fittingWidth, 24); x -= 2 }
    }

    override func draw(_ canvas: Canvas) { canvas.fillRoundedRect(bounds, radius: 7, Color(1, 1, 1, 0.045)) }
}

/// The AI DJ setup panel: a 460 dp card with the header (status LED, "AI DJ", the key's status line and the primary
/// action), a Setup / Live tab group while a run is active, a scrolling body that never grows past 520 dp, and the
/// connection line. It shows and hides itself from `model.aiDJPanel.isOpen` and reads everything from the model.
///
/// Placement: the shell gives it a frame at the header's AI DJ key; the card is `AIDJPanelView.width` wide and
/// `preferredHeight` tall (anchored at the top-left of the frame); everything else in the frame is transparent to the
/// mouse.
public final class AIDJPanelView: View, @unchecked Sendable {
    public let model: StudioViewModel
    public static let width = 460.0
    public static let maxBodyHeight = 520.0

    private let statusLED = LED(frame: Rect(0, 0, 10, 10), color: OvStyle.green, isOn: false)
    private let titleLabel = Label("AI DJ", style: OvStyle.ui(15, weight: 600), color: Color(1, 1, 1, 0.92))
    private let detailLabel = Label("", style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.55))
    private let primary = OvButton("Start AI DJ", glyph: .play, prominent: true)
    private let closeButton = OvButton("", glyph: .cross)
    private let tabs = OvTabs(items: ["Setup", "Live"])
    private let ruleTop = OvRule()
    private let ruleBottom = OvRule()
    private let connection = AIDJConnectionLineView()
    private let body = OvColumn(spacing: 0, insets: Insets(16))
    private let scroll: OvScroll
    private var sections: [any AIDJSection] = []
    private var setupColumn: OvColumn!
    private var live: AIDJLiveView!
    private let observer = ModelObserver()
    private var wasOpen = false
    /// What the card is tall enough for now (the shell may use it to size the frame).
    public private(set) var preferredHeight = 0.0

    public init(model: StudioViewModel) {
        self.model = model
        scroll = OvScroll(content: body)
        super.init(frame: .zero)
        onMain { self.build() }
    }

    @MainActor private func build() {
        for v in [statusLED, titleLabel, detailLabel, primary, closeButton, tabs, ruleTop, scroll, ruleBottom, connection] as [View] { addSubview(v) }
        setupColumn = OvColumn(spacing: 20)
        let what = AIDJWhatToPlaySection(model: model)
        let mixing = AIDJMixingSection(model: model)
        let queueEnd = AIDJQueueEndSection(model: model)
        sections = [what, mixing, queueEnd]
        for s in sections { setupColumn.add(s) }
        live = AIDJLiveView(model: model)
        body.add(setupColumn)
        body.add(live)

        primary.onTap = { [weak self] in
            guard let self else { return }
            self.sections.forEach { $0.commitPending() }
            self.model.toggleAIDJFromSetupPanel()
        }
        closeButton.onTap = { [model] in model.aiDJPanel.isOpen = false }
        tabs.onChange = { [model] i in model.aiDJPanel.tab = i == 1 ? .live : .setup }
        connection.onRetry = { [model] in model.retryAIDJConnection() }
        connection.onOpenSettings = { [model] in model.openAIDJSettingsFromPanel() }

        observer.watch(model)
        observer.watch(model.aiDJPanel)
        observer.watch(model.aiDJMerge)
        observer.watch(model.aiDJSession)
        observer.watch(model.autopilot)
        observer.onChange = { [weak self] in self?.refresh() }
        ConsoleOverlays.anchors.register(.aiDJSetup, view: self)
        isHidden = true
        refresh()
    }

    // MARK: Model -> view

    public func refresh() {
        onMain { refreshFromModel() }
    }

    @MainActor private func refreshFromModel() {
        let panel = model.aiDJPanel
        let open = panel.isOpen
        if open != wasOpen {
            wasOpen = open
            isHidden = !open
            if open {
                model.aiDJSetupPanelDidAppear()
                model.checkAIDJConnection()
            } else {
                sections.forEach { $0.commitPending() }
                model.aiDJSetupPanelDidDisappear()
            }
        }
        guard open else { return }

        let session = model.aiDJSession
        let active = session.isActive
        if !active && panel.tab == .live { model.aiDJSessionActiveDidChange(false) }
        let showLive = panel.tab == .live && active

        // The header: the key's status (the shared one, the same the header key reads) and the primary action.
        let merged = model.aiDJMerge.keyStatus
        let status = merged.isOn == model.isAIDJOn ? merged : model.aiDJKeyStatus
        let display = AIDJKeyDisplay.make(status: status, setup: model.aiDJSetup, mixNowReady: model.mixNowAvailable)
        let tone: Color
        switch display.tone { case .off, .green: tone = OvStyle.green; case .amber: tone = OvStyle.amber; case .red: tone = OvStyle.red }
        statusLED.color = tone
        statusLED.isOn = display.tone != .off
        detailLabel.text = display.detail
        detailLabel.color = display.isOn ? tone : Color(1, 1, 1, 0.55)
        let isOn = model.isAIDJOn
        primary.title = model.aiDJSetupPrimaryActionTitle
        primary.glyph = isOn ? .stop : .play
        primary.prominent = !isOn
        primary.sizeToFit()

        tabs.isHidden = !active
        tabs.selectedIndex = showLive ? 1 : 0
        setupColumn.isHidden = showLive
        live.isHidden = !showLive
        if showLive { live.refresh() } else { sections.forEach { $0.refresh() } }
        connection.update(model.aiDJConnection)
        body.invalidateLayoutChain()
        invalidateLayoutChain()
    }

    // MARK: Layout

    private let headerHeight = 40.0

    private var cardRect: Rect { Rect(0, 0, Self.width, min(bounds.height > 0 ? bounds.height : preferredHeight, preferredHeight)) }

    /// Heights of the parts at the card width.
    private func metrics() -> (body: Double, content: Double, connection: Double, tabs: Double) {
        let w = Self.width
        let content = body.fittingHeight(width: w - 0)   // the body column carries its own 16 dp insets
        let conn = connection.fittingHeight(width: w - 24)
        return (min(Self.maxBodyHeight, content), content, conn, tabs.isHidden ? 0 : 36)
    }

    public override func layoutSubviews() {
        let m = metrics()
        let w = Self.width
        statusLED.frame = Rect(16 + 2, 16 + 15, 10, 10)
        titleLabel.frame = Rect(44, 16, 200, 20)
        detailLabel.frame = Rect(44, 36, w - 44 - 16 - primary.frame.width - 40, 16)
        closeButton.frame = Rect(w - 16 - 26, 16 + 8, 26, 24)
        primary.frame = Rect(closeButton.frame.x - 6 - primary.frame.width, 16 + 6, primary.frame.width, 28)
        tabs.frame = Rect(16, 16 + headerHeight + 2, 160, 28)
        var y = 16 + headerHeight + 12 + m.tabs
        ruleTop.frame = Rect(0, y, w, 1)
        y += 1
        scroll.frame = Rect(0, y, w, m.body)
        body.frame = Rect(0, 0, w, m.content)
        scroll.contentHeight = m.content
        y += m.body
        ruleBottom.frame = Rect(0, y, w, 1)
        y += 1
        connection.frame = Rect(12, y + 12, w - 24, m.connection)
        preferredHeight = y + 12 + m.connection + 12
    }

    // MARK: Drawing and hit testing

    public override func draw(_ canvas: Canvas) {
        let r = cardRect
        canvas.fillRoundedRect(r, radius: 12, OvStyle.card)
        canvas.strokeRoundedRect(r.inset(0.5), radius: 11.5, OvStyle.edge, width: 1)
    }

    public override func hitTest(_ point: Point) -> View? {
        guard !isHidden, cardRect.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.escape { onMain { model.aiDJPanel.isOpen = false }; return true }
        return false
    }
}
