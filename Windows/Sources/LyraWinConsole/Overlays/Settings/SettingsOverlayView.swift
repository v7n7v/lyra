import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

/// Settings (spec 2.12): a modal card (680 x 560 dp, `panel.card`, radius 14, flat controls) over a dim layer. It shows
/// and hides itself from `model.showSettings` (the header's ⋯ menu, the AI DJ connection line and the shortcut set it).
/// Tabs: General, Audio, AI DJ Mixing, Waveforms, AI DJ, MIDI, About.
final class SettingsOverlayView: View, @unchecked Sendable {
    let model: StudioViewModel
    static let cardSize = Size(680, 560)
    static let tabTitles = ["General", "Audio", "AI DJ Mixing", "Waveforms", "AI DJ", "MIDI", "About"]

    private let titleLabel = Label("Settings", style: OvStyle.ui(16, weight: 600), color: OvStyle.title)
    private let doneButton = OvButton("Done", prominent: true)
    let tabs = OvTabs(items: SettingsOverlayView.tabTitles)
    private let holder = View(frame: .zero)
    private let scroll: OvScroll
    private var tabViews: [Int: any SettingsTab] = [:]
    private(set) var selectedIndex = 0
    private let observer = ModelObserver()
    private var wasShown = false

    var cardRect: Rect {
        let w = min(Self.cardSize.width, max(320, bounds.width - 40))
        let h = min(Self.cardSize.height, max(320, bounds.height - 40))
        return Rect((bounds.width - w) / 2, (bounds.height - h) / 2, w, h)
    }

    init(model: StudioViewModel) {
        self.model = model
        scroll = OvScroll(content: holder)
        super.init(frame: .zero)
        for v in [titleLabel, doneButton, tabs, scroll] as [View] { addSubview(v) }
        onMain { self.build() }
    }

    @MainActor private func build() {
        doneButton.onTap = { [model] in model.showSettings = false }
        tabs.onChange = { [weak self] i in self?.select(i) }
        observer.watch(model)
        observer.watch(model.aiDJMerge)
        observer.onChange = { [weak self] in self?.refresh() }
        isHidden = true
        select(0)
    }

    override var acceptsFirstResponder: Bool { true }

    /// The tab view for `index`, built on first use.
    func tab(_ index: Int) -> any SettingsTab {
        if let t = tabViews[index] { return t }
        let t: any SettingsTab = onMain {
            switch index {
            case 0: return GeneralSettingsTab(model: model)
            case 1: return AudioSettingsTab(model: model)
            case 2: return MixingSettingsTab(model: model)
            case 3: return WaveformSettingsTab(model: model)
            case 4: return AIDJSettingsTab(model: model)
            case 5: return MIDISettingsTab(model: model)
            default: return AboutSettingsTab(model: model)
            }
        }
        tabViews[index] = t
        return t
    }

    func select(_ index: Int) {
        guard Self.tabTitles.indices.contains(index) else { return }
        tabViews[selectedIndex]?.commitPending()
        holder.subviews.forEach { $0.removeFromSuperview() }
        selectedIndex = index
        tabs.selectedIndex = index
        let t = tab(index)
        holder.addSubview(t)
        t.refresh()
        scroll.setOffset(0)
        needsLayout = true
        setNeedsDisplay()
    }

    func refresh() {
        onMain {
            let shown = model.showSettings
            if shown != wasShown {
                wasShown = shown
                isHidden = !shown
                if shown {
                    tabViews[selectedIndex]?.refresh()
                    window?.makeFirstResponder(self)
                } else {
                    for t in tabViews.values { t.commitPending() }
                }
            }
            guard shown else { return }
            tabViews[selectedIndex]?.refresh()
            needsLayout = true
        }
    }

    override func layoutSubviews() {
        let c = cardRect
        titleLabel.frame = Rect(c.x + 18, c.y + 18, 200, 24)
        doneButton.frame = Rect(c.maxX - 18 - 64, c.y + 16, 64, 28)
        tabs.frame = Rect(c.x + 18, c.y + 56, c.width - 36, 28)
        let body = Rect(c.x + 18, c.y + 96, c.width - 36, c.height - 96 - 16)
        scroll.frame = body
        let w = max(0, body.width - 10)
        let t = tab(selectedIndex)
        let h = t.fittingHeight(width: w)
        t.frame = Rect(0, 0, w, h)
        scroll.contentHeight = h
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRect(bounds, Color(0, 0, 0, 0.5))
        let c = cardRect
        // A soft contact shadow: a few widening translucent layers under the card (no blur).
        for i in 1...4 {
            canvas.fillRoundedRect(c.inset(Insets(top: -Double(i) * 2 + 3, left: -Double(i) * 2, bottom: -Double(i) * 3, right: -Double(i) * 2)),
                                   radius: 14 + Double(i) * 2, Color(0, 0, 0, 0.11))
        }
        canvas.fillRoundedRect(c, radius: 14, OvStyle.card)
        canvas.strokeRoundedRect(c.inset(0.5), radius: 13.5, OvStyle.edge, width: 1)
    }

    // A modal layer: it takes every click, so nothing behind the card is reachable.
    override func hitTest(_ point: Point) -> View? {
        guard !isHidden, bounds.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.escape { onMain { model.showSettings = false }; return true }
        return false
    }
}
