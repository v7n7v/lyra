import Foundation
import LyraCore

extension StudioViewModel {
    /// A new install: the AI DJ starts with settings that suit most people, and the tour is offered once. Someone who
    /// already used Lyra keeps every setting and is never interrupted.
    func welcomeIfNew() {
        guard !settings.interfaceModeChosen else { return }
        // Through the AI DJ's own path, so the running controller picks the settings up too.
        updateAutopilotSettings { InterfaceModePresentation.applyLiteDefaults(to: &$0) }
        updateSettings {
            InterfaceModePresentation.applyFirstLaunchChoice(.advanced, to: &$0)
            // Nothing has moved for someone who never saw the old console.
            $0.consoleTipShown = true
            $0.mergeTipShown = true
        }
        TutorialTourOffer.shared.presentIfNeeded()
    }
}
