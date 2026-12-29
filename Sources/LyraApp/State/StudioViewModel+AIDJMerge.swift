import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: E1 (wave 1). The view-model side of the merged AI DJ: one session behind the mixer key and
// the header key, the setup projection, "When the queue ends", the continuation (inside the session, replacing the
// old never-dry refill) and the key status.
// FROZEN (consumed by U1, U2, U5, L1): `AIDJMergeState`, `aiDJSetup`, `updateAIDJSetup(_:)`, `isAIDJOn`,
// `setAIDJ(on:)`, `toggleAIDJ()`, `skipAIDJ()`, `aiDJKeyStatus`, `aiDJSetupDidChange`.
//
// The AI DJ and the Autopilot are one switch: turning the Autopilot on by any route (the AUTO key, the menu, Lite
// mode) starts the session, turning it off ends it (`autopilotEnabledChanged`), so a key that shows the AI DJ and a
// key that shows AUTO can never disagree.

/// AI DJ merge bookkeeping (E1 adds members here, never in StudioViewModel.swift). Views observe this store itself
/// (it is a separate `ObservableObject`): it publishes the key status once a second at most.
@MainActor
public final class AIDJMergeState: ObservableObject {
    /// The genre the continuation inferred last (shown in the notes and Up next).
    @Published public internal(set) var lastGenreGuess: AIDJGenreGuess = .unknown
    /// What the key shows right now (refreshed at 2 Hz, published only when it changes).
    @Published public internal(set) var keyStatus: AIDJKeyStatus = .off
    /// What the AI DJ does now, for the top line (refreshed with the key).
    @Published public internal(set) var line = ""
    /// The key's color, refreshed with the line.
    @Published public internal(set) var light: AIDJKeyDisplay.Tone = .off
    /// A mix is on its way, so there is nothing to skip. Refreshed with the line.
    @Published public internal(set) var isMixing = false
    /// The running session's source (nil while off).
    @Published public internal(set) var sessionSource: AIDJSourceKind?

    public init() {}
}

extension StudioViewModel {
    /// The AI DJ setup (What to play, Mixing, When the queue ends), read from the stored settings.
    public var aiDJSetup: AIDJSetup { AIDJSetup(settings: settings) }

    /// Edits the setup and stores it (the Autopilot settings move with it, so the hands use it at once). Changing
    /// "What to play" while the AI DJ runs restarts the session on the new source (the music keeps playing).
    public func updateAIDJSetup(_ mutate: (inout AIDJSetup) -> Void) {
        var setup = aiDJSetup
        mutate(&setup)
        guard setup != aiDJSetup else { return }
        let before = aiDJSetup
        let updated = setup.applied(to: settings)
        updateAutopilotSettings { $0 = updated.autopilot }
        if updated.aiDJ != settings.aiDJ { updateSettings { $0.aiDJ = updated.aiDJ } }
        if before.whenQueueEnds != setup.whenQueueEnds { pushQueueEndBehaviorToSession(setup.whenQueueEnds == .keepGoing) }
        guard before.source != setup.source, isAIDJOn else { return }
        let state = aiDJState
        guard state.setIsRunning, aiDJSession.isActive else { return }
        // The source changed under a running session: hand over to the new one (the Autopilot stays on).
        state.transitioning = true
        aiDJSession.stop()
        state.transitioning = false
        switch setup.source {
        case .yourQueue: startQueueAIDJ()
        case .pickForMe: startAIDJ(setup.request)
        }
    }

    /// The AI DJ is on (the mixer key and the header key show the same state): a session runs, or the Autopilot does.
    public var isAIDJOn: Bool { autopilotIsEnabled || aiDJState.setIsRunning }

    /// Turns the AI DJ on (from the stored setup) or off.
    public func setAIDJ(on: Bool) {
        guard on != isAIDJOn else { return }
        if on { startAIDJFromSetup() } else { stopAIDJ() }
    }

    /// The AI DJ key.
    public func toggleAIDJ() { setAIDJ(on: !isAIDJOn) }

    /// Skip: the next transition at the next phrase.
    public func skipAIDJ() { skipAutopilot() }

    /// What the AI DJ key shows ("Ethiopian · mix in 1:25 · echo out").
    public var aiDJKeyStatus: AIDJKeyStatus {
        let state = aiDJState
        let session = state.setIsRunning ? state.session : nil
        let genre: AIDJGenre?
        if let session {
            genre = session.isQueueDriven ? session.continuationGenre.genre : session.request?.genre
        } else {
            genre = nil
        }
        return AIDJKeyStatus.make(isOn: isAIDJOn, phase: autopilot.phase, providerAnswers: aiDJConnection.isReady,
                                  session: session?.phase ?? .playing, genre: genre,
                                  planSummary: autopilot.planSummary)
    }

    /// Publishes the key status through the store when it changed (called from the 2 Hz tick and after every start
    /// or stop). Views observe `aiDJMerge`, never the Autopilot's 10 Hz phase.
    func refreshAIDJKeyStatus() {
        let status = aiDJKeyStatus
        if aiDJMerge.keyStatus != status { aiDJMerge.keyStatus = status }
        let state = aiDJState
        let session = state.setIsRunning ? state.session?.phase ?? .playing : .playing
        let line = status.isOn ? ConsoleWords.aiDJLine(phase: autopilot.phase, session: session, next: autopilot.nextItem?.title) : ""
        if aiDJMerge.line != line { aiDJMerge.line = line }
        let light = status.isOn ? ConsoleWords.aiDJLight(phase: autopilot.phase, session: session) : .off
        if aiDJMerge.light != light { aiDJMerge.light = light }
        let isMixing = if case .transitioning = autopilot.phase { status.isOn } else { false }
        if aiDJMerge.isMixing != isMixing { aiDJMerge.isMixing = isMixing }
    }

    /// Publishes whenever the setup could have changed (settings changes), for views that show it.
    public var aiDJSetupDidChange: AnyPublisher<AIDJSetup, Never> {
        $settings.map { AIDJSetup(settings: $0) }.removeDuplicates().eraseToAnyPublisher()
    }
}
