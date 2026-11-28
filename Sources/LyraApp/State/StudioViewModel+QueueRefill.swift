import Foundation
import ObjectiveC
import LyraCore
import LyraDSP

// M5: the never-dry queue. While Autopilot is on and "Keep playing when the queue ends" is on, the queue is
// topped up from this session's plays, the mix history and the local library whenever fewer than two tracks
// are left. The pure choice lives in `QueueRefill` (LyraCore); this file decides when to call it.

/// Small in-memory bookkeeping for the queue/silence/loudness automation that runs on the 2 Hz autopilot
/// tick. Hangs off the view model (an extension cannot add stored properties); never persisted.
@MainActor
final class QueueAutomationState {
    /// The played count at the last refill attempt: at most one attempt per change of it (loop guard).
    var lastRefillPlayedCount: Int?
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

    /// Status shown when the queue ran dry and nothing could (or may) be added.
    static let queueEndedMessage = "The queue has ended: add songs or turn on Keep playing"

    /// One 2 Hz step of the queue, silence and loudness automation (called from the autopilot refresh loop).
    func runQueueAutomationTick() {
        guard autopilotReadoutPreview == nil else { return }
        refillQueueIfNeeded()
        deadAirTick()
        liveLoudnessTick()
    }

    /// Tops the queue up when it is about to run out. See `QueueRefill` for the rules.
    ///
    /// Never with Autopilot off. At most once per change of the played count, so an empty result (or the user
    /// removing what was added) cannot make this loop. Needs a track playing on exactly one deck: it keeps a
    /// running set going, it does not start music by itself.
    func refillQueueIfNeeded() {
        guard autopilotIsEnabled else { return }
        guard !aiDJSetIsRunning else { return }   // an AI DJ set tops up its own queue (M8)
        let state = queueAutomation
        let playedCount = queue.playedIDs.count
        let upcomingCount = queue.upcoming.count
        guard upcomingCount < 2 else { return }

        guard autopilot.settings.continueWhenQueueEnds else {
            // Keep playing is off: say so once when the queue is really empty.
            if upcomingCount == 0, playedCount > 0, state.lastEndedNoticePlayedCount != playedCount {
                state.lastEndedNoticePlayedCount = playedCount
                statusMessage = Self.queueEndedMessage
            }
            return
        }
        guard state.lastRefillPlayedCount != playedCount else { return }

        let playing = DeckID.allCases.filter { isPlaying($0) }
        guard playing.count == 1, let deck = playing.first else { return }   // none: idle; two: mixing by hand or a transition
        let current = loadedItem(deck)

        let room = max(0, QueueIntake.maxQueueSize - queue.items.count)
        guard room > 0 else { return }

        // Never the Learn Lyra sample songs: they are for lessons, not for a set.
        let library = localLibraryFiles.filter { TutorialSampleLibrary.sample(forFileURL: $0) == nil }.map { url -> QueueItem in
            let parts = QueueIntake.filenameParts(url)
            return QueueItem(source: .local(path: url.path), title: parts.title, artist: parts.artist)
        }
        let context = QueueRefill.Context(
            current: current,
            queueItems: queue.items,
            playedIDs: queue.playedIDs,
            history: history.filter { !TutorialSampleLibrary.isSample(title: $0.track.title, artist: $0.track.artist) }
                .compactMap(QueueRefill.historyPlay(from:)),
            library: library
        )
        let service = analysisService
        let picks = QueueRefill.suggest(
            context,
            limit: min(QueueRefill.maxAdded, room),
            arc: autopilot.settings.arc,
            analysis: { service.cachedAnalysis(for: $0) },
            isPlayable: { Self.isPlayableForRefill($0) }
        )

        state.lastRefillPlayedCount = playedCount
        let added = queue.appendAutoAdded(picks)
        if added.isEmpty {
            statusMessage = Self.queueEndedMessage
        } else {
            statusMessage = "Keep playing: added \(added.count) track\(added.count == 1 ? "" : "s") to the queue"
        }
    }

    /// A refill candidate must still be loadable: the file exists, or the streaming ID is well formed.
    private static func isPlayableForRefill(_ item: QueueItem) -> Bool {
        switch item.source {
        case .local(let path): return FileManager.default.isReadableFile(atPath: path)
        case .youtube(let videoID): return isValidYouTubeVideoID(videoID)
        case .stream(let service, let trackID): return service.isValidTrackID(trackID)
        }
    }
}
