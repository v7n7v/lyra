import Foundation
import LyraCore

// M2: Lite and Advanced interface modes. One engine and one Autopilot: the mode only changes what is
// on screen (and, once at first launch, the Autopilot defaults). Switching never touches playback.

extension StudioViewModel {
    /// The console currently shown.
    public var interfaceMode: InterfaceMode { settings.interfaceMode }

    /// True only on a fresh install, until the first-launch choice is made.
    public var needsInterfaceModeChoice: Bool { !settings.interfaceModeChosen }

    /// Whether a keyboard shortcut or menu command may run in the current mode. Lite disables actions
    /// that have no visible control there (FX, stunts, hot cues, CUE, XY), so a stray key can't trigger
    /// something invisible.
    public func isActionAllowed(_ action: ConsoleAction) -> Bool {
        InterfaceModePresentation.isAllowed(action, in: settings.interfaceMode)
    }

    /// Switches the console and remembers it. Never changes playback or any other setting.
    public func setInterfaceMode(_ mode: InterfaceMode) {
        guard settings.interfaceMode != mode || !settings.interfaceModeChosen else { return }
        updateSettings { InterfaceModePresentation.applyModeSwitch(mode, to: &$0) }
        tutorialNoteModeChanged()
    }

    /// The first-launch choice. Picking Lite also applies the Lite Autopilot defaults (style Auto,
    /// keep playing when the queue ends, skip silence); later switches leave every other setting alone.
    public func chooseInterfaceModeAtFirstLaunch(_ mode: InterfaceMode) {
        guard needsInterfaceModeChoice else {
            setInterfaceMode(mode)
            return
        }
        if mode == .lite {
            // Through the Autopilot path so the running controller picks the defaults up too.
            updateAutopilotSettings { InterfaceModePresentation.applyLiteDefaults(to: &$0) }
        }
        updateSettings { InterfaceModePresentation.applyFirstLaunchChoice(mode, to: &$0) }
    }
}
