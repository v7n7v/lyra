import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: E1 (wave 1). The view-model side of the merged AI DJ: one session behind the mixer key and
// the header key, the setup projection, "When the queue ends", the continuation (replacing
// StudioViewModel+QueueRefill.swift's refill) and the key status.
// FROZEN (consumed by U1, U2, U5, L1): `AIDJMergeState`, `aiDJSetup`, `updateAIDJSetup(_:)`, `isAIDJOn`,
// `setAIDJ(on:)`, `toggleAIDJ()`, `skipAIDJ()`, `aiDJKeyStatus`, `aiDJSetupDidChange`.
// Scaffold placeholders forward to today's Autopilot and settings, so nothing changes until E1 builds it.

/// AI DJ merge bookkeeping (E1 adds members here, never in StudioViewModel.swift).
@MainActor
public final class AIDJMergeState: ObservableObject {
    /// The genre the continuation inferred last (shown in the notes and Up next).
    @Published public internal(set) var lastGenreGuess: AIDJGenreGuess = .unknown

    public init() {}
}

extension StudioViewModel {
    /// The AI DJ setup (What to play, Mixing, When the queue ends), read from the stored settings.
    public var aiDJSetup: AIDJSetup { AIDJSetup(settings: settings) }

    /// Edits the setup and stores it (the Autopilot settings move with it, so the hands use it at once).
    public func updateAIDJSetup(_ mutate: (inout AIDJSetup) -> Void) {
        var setup = aiDJSetup
        mutate(&setup)
        guard setup != aiDJSetup else { return }
        let updated = setup.applied(to: settings)
        updateAutopilotSettings { $0 = updated.autopilot }
        if updated.aiDJ != settings.aiDJ { updateSettings { $0.aiDJ = updated.aiDJ } }
    }

    /// The AI DJ is on (the mixer key and the header key show the same state).
    /// Placeholder: the Autopilot is on or an AI DJ set is running.
    public var isAIDJOn: Bool { autopilotIsEnabled || aiDJSetIsRunning }

    /// Turns the AI DJ on or off. Placeholder: the Autopilot (on) / the Autopilot and any set (off).
    public func setAIDJ(on: Bool) {
        guard on != isAIDJOn else { return }
        if on {
            if !autopilotIsEnabled { toggleAutopilot() }
        } else {
            if aiDJSetIsRunning { stopAIDJ() }
            if autopilotIsEnabled { toggleAutopilot() }
        }
    }

    /// The AI DJ key.
    public func toggleAIDJ() { setAIDJ(on: !isAIDJOn) }

    /// Skip: the next transition at the next phrase.
    public func skipAIDJ() { skipAutopilot() }

    /// What the AI DJ key shows ("Ethiopian · mix in 1:25 · echo out"). Placeholder: the Autopilot phase.
    public var aiDJKeyStatus: AIDJKeyStatus {
        AIDJKeyStatus.make(isOn: isAIDJOn, phase: autopilot.phase, providerAnswers: aiDJConnection.isReady)
    }

    /// Publishes whenever the setup could have changed (settings changes), for views that show it.
    public var aiDJSetupDidChange: AnyPublisher<AIDJSetup, Never> {
        $settings.map { AIDJSetup(settings: $0) }.removeDuplicates().eraseToAnyPublisher()
    }
}
