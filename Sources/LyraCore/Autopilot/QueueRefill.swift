import Foundation

/// Never-dry queue (M5): the repeat rules and the plain pick for the next few tracks. Since the AI DJ merge the
/// app's continuation (`AIDJContinuationEngine`) does the picking when the queue ends.
///
/// Pure and deterministic: the same inputs always give the same tracks in the same order (the "shuffle" is a
/// keyed sort seeded by the current track's ID, not a random draw), so it is easy to test and a repeated call
/// cannot flip-flop. The app side (`StudioViewModel+QueueRefill`) decides *when* to call it and appends the result.
public enum QueueRefill {
    /// How many tracks one refill adds at most.
    public static let maxAdded = 5
    /// The most recent plays (queue plays and history entries alike) that are never repeated.
    public static let recentPlayCount = 10
    /// Anything played within this window is never repeated either (seconds).
    public static let recentWindowSeconds: TimeInterval = 45 * 60

    /// A history entry mapped to something that can be queued.
    public struct HistoryPlay: Sendable, Equatable {
        public var item: QueueItem
        public var playedAt: Date

        public init(item: QueueItem, playedAt: Date) {
            self.item = item
            self.playedAt = playedAt
        }
    }

    /// Everything a refill decision looks at.
    public struct Context {
        /// The track playing now (nil when nothing is).
        public var current: QueueItem?
        /// Every queue item in set order, played and unplayed.
        public var queueItems: [QueueItem]
        /// IDs of queue items played this session, in play order.
        public var playedIDs: [UUID]
        /// Recent plays from the mix history (any order).
        public var history: [HistoryPlay]
        /// The local library, as queueable items.
        public var library: [QueueItem]
        public var now: Date

        public init(current: QueueItem?, queueItems: [QueueItem], playedIDs: [UUID], history: [HistoryPlay] = [],
                    library: [QueueItem] = [], now: Date = Date()) {
            self.current = current
            self.queueItems = queueItems
            self.playedIDs = playedIDs
            self.history = history
            self.library = library
            self.now = now
        }
    }

    /// Maps a mix-history entry to a queueable play, or nil when its source can't be queued.
    public static func historyPlay(from entry: MixHistoryEntry) -> HistoryPlay? {
        let track = entry.track
        let source: QueueSource
        switch track.source {
        case .localFile(let path):
            guard !path.isEmpty else { return nil }
            source = .local(path: path)
        case .youtubeMusic(let videoID, _):
            guard !videoID.isEmpty else { return nil }
            source = .youtube(videoID: videoID)
        case .stream(let service, let trackID, _):
            guard !trackID.isEmpty else { return nil }
            source = .streaming(service, trackID: trackID)
        case .empty:
            return nil
        }
        let item = QueueItem(source: source, title: track.title, artist: track.artist,
                             durationSeconds: track.duration > 0 ? track.duration : nil,
                             artworkURL: track.artworkURL)
        return HistoryPlay(item: item, playedAt: entry.playedAt)
    }

    /// The songs a refill or the AI DJ's continuation may choose from, split by where they come from.
    public struct Pools: Sendable, Equatable {
        /// This session's plays (queue plays in set order, then history newest first), never repeated.
        public var session: [QueueItem]
        /// The local library, never repeated.
        public var library: [QueueItem]
        /// Stable track identities that are never offered (upcoming, playing now, the last plays).
        public var excluded: Set<String>
    }

    /// Applies the repeat rules to a context. `suggest` and the continuation (`AIDJContinuationEngine`) both choose
    /// from these pools, so "never repeat what just played" means the same thing everywhere.
    public static func pools(_ context: Context) -> Pools {
        // Exclusions, by stable track identity.
        let playedSet = Set(context.playedIDs)
        let byID = Dictionary(context.queueItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var excluded = Set<String>()
        for item in context.queueItems where !playedSet.contains(item.id) { excluded.insert(item.trackID) }
        if let current = context.current { excluded.insert(current.trackID) }
        for id in context.playedIDs.suffix(recentPlayCount) {
            if let item = byID[id] { excluded.insert(item.trackID) }
        }
        let newestFirst = context.history.sorted { $0.playedAt > $1.playedAt }
        var recentHistory = 0
        var recentHistoryIDs = Set<String>()
        for play in newestFirst {
            if recentHistoryIDs.contains(play.item.trackID) { continue }
            if recentHistory < recentPlayCount {
                recentHistoryIDs.insert(play.item.trackID)
                recentHistory += 1
            }
        }
        excluded.formUnion(recentHistoryIDs)
        let cutoff = context.now.addingTimeInterval(-recentWindowSeconds)
        for play in context.history where play.playedAt >= cutoff { excluded.insert(play.item.trackID) }

        // Pools: this session first (queue plays in set order, then history newest first), then the library.
        var seen = excluded
        var session: [QueueItem] = []
        for id in context.playedIDs {
            if let item = byID[id], seen.insert(item.trackID).inserted { session.append(item) }
        }
        for play in newestFirst where seen.insert(play.item.trackID).inserted { session.append(play.item) }
        var library: [QueueItem] = []
        for item in context.library where seen.insert(item.trackID).inserted { library.append(item) }
        return Pools(session: session, library: library, excluded: excluded)
    }

    /// Picks up to `limit` tracks to append after the current one.
    ///
    /// Rules:
    /// - never anything already upcoming (unplayed in the queue) or playing now;
    /// - never among the last `recentPlayCount` played (queue plays and history) or played in the last 45 minutes;
    /// - prefer this session's played queue items and history, then the local library;
    /// - the picks are ordered with `SetPlanner.smartOrder` relative to the current track when any analysis
    ///   exists, else by a deterministic shuffle seeded by the current track's ID.
    ///
    /// The app no longer calls this: the AI DJ's continuation replaced the never-dry refill. It stays as the pure,
    /// tested rule set the continuation's pools are built on, and as the plain pick.
    ///
    /// - Parameters:
    ///   - analysis: cached analysis for an item, when known.
    ///   - isPlayable: last-moment filter (file still exists, ID valid); candidates it rejects are skipped.
    /// - Returns: new items with fresh IDs, never pinned, at most `limit`.
    public static func suggest(
        _ context: Context,
        limit: Int = maxAdded,
        arc: EnergyArc = .steady,
        analysis: (QueueItem) -> TrackAnalysis? = { _ in nil },
        isPlayable: (QueueItem) -> Bool = { _ in true }
    ) -> [QueueItem] {
        let limit = max(0, limit)
        guard limit > 0 else { return [] }

        let pools = pools(context)
        let (session, library) = (pools.session, pools.library)
        let seed = context.current?.trackID ?? ""
        var picks: [QueueItem] = []
        for pool in [shuffled(session, seed: seed), shuffled(library, seed: seed)] {
            for item in pool {
                if picks.count >= limit { break }
                if isPlayable(item) { picks.append(item) }
            }
        }
        guard !picks.isEmpty else { return [] }

        // Fresh IDs: the same track may already sit (played) in the queue under its old ID.
        let fresh = picks.map { item -> QueueItem in
            QueueItem(source: item.source, title: item.title, artist: item.artist,
                      durationSeconds: item.durationSeconds, artworkURL: item.artworkURL, pinned: false)
        }
        return order(fresh, current: context.current, arc: arc, analysis: analysis)
    }

    // MARK: - Ordering

    /// Smart-orders `items` relative to `current` when any analysis is known; otherwise keeps their (shuffled) order.
    static func order(_ items: [QueueItem], current: QueueItem?, arc: EnergyArc,
                      analysis: (QueueItem) -> TrackAnalysis?) -> [QueueItem] {
        guard items.count > 1 else { return items }
        let currentAnalysis = current.flatMap(analysis)
        let analyses = items.map(analysis)
        guard currentAnalysis != nil || analyses.contains(where: { $0 != nil }) else { return items }

        var tracks: [PlannerTrack] = []
        var startID: PlannerTrack.ID?
        if let current {
            let id = "current|" + current.id.uuidString
            startID = id
            tracks.append(PlannerTrack(id: id, title: current.title, artist: current.artist,
                                       durationSeconds: current.durationSeconds ?? currentAnalysis?.durationSeconds ?? 0,
                                       analysis: currentAnalysis))
        }
        for (item, found) in zip(items, analyses) {
            tracks.append(PlannerTrack(id: item.id.uuidString, title: item.title, artist: item.artist,
                                       durationSeconds: item.durationSeconds ?? found?.durationSeconds ?? 0,
                                       analysis: found))
        }
        let ordered = SetPlanner.smartOrder(tracks: tracks, arc: arc, start: startID, timeBudget: 0.05)
        let byID = Dictionary(items.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let result = ordered.compactMap { byID[$0.id] }
        // Never lose or duplicate a pick, whatever the planner did.
        guard result.count == items.count, Set(result.map(\.id)).count == items.count else { return items }
        return result
    }

    // MARK: - Deterministic shuffle

    /// Sorts by a hash of `seed|trackID`: the same set of tracks and seed always give the same order, whatever
    /// order the tracks arrive in. (Swift's `hashValue` is randomized per process, so FNV-1a is used.)
    static func shuffled(_ items: [QueueItem], seed: String) -> [QueueItem] {
        items.map { ($0, fnv1a(seed + "|" + $0.trackID)) }
            .sorted { lhs, rhs in
                lhs.1 != rhs.1 ? lhs.1 < rhs.1 : lhs.0.trackID < rhs.0.trackID
            }
            .map(\.0)
    }

    public static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
