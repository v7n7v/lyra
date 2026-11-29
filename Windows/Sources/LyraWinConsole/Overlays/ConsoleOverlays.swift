import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// MARK: - Tutorial anchors

/// Where the Learn Lyra spotlight points. A control registers its view for its `TutorialAnchor` (once, when it is
/// built); the overlay asks for the frame when it draws, so anchors follow the controls through any layout change.
/// Several windows are not a concern: one console per process.
@MainActor
public final class TutorialAnchorRegistry {
    private struct Entry { weak var view: View? }
    private var entries: [TutorialAnchor: Entry] = [:]

    public init() {}

    /// Registers (or replaces) the view that `anchor` points at.
    public func register(_ anchor: TutorialAnchor, view: View) { entries[anchor] = Entry(view: view) }

    public func unregister(_ anchor: TutorialAnchor) { entries[anchor] = nil }

    /// The anchor's frame in the coordinates of `root`, or nil when its view is gone, hidden, not in a window or empty.
    public func frame(of anchor: TutorialAnchor, in root: View) -> Rect? {
        guard let v = entries[anchor]?.view, v.window != nil, v.window === root.window else { return nil }
        var cur: View? = v
        while let c = cur { if c.isHidden { return nil }; cur = c.superview }
        guard v.bounds.width > 1, v.bounds.height > 1 else { return nil }
        let o = v.convert(.zero, to: root)
        return Rect(o.x, o.y, v.bounds.width, v.bounds.height)
    }
}

// MARK: - Overlays

/// Settings, the AI DJ setup panel's hooks, Learn Lyra, the first-launch choice and the tour offer: everything that floats
/// over the console. They show and hide themselves from `StudioViewModel` state, so the shell attaches them once.
///
/// Hooks for the shell:
///  - `attach(to:model:)` once, after the regions are added (the overlay layer sizes itself to the root).
///  - `anchors`: register a control's view for its `TutorialAnchor` so a lesson can spotlight it.
///  - `liteConsole(for:)`: the Lite console's content (deck row and Up next strip) to place when `interfaceMode == .lite`.
///  - `liveStrip(for:)`: the AI DJ live strip (36 dp tall), shown above the crate while a run is active.
///  - `handleEscape(model:)`: call from the console's Esc shortcut first; true means an overlay took it.
@MainActor
public enum ConsoleOverlays {
    public static let anchors = TutorialAnchorRegistry()

    public static func attach(to root: View, model: StudioViewModel) {
        let host = ConsoleOverlayHost(model: model)
        root.addSubview(host)
        host.frame = root.bounds
    }

    /// The Lite console's content for `model`. Build it once and keep it; it observes the model itself.
    public static func liteConsole(for model: StudioViewModel) -> LiteConsoleView { LiteConsoleView(model: model) }

    /// The AI DJ live strip for `model`. Build it once; it hides itself while no AI DJ run is active.
    public static func liveStrip(for model: StudioViewModel) -> AIDJLiveStripView { AIDJLiveStripView(model: model) }

    /// Esc, in the order the overlays stack: the first-launch choice picks the full console, the tour offer is declined,
    /// Learn Lyra stops (a demo first) and exits, Settings closes, the AI DJ panel closes. False when none was open.
    @discardableResult
    public static func handleEscape(model: StudioViewModel) -> Bool {
        if model.needsInterfaceModeChoice {
            InterfaceModeChoiceView.choose(.advanced, model: model)
            return true
        }
        if model.tourOffer.isVisible {
            model.tourOffer.decline()
            return true
        }
        if model.tutorial.state != .idle {
            model.tutorial.stopDemo()
            model.tutorial.exit()
            return true
        }
        if model.showSettings {
            model.showSettings = false
            return true
        }
        if model.aiDJPanel.isOpen {
            model.aiDJPanel.isOpen = false
            return true
        }
        return false
    }
}

/// The transparent layer over the whole console that holds the overlays, bottom to top: Settings, Learn Lyra, the system notice, the tour
/// offer, the interface choice. It matches its superview's size every frame (the shell never lays it out) and lets
/// every click through except where an overlay is showing.
final class ConsoleOverlayHost: View {
    let settings: SettingsOverlayView
    let learn: LearnLyraOverlayView
    let tourOffer: TourOfferView
    let notice: SystemNoticeView
    let choice: InterfaceModeChoiceView

    init(model: StudioViewModel) {
        settings = SettingsOverlayView(model: model)
        learn = LearnLyraOverlayView(model: model)
        tourOffer = TourOfferView(model: model)
        notice = SystemNoticeView(model: model)
        choice = InterfaceModeChoiceView(model: model)
        super.init(frame: .zero)
        isHitTestable = false
        for v in [settings, learn, notice, tourOffer, choice] as [View] { addSubview(v) }
    }

    override func layoutSubviews() {
        for v in subviews { v.frame = bounds }
    }

    override func prepare(graphics: Graphics, scale: Double) {
        if let s = superview {
            if frame != s.bounds { frame = s.bounds }
            // Stay on top of anything the shell added after attaching, except the popup layer (menus float above overlays).
            let last = s.subviews.last
            let settled = last === self || (last is PopupLayer && s.subviews.dropLast().last === self)
            if !settled {
                s.addSubview(self)
                for p in s.subviews where p is PopupLayer { s.addSubview(p) }
            }
        }
        layoutIfNeeded()
    }
}
