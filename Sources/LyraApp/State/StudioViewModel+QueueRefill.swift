import Foundation
import ObjectiveC
import LyraCore
import LyraDSP

// M5 / overhaul E1: the queue automation that runs on the 2 Hz autopilot tick. The never-dry refill that used to live
// here is replaced by the AI DJ session's continuation (`AIDJContinuationEngine`, LyraCore): when the queue runs dry
// the session picks songs similar to what was playing. What stays here is the dead-air guard, the live-loudness
// trim and the key status.

/// Small in-memory bookkeeping for the queue/silence/loudness automation that runs on the 2 Hz autopilot
/// tick. Hangs off the view model (an extension cannot add stored properties); never persisted.
@MainActor
final class QueueAutomationState {
    /// The played count at which the "queue has ended" notice (setting off) was last shown.
    var lastEndedNoticePlayedCount: Int?
    /// Dead-air guard (M6).
    var deadAir = DeadAirGuard()
    /// Live loudness bookkeeping per deck (M6).
    var loudness: [DeckID: LiveLoudnessDeckState] = [:]
    /// The autopilot's analysis provider (the controller holds it weakly, so it lives here).
    var silenceTrimProvider: SilenceTrimAnalysisProvider?
}

private nonisolated(unsafe) var queueAutomationKey: UInt8 = 0

extension StudioViewModel {
    var queueAutomation: QueueAutomationState {
        if let existing = objc_getAssociatedObject(self, &queueAutomationKey) as? QueueAutomationState {
            return existing
        }
        let created = QueueAutomationState()
        objc_setAssociatedObject(self, &queueAutomationKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// Status shown when the queue ended and the AI DJ was told to stop (or has nothing similar to add).
    static let queueEndedMessage = "The queue has ended: add songs, or choose Keep going under When the queue ends"

    /// One 2 Hz step of the dead-air, loudness and key-status automation (called from the autopilot refresh loop).
    /// The queue itself is no longer topped up here: the AI DJ session's continuation does that when the queue runs dry.
    func runQueueAutomationTick() {
        guard autopilotReadoutPreview == nil else { return }
        noteQueueEndedWithoutSession()
        deadAirTick()
        liveLoudnessTick()
        refreshAIDJKeyStatus()
    }

    /// With the Autopilot on but no AI DJ session (a set finished under "stop"), say once that the queue has ended.
    private func noteQueueEndedWithoutSession() {
        guard autopilotIsEnabled, !aiDJState.setIsRunning, !autopilot.settings.continueWhenQueueEnds else { return }
        let state = queueAutomation
        let playedCount = queue.playedIDs.count
        guard queue.upcoming.isEmpty, playedCount > 0, state.lastEndedNoticePlayedCount != playedCount else { return }
        state.lastEndedNoticePlayedCount = playedCount
        statusMessage = Self.queueEndedMessage
    }
}
