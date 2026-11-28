import Foundation
#if canImport(Combine)
import Combine
#endif

/// The set list: an ordered queue of tracks the autopilot (or the user) plays through.
///
/// `items` holds every entry in set order, including ones already played this session
/// (they stay visible, dimmed, so the set reads like a log). `upcoming` is the unplayed tail
/// the autopilot works through. Smart Order only ever permutes the unplayed slots, so played
/// items and pinned items never move.
@MainActor
public final class QueueModel: ObservableObject {
    /// All items in set order, including ones already played this session.
    @Published public private(set) var items: [QueueItem] = []
    /// IDs of items played this session, in play order.
    @Published public private(set) var playedIDs: [UUID] = []
    /// Items the never-dry queue (M5) added on its own. In memory only (not persisted); the panel tags them "Auto".
    /// Deliberately not `@Published`: it only changes together with `items`, which already refreshes observers.
    public private(set) var autoAddedIDs: Set<UUID> = []

    private let storageURL: URL?
    private var playedSet: Set<UUID> = []
    private var saveTask: Task<Void, Never>?
    private var isLoading = false

    /// Debounce between a mutation and the disk write.
    nonisolated static let saveDelay: Duration = .milliseconds(500)
    /// Serializes disk writes so an older snapshot can never overwrite a newer one.
    nonisolated private static let ioQueue = DispatchQueue(label: "app.lyra.queue.io", qos: .utility)

    /// `storageURL`: where the queue persists (nil = in memory only, used by tests).
    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        if let storageURL { load(from: storageURL) }
    }

    // MARK: - Queries

    /// Items not yet played, in set order.
    public var upcoming: [QueueItem] { items.filter { !playedSet.contains($0.id) } }

    public func isPlayed(_ id: UUID) -> Bool { playedSet.contains(id) }

    public func isAutoAdded(_ id: UUID) -> Bool { autoAddedIDs.contains(id) }

    public func item(withID id: UUID) -> QueueItem? { items.first { $0.id == id } }

    /// True when an unplayed item with this stable track identity is already queued.
    public func isUpcoming(trackID: String) -> Bool {
        items.contains { $0.trackID == trackID && !playedSet.contains($0.id) }
    }

    /// First unplayed item after `id` in set order (or the first unplayed item when `id` is nil).
    /// An `id` that is no longer in the queue (e.g. the playing item was removed) behaves like nil.
    public func nextItem(after id: UUID?) -> QueueItem? {
        var start = 0
        if let id, let index = items.firstIndex(where: { $0.id == id }) { start = index + 1 }
        guard start < items.count else { return nil }
        return items[start...].first { !playedSet.contains($0.id) }
    }

    // MARK: - Editing

    public func append(_ newItems: [QueueItem]) {
        insert(newItems, at: items.count)
    }

    /// Appends items chosen by the never-dry queue and remembers them as auto-added.
    /// Returns the items actually added (those whose ID was not already queued).
    @discardableResult
    public func appendAutoAdded(_ newItems: [QueueItem]) -> [QueueItem] {
        var seen = Set(items.map(\.id))
        let fresh = newItems.filter { seen.insert($0.id).inserted }
        guard !fresh.isEmpty else { return [] }
        autoAddedIDs.formUnion(fresh.map(\.id))   // before `items` changes, so observers see the tag
        insert(fresh, at: items.count)
        return fresh
    }

    /// Inserts items chosen automatically (an AI DJ set) at `index` and remembers them as auto-added.
    /// Returns the items actually added.
    @discardableResult
    public func insertAutoAdded(_ newItems: [QueueItem], at index: Int) -> [QueueItem] {
        var seen = Set(items.map(\.id))
        let fresh = newItems.filter { seen.insert($0.id).inserted }
        guard !fresh.isEmpty else { return [] }
        autoAddedIDs.formUnion(fresh.map(\.id))
        insert(fresh, at: index)
        return fresh
    }

    /// Index where songs go to play next: after the last upcoming item in `after` (if any), else before the
    /// first upcoming item (so they play before anything else still waiting).
    public func playNextIndex(after ids: Set<UUID>) -> Int {
        if let last = items.lastIndex(where: { ids.contains($0.id) && !playedSet.contains($0.id) }) { return last + 1 }
        if let first = items.firstIndex(where: { !playedSet.contains($0.id) }) { return first }
        return items.count
    }

    /// Inserts at `index` (clamped to the valid range). Items whose ID is already queued are ignored.
    public func insert(_ newItems: [QueueItem], at index: Int) {
        var known = Set(items.map(\.id))
        var fresh: [QueueItem] = []
        fresh.reserveCapacity(newItems.count)
        for item in newItems where known.insert(item.id).inserted { fresh.append(item) }
        guard !fresh.isEmpty else { return }
        items.insert(contentsOf: fresh, at: min(max(0, index), items.count))
        scheduleSave()
    }

    /// Same semantics as SwiftUI's `onMove`: `destination` is an index in the array before removal.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let valid = source.filter { $0 >= 0 && $0 < items.count }
        guard !valid.isEmpty else { return }
        let destination = min(max(0, destination), items.count)
        let moving = valid.sorted().map { items[$0] }
        let shift = valid.filter { $0 < destination }.count
        for index in valid.sorted(by: >) { items.remove(at: index) }
        items.insert(contentsOf: moving, at: destination - shift)
        scheduleSave()
    }

    public func remove(ids: Set<UUID>) {
        guard !ids.isEmpty, items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        playedIDs.removeAll { ids.contains($0) }
        playedSet.subtract(ids)
        autoAddedIDs.subtract(ids)
        scheduleSave()
    }

    public func clear() {
        guard !items.isEmpty || !playedIDs.isEmpty else { return }
        items = []
        playedIDs = []
        playedSet = []
        autoAddedIDs = []
        scheduleSave()
    }

    public func setPinned(_ id: UUID, _ pinned: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].pinned != pinned else { return }
        items[index].pinned = pinned
        scheduleSave()
    }

    public func markPlayed(_ id: UUID) {
        guard items.contains(where: { $0.id == id }), playedSet.insert(id).inserted else { return }
        playedIDs.append(id)
        scheduleSave()
    }

    /// Removes every played item from the queue.
    public func removePlayed() {
        remove(ids: playedSet)
    }

    /// Marks everything as unplayed again (replay the set from the top).
    public func resetPlayed() {
        guard !playedIDs.isEmpty else { return }
        playedIDs = []
        playedSet = []
        scheduleSave()
    }

    // MARK: - Smart Order

    /// Reorders the upcoming (unplayed) items with `SetPlanner.smartOrder`, keeping pinned items in place.
    ///
    /// Played items never move. Pinned items keep their index within the unplayed run. Local items
    /// without cached analysis are analyzed first (sequentially, to keep memory flat); streaming items
    /// use whatever is cached. The planner runs against the queue as it is *after* the analysis awaits,
    /// so edits made while analysis ran are respected and nothing is lost.
    public func smartOrder(using analysis: AutopilotAnalysisProviding, arc: EnergyArc) async {
        var known: [UUID: TrackAnalysis] = [:]
        for item in upcoming {
            if Task.isCancelled { return }
            if let cached = analysis.cachedAnalysis(for: item) {
                known[item.id] = cached
            } else if item.source.isLocal, let fresh = await analysis.analyze(item) {
                known[item.id] = fresh
            }
        }
        if Task.isCancelled { return }

        // Everything below is synchronous: no suspension between reading and writing `items`.
        let slots = items.indices.filter { !playedSet.contains(items[$0].id) }
        guard slots.count > 1 else { return }
        let run = slots.map { items[$0] }
        let tracks = run.map { item -> PlannerTrack in
            let a = known[item.id]
            return PlannerTrack(id: item.id.uuidString, title: item.title, artist: item.artist,
                                durationSeconds: item.durationSeconds ?? a?.durationSeconds ?? 0, analysis: a)
        }
        let pins = Set(run.indices.filter { run[$0].pinned })
        if pins.count >= run.count - 1 { return }   // nothing can move

        let ordered = SetPlanner.smartOrder(tracks: tracks, pins: pins, arc: arc, timeBudget: 0.12)
        guard ordered.count == run.count else { return }
        let byID = Dictionary(uniqueKeysWithValues: run.map { ($0.id.uuidString, $0) })
        let reordered = ordered.compactMap { byID[$0.id] }
        guard reordered.count == run.count, Set(reordered.map(\.id)).count == run.count else { return }
        guard reordered.map(\.id) != run.map(\.id) else { return }

        var next = items
        for (slot, item) in zip(slots, reordered) { next[slot] = item }
        items = next
        scheduleSave()
    }

    // MARK: - Persistence

    /// Writes the queue to disk now (cancels any pending debounced write). Call on app termination.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard let storageURL, !isLoading else { return }
        let data = encodedSnapshot()
        Self.ioQueue.sync { Self.write(data, to: storageURL) }
    }

    private func scheduleSave() {
        guard storageURL != nil, !isLoading else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.writeSnapshot()
        }
    }

    private func writeSnapshot() {
        saveTask = nil
        guard let storageURL else { return }
        let data = encodedSnapshot()
        Self.ioQueue.async { Self.write(data, to: storageURL) }
    }

    private func encodedSnapshot() -> Data? {
        let snapshot = PersistedQueue(version: PersistedQueue.currentVersion, items: items, playedIDs: playedIDs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(snapshot)
    }

    nonisolated private static func write(_ data: Data?, to url: URL) {
        guard let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func load(from url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        guard let decoded = PersistedQueue.decodeTolerantly(data) else {
            // Unreadable: keep the bytes for inspection and start empty rather than crash or loop.
            try? FileManager.default.removeItem(at: url.appendingPathExtension("corrupt"))
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
            return
        }
        isLoading = true
        items = decoded.items
        playedIDs = decoded.playedIDs
        playedSet = Set(decoded.playedIDs)
        isLoading = false
    }
}

// MARK: - Persisted form

/// On-disk queue. Decoding is forgiving: bad items are dropped, orphaned played IDs ignored.
struct PersistedQueue: Codable {
    static let currentVersion = 1
    var version: Int
    var items: [QueueItem]
    var playedIDs: [UUID]

    init(version: Int, items: [QueueItem], playedIDs: [UUID]) {
        self.version = version
        self.items = items
        self.playedIDs = playedIDs
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey { case version, items, playedIDs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? Self.currentVersion
        items = (try c.decode([Lossy<QueueItem>].self, forKey: .items)).compactMap(\.value)
        playedIDs = ((try? c.decode([Lossy<UUID>].self, forKey: .playedIDs)) ?? []).compactMap(\.value)
    }

    /// Normalized decode (unique IDs, played IDs that exist), or nil when the bytes are not a queue at all.
    static func decodeTolerantly(_ data: Data) -> PersistedQueue? {
        let decoder = JSONDecoder()
        var decoded = try? decoder.decode(PersistedQueue.self, from: data)
        if decoded == nil, let bare = try? decoder.decode([Lossy<QueueItem>].self, from: data) {
            decoded = PersistedQueue(version: currentVersion, items: bare.compactMap(\.value), playedIDs: [])
        }
        guard var queue = decoded else { return nil }
        var seen = Set<UUID>()
        queue.items = queue.items.filter { seen.insert($0.id).inserted }
        var playedSeen = Set<UUID>()
        queue.playedIDs = queue.playedIDs.filter { seen.contains($0) && playedSeen.insert($0).inserted }
        return queue
    }
}

// MARK: - Import validation

/// Turns untrusted scraped data (the YouTube Music page script's `queueItems` payload) into
/// queue items. Pure and defensive: everything the page sends is treated as hostile input.
public enum QueueImportParser {
    /// Hard cap on items accepted from one message.
    public static let maxItems = 500
    static let maxTextLength = 200
    static let maxDurationSeconds = 6.0 * 3600

    /// Hosts YouTube Music serves artwork from. Anything else is dropped (no arbitrary fetches).
    static let artworkHostSuffixes = ["ytimg.com", "googleusercontent.com", "ggpht.com"]

    /// - Parameters:
    ///   - raw: the `items` array from the bridge message (dictionaries with `videoID`, `title`, `artist`,
    ///     `durationSeconds`, `artworkURL`).
    ///   - isValidVideoID: the app's video-ID validator (`StudioViewModel.isValidYouTubeVideoID`).
    /// - Returns: valid, de-duplicated items in page order, at most `maxItems`.
    public static func youtubeItems(from raw: [Any], isValidVideoID: (String) -> Bool) -> [QueueItem] {
        var seen = Set<String>()
        var result: [QueueItem] = []
        for entry in raw {
            if result.count >= maxItems { break }
            guard let dict = entry as? [String: Any],
                  let videoID = dict["videoID"] as? String,
                  isValidVideoID(videoID), seen.insert(videoID).inserted else { continue }
            let title = clean(dict["title"] as? String)
            let duration = (dict["durationSeconds"] as? NSNumber)?.doubleValue
            result.append(QueueItem(
                source: .youtube(videoID: videoID),
                title: title.isEmpty ? "YouTube Track" : title,
                artist: clean(dict["artist"] as? String),
                durationSeconds: duration.flatMap { $0.isFinite && $0 > 0 && $0 <= maxDurationSeconds ? $0 : nil },
                artworkURL: safeArtworkURL(dict["artworkURL"] as? String)
            ))
        }
        return result
    }

    /// Trims, collapses whitespace/newlines and bounds the length.
    public static func clean(_ text: String?) -> String {
        guard let text else { return "" }
        let collapsed = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(collapsed.prefix(maxTextLength))
    }

    /// https only, on a known artwork host; otherwise nil.
    public static func safeArtworkURL(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text.count <= 2048,
              let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        for suffix in artworkHostSuffixes where host == suffix || host.hasSuffix("." + suffix) { return text }
        return nil
    }
}
