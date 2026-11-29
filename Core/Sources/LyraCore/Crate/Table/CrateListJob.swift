import Foundation

// Overhaul ownership: U6 (wave 2). The crate song list's work, as plain values: everything the search and the row
// build need is copied into a `CrateListJob` on the main actor (cheap: the index is a copy-on-write value), and
// `rows()` runs anywhere, so a big library never searches, formats or compares 10,000 rows on the main thread
// (crate plan §6: the waveform lanes keep drawing while the table refreshes).
//
// `CrateListRefreshPolicy` decides WHEN the list is rebuilt. Structure changes (what is on the decks, what was
// played, the history) rebuild at once; a change of the reference song's tempo, key or energy (a pitch fader
// drag, SYNC, the AI DJ's tempo glide) waits until it settles, because it only moves the fit lights and the delta
// text, and a glide would otherwise rebuild every row every half second.

/// One build of the list, from values only.
public struct CrateListJob: Sendable {
    public var index: TrackIndex
    public var source: CrateSource
    public var referencedOnly: Set<String>
    /// Track IDs waiting in Up next (the `.upNext` source) and the AI DJ's picks among them.
    public var upcomingIDs: [String]
    public var autoAddedIDs: [String]
    /// Track IDs of the crate (the `.crate` source), in the crate's order.
    public var crateTrackIDs: [String]
    public var query: TrackSearchQuery
    public var reference: MixFitTrack?
    public var context: SongTableContext

    public init(index: TrackIndex, source: CrateSource, referencedOnly: Set<String> = [], upcomingIDs: [String] = [],
                autoAddedIDs: [String] = [], crateTrackIDs: [String] = [], query: TrackSearchQuery,
                reference: MixFitTrack? = nil, context: SongTableContext = SongTableContext()) {
        self.index = index
        self.source = source
        self.referencedOnly = referencedOnly
        self.upcomingIDs = upcomingIDs
        self.autoAddedIDs = autoAddedIDs
        self.crateTrackIDs = crateTrackIDs
        self.query = query
        self.reference = reference
        self.context = context
    }

    /// The songs of the source: nil = everything in the index, else the ordered IDs ("position" order).
    func candidateIDs() -> [String]? {
        switch source {
        case .searchEverything:
            return nil
        case .library:
            return index.records.filter { $0.origin == .library && !referencedOnly.contains($0.id) }.map(\.id)
        case .history:
            return index.records.filter { $0.lastPlayedAt != nil }
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }.map(\.id)
        case .upNext:
            return upcomingIDs
        case .aiDJPicks:
            return autoAddedIDs
        case .crate:
            return crateTrackIDs
        case .folder(let path):
            let prefix = path.hasSuffix("/") ? path : path + "/"
            return index.records.filter { record in
                if case .local(let p) = record.source { return p.hasPrefix(prefix) && !referencedOnly.contains(record.id) }
                return false
            }.map(\.id)
        case .streaming, .sounds:
            return []
        }
    }

    /// The search over the source (a streaming source has no local songs).
    public func results() -> [TrackSearchResult] {
        if case .streaming = source { return [] }
        if case .sounds = source { return [] }
        return index.search(query, reference: reference, within: candidateIDs())
    }

    /// The table rows: the search, the bundled samples' real names, the formatted rows.
    public func rows() -> [SongTableRow] {
        var found = results()
        Self.applySampleNames(&found)
        return SongTableRows.build(found, context: context)
    }

    /// A bundled sample shows its real title and artist, not its file name.
    static func applySampleNames(_ results: inout [TrackSearchResult]) {
        for position in results.indices {
            guard case .local(let path) = results[position].record.source, path.contains("/Samples/"),
                  let sample = TutorialSampleLibrary.sample(forFileURL: URL(fileURLWithPath: path)) else { continue }
            results[position].record.title = String(sample.title.prefix(TrackRecord.maxTextLength))
            results[position].record.artist = String(sample.artist.prefix(TrackRecord.maxTextLength))
        }
    }
}

// MARK: - When to rebuild

/// What the rows depend on besides the search inputs and the index, as a comparable value.
public struct CrateListSignature: Sendable, Equatable {
    /// The songs on the decks, the played count, the newest history entry (a hash).
    public var structure: Int
    /// The reference song, rounded as the table shows it (tempo to 0.1 BPM, energy to 1 %).
    public var bpmTenths: Int?
    public var key: MusicalKey?
    public var energyPercent: Int?

    public init(structure: Int, reference: MixFitTrack?) {
        self.structure = structure
        bpmTenths = reference?.bpm.map { Int(($0 * 10).rounded()) }
        key = reference?.key
        energyPercent = reference?.energy.map { Int(($0 * 100).rounded()) }
    }
}

public struct CrateListRefreshPolicy: Sendable {
    public enum Action: Sendable, Equatable {
        case none
        case rebuildNow
        /// Rebuild after this many seconds unless something newer arrives first.
        case rebuild(after: TimeInterval)
    }

    /// A tempo change rebuilds once it has been still this long.
    public static let settle: TimeInterval = 0.3
    /// ... and at the latest this long after the first change nobody rebuilt for (a very long glide).
    public static let maxWait: TimeInterval = 2.0

    private var built: CrateListSignature?
    private var lastSeen: CrateListSignature?
    private var lastChange = Date.distantPast
    private var firstStaleAt: Date?

    public init() {}

    /// Call with the signature seen now (on every look, and again when a `rebuild(after:)` delay has passed);
    /// returns what to do. A moving tempo keeps pushing the rebuild back until it has been still for `settle`.
    public mutating func observe(_ seen: CrateListSignature, at now: Date) -> Action {
        defer { lastSeen = seen }
        guard let built else { return .rebuildNow }
        if seen == built {
            firstStaleAt = nil
            return .none
        }
        if seen.structure != built.structure { return .rebuildNow }
        // Only the reference moved.
        if seen != lastSeen { lastChange = now }
        let since = firstStaleAt ?? now
        firstStaleAt = since
        if now.timeIntervalSince(since) >= Self.maxWait { return .rebuildNow }
        let quiet = now.timeIntervalSince(lastChange)
        return quiet >= Self.settle - 0.005 ? .rebuildNow : .rebuild(after: Self.settle - quiet)
    }

    /// Call when a rebuild for `signature` starts.
    public mutating func didBuild(_ signature: CrateListSignature) {
        built = signature
        lastSeen = signature
        firstStaleAt = nil
    }
}

// MARK: - Mini waveform scheduling

/// The mini waveforms still wanted, newest first, bounded: a fast scroll asks for thousands of rows, only the ones
/// the user stopped on (the newest requests) matter. A request that was cancelled or pushed past `capacity` is never
/// started.
public struct NewestFirstWorkQueue<ID: Hashable & Sendable>: Sendable {
    public let capacity: Int
    private var order: [ID] = []
    private var members = Set<ID>()

    public init(capacity: Int) { self.capacity = max(1, capacity) }

    public var count: Int { order.count }
    public func contains(_ id: ID) -> Bool { members.contains(id) }

    /// Asks for `id` (again: it becomes the newest). Returns the oldest requests dropped to stay within `capacity`.
    @discardableResult
    public mutating func push(_ id: ID) -> [ID] {
        if members.contains(id) { order.removeAll { $0 == id } } else { members.insert(id) }
        order.append(id)
        var dropped: [ID] = []
        while order.count > capacity {
            let oldest = order.removeFirst()
            members.remove(oldest)
            dropped.append(oldest)
        }
        return dropped
    }

    /// The row left the table: its request is withdrawn. True when it was still waiting.
    @discardableResult
    public mutating func cancel(_ id: ID) -> Bool {
        guard members.remove(id) != nil else { return false }
        order.removeAll { $0 == id }
        return true
    }

    /// The newest wanted request (removed).
    public mutating func popNewest() -> ID? {
        guard let id = order.popLast() else { return nil }
        members.remove(id)
        return id
    }
}

/// Remembers the cache key (content hash + size + modification time) of local files, so a row asked for again does
/// not read and hash the file again while it is unchanged. Thread-safe; off the audio path.
public final class WaveformKeyMemo: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: WaveformCacheKey] = [:]
    public static let maxEntries = 20_000

    public init() {}

    /// `stat` reads the file's size and modification time (cheap); `compute` makes the full key (reads the file).
    public func key(forPath path: String, stat: (String) -> (size: Int64, modified: Double)?,
                    compute: (String) -> WaveformCacheKey?) -> WaveformCacheKey? {
        guard let now = stat(path) else { return nil }
        lock.lock()
        let known = keys[path]
        lock.unlock()
        if let known, known.byteSize == now.size, abs(known.modificationTime - now.modified) < 0.000_5 { return known }
        guard let fresh = compute(path) else { return nil }
        lock.lock()
        if keys.count >= Self.maxEntries { keys.removeAll() }
        keys[path] = fresh
        lock.unlock()
        return fresh
    }
}
