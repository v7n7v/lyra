import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// The one place the shell touches the overlays' hooks (`ConsoleOverlays.liteConsole(for:)`, `.liveStrip(for:)`,
/// `.handleEscape(model:)`, `.anchors.register(_:view:)`, `AIDJPanelView.preferredHeight`).
@MainActor
enum OverlayAdapter {
    /// The Lite console view for the Lite content area.
    static func liteConsole(for model: StudioViewModel) -> View {
        ConsoleOverlays.liteConsole(for: model)
    }

    /// The 36 dp AI DJ live strip the shell places per `ConsoleLayoutPlan.aiDJStrip` (it hides itself while no run is active).
    static func liveStrip(for model: StudioViewModel) -> AIDJLiveStripView {
        ConsoleOverlays.liveStrip(for: model)
    }

    /// Esc goes to the overlays first (Learn Lyra, the setup panel). True when it was used.
    static func handleEscape(model: StudioViewModel) -> Bool {
        ConsoleOverlays.handleEscape(model: model)
    }

    /// Registers a control Learn Lyra can spotlight. Anchors Learn Lyra has no lesson for are ignored.
    static func register(_ anchor: ConsoleAnchor, view: View) {
        guard let mapped = tutorialAnchor(for: anchor) else { return }
        ConsoleOverlays.anchors.register(mapped, view: view)
    }

    /// `ConsoleAnchor` -> `TutorialAnchor`. No `TutorialAnchor` exists for `.headerCast` and `.deckProgress` (nil).
    static func tutorialAnchor(for anchor: ConsoleAnchor) -> TutorialAnchor? {
        switch anchor {
        case .headerAIDJKey: return .aiDJHeaderKey
        case .headerStrip: return .headerStatusStrip
        case .headerMaster: return .masterVolume
        case .headerRecord: return .recordButton
        case .headerCast: return nil
        case .headerMenu: return .headerMenu
        case .mixerAIDJKey: return .aiDJKey
        case .mixerCrossfader: return .crossfader
        case .deckCard(let d): return .deckCard(d)
        case .deckPlatter(let d): return .deckPlatter(d)
        case .deckPlay(let d): return .deckPlay(d)
        case .deckSync(let d): return .deckSync(d)
        case .deckPitch(let d): return .deckPitch(d)
        case .deckBPM(let d): return .deckBPM(d)
        case .deckHotCues(let d): return .deckHotCues(d)
        case .deckEffectKey(let d): return .deckEffectKey(d)
        case .deckFX(let d): return .deckFX(d)
        case .xyPad: return .xyPad
        case .deckProgress: return nil
        }
    }

    /// What the AI DJ setup card needs tall (`AIDJPanelView.preferredHeight`); nil before its first layout.
    static func panelHeight(_ panel: AIDJPanelView) -> Double? {
        panel.preferredHeight > 0 ? panel.preferredHeight : nil
    }
}

/// Holds the live strip: the shell shows, hides and sizes this host per the layout plan, while the strip inside keeps
/// hiding itself whenever no AI DJ run is active.
public final class LiveStripHost: View {
    public let strip: AIDJLiveStripView
    public init(strip: AIDJLiveStripView) {
        self.strip = strip
        super.init(frame: .zero)
        addSubview(strip)
    }
    public override func layoutSubviews() { strip.frame = bounds }
}
