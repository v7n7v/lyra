import Foundation
import LyraWinUI
import LyraWinAppModel

/// The one place the shell touches the overlays agent's hooks (`ConsoleOverlays.liteConsole(for:)`, `.liveStrip(for:)`,
/// `.handleEscape(model:)`, `.anchors.register(_:view:)`, `AIDJPanelView.preferredHeight`). Those symbols are not on
/// this branch yet, so each member below is a safe stand-in. At merge time replace the body of each member with the
/// line in its comment; nothing else in the shell changes.
@MainActor
enum OverlayAdapter {
    /// The Lite console view for the Lite content area (nil: the host stays empty).
    static func liteConsole(for model: StudioViewModel) -> View? {
        // return ConsoleOverlays.liteConsole(for: model)
        nil
    }

    /// The 36 dp AI DJ live strip the shell places per `ConsoleLayoutPlan.aiDJStrip` (nil: keep the placeholder view).
    static func liveStrip(for model: StudioViewModel) -> View? {
        // return ConsoleOverlays.liveStrip(for: model)
        nil
    }

    /// Esc goes to the overlays first (Learn Lyra, the setup panel). True when it was used.
    static func handleEscape(model: StudioViewModel) -> Bool {
        // return ConsoleOverlays.handleEscape(model: model)
        false
    }

    /// Registers a control Learn Lyra can spotlight (`TutorialAnchor` name as given by the overlays agent).
    static func register(_ anchor: ConsoleAnchor, view: View) {
        // ConsoleOverlays.anchors.register(TutorialAnchor(anchor), view: view)   // map ConsoleAnchor -> TutorialAnchor here
    }

    /// The AI DJ panel card's height for the frame the shell gives it (`AIDJPanelView.preferredHeight`).
    static func panelHeight(_ panel: AIDJPanelView) -> Double? {
        // return panel.preferredHeight
        nil
    }
}
