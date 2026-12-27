import Foundation
import LyraCore
import LyraDSP

extension StudioViewModel {
    // MARK: The AI DJ key

    /// What the AI DJ key shows: its status, explained by the stored setup while the AI DJ is off. Views that show it observe `aiDJMerge` (the status store) next to the view model.
    var aiDJKeyDisplay: AIDJKeyDisplay {
        let status: AIDJKeyStatus
        if let preview = autopilotReadoutPreview {
            // The development preview (LYRA_AUTOPILOT_PREVIEW) fills the key like a running AI DJ.
            status = AIDJKeyStatus.make(isOn: preview.enabled, phase: preview.phase, providerAnswers: true,
                                        session: .playing, genre: nil, planSummary: preview.summary)
        } else if aiDJMerge.keyStatus.isOn == isAIDJOn {
            status = aiDJMerge.keyStatus
        } else {
            // The 2 Hz refresh has not caught up with an on / off made by another route (the menu, ⇧⌘A): ask directly.
            status = aiDJKeyStatus
        }
        return AIDJKeyDisplay.make(status: status, setup: aiDJSetup, mixNowReady: mixNowAvailable)
    }

    /// The color of the AI DJ's key while it works. Views that show it observe `aiDJMerge`.
    var aiDJLight: AIDJKeyDisplay.Tone {
        if let preview = autopilotReadoutPreview {
            return preview.enabled ? ConsoleWords.aiDJLight(phase: preview.phase, session: .playing) : .off
        }
        guard aiDJKeyDisplay.isOn else { return .off }
        // On, but the 2 Hz refresh has not caught up: it has just been started.
        return aiDJMerge.light == .off ? .green : aiDJMerge.light
    }

    /// What the running AI DJ does now, in one plain line. Views that show it observe `aiDJMerge`.
    var aiDJNow: String {
        if let preview = autopilotReadoutPreview {
            return ConsoleWords.aiDJLine(phase: preview.phase, session: .playing, next: preview.nextDeck.flatMap { deckState($0).track?.title })
        }
        return aiDJMerge.line.isEmpty ? "Starting" : aiDJMerge.line
    }
}
