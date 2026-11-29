import Foundation

/// A resolved-query lookup result.
public enum ResolvedLookup: Sendable, Equatable {
    case miss
    /// The query was searched before and nothing acceptable was found (cached for 3 days).
    case notFound
    case found(TrackCandidate)
}

/// Popularity numbers and the sources that have been asked for a video.
public struct SignalCacheEntry: Codable, Sendable, Equatable {
    public var signals: PopularitySignals
    public var storedAt: Date
    public var youtubeChecked: Bool
    public var lastFMChecked: Bool

    public init(signals: PopularitySignals = PopularitySignals(), storedAt: Date, youtubeChecked: Bool = false, lastFMChecked: Bool = false) {
        self.signals = signals
        self.storedAt = storedAt
        self.youtubeChecked = youtubeChecked
        self.lastFMChecked = lastFMChecked
    }
}

/// The on-disk shape of `ai_cache.json`. Versioned: a different version is discarded.
struct AIDJCacheFile: Codable, Equatable {
    static let currentVersion = 1

    struct Resolved: Codable, Equatable {
        var candidate: TrackCandidate?
        var storedAt: Date
    }

    struct TagList: Codable, Equatable {
        var queries: [SongQuery]
        var storedAt: Date
    }

    struct FallbackCounter: Codable, Equatable {
        /// UTC day, "yyyy-MM-dd".
        var day: String
        var count: Int
    }

    var version = AIDJCacheFile.currentVersion
    var resolved: [String: Resolved] = [:]
    var signals: [String: SignalCacheEntry] = [:]
    var tags: [String: TagList] = [:]
    var fallback = FallbackCounter(day: "", count: 0)
}

/// Owner of the one JSON file at the PopularityService cache URL. The resolver cache and the popularity
/// cache are two views over the same store, so they never overwrite each other's sections. Thread-safe;
/// every change is written atomically. A missing, corrupt or other-version file starts empty.
public final class AIDJCacheStore: @unchecked Sendable {
    public static let resolvedTTL: TimeInterval = 30 * 86_400
    public static let notFoundTTL: TimeInterval = 3 * 86_400
    public static let signalTTL: TimeInterval = 7 * 86_400
    public static let tagTTL: TimeInterval = 7 * 86_400
    static let maxResolved = 4_000
    static let maxSignals = 20_000
    static let maxTags = 200

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: AIDJCacheStore] = [:]

    /// The single store for a file, shared by every user of that path in this process.
    public static func shared(at url: URL) -> AIDJCacheStore {
        let key = url.standardizedFileURL.path
        registryLock.lock()
        defer { registryLock.unlock() }
        if let existing = registry[key] { return existing }
        let store = AIDJCacheStore(url: url)
        registry[key] = store
        return store
    }

    public let url: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var file: AIDJCacheFile

    public init(url: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        self.now = now
        self.file = Self.load(url: url)
        // Expired entries are dropped on load so the file does not grow without bound.
        if prune() { save() }
    }

    private static func load(url: URL) -> AIDJCacheFile {
        guard let data = try? Data(contentsOf: url) else { return AIDJCacheFile() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(AIDJCacheFile.self, from: data),
              decoded.version == AIDJCacheFile.currentVersion else { return AIDJCacheFile() }
        return decoded
    }

    // MARK: Resolved queries

    public static func queryKey(_ query: SongQuery) -> String {
        let artist = ResolverText.normalize(query.artist)
        let title = ResolverText.normalize(query.title)
        return "\(artist)|\(title)"
    }

    public func resolved(forKey key: String) -> ResolvedLookup {
        lock.lock(); defer { lock.unlock() }
        guard let entry = file.resolved[key] else { return .miss }
        let age = now().timeIntervalSince(entry.storedAt)
        if let candidate = entry.candidate {
            return age <= Self.resolvedTTL ? .found(candidate) : .miss
        }
        return age <= Self.notFoundTTL ? .notFound : .miss
    }

    /// A nil candidate records "searched, not found".
    public func storeResolved(_ candidate: TrackCandidate?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        file.resolved[key] = AIDJCacheFile.Resolved(candidate: candidate, storedAt: now())
        _ = prune()
        save()
    }

    // MARK: Signals

    /// The entry for a video, or nil when none exists or it is older than 7 days.
    public func signalEntry(forVideoID id: String) -> SignalCacheEntry? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = file.signals[id], now().timeIntervalSince(entry.storedAt) <= Self.signalTTL else { return nil }
        return entry
    }

    public func storeSignalEntries(_ entries: [String: SignalCacheEntry]) {
        guard !entries.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        for (id, entry) in entries { file.signals[id] = entry }
        _ = prune()
        save()
    }

    // MARK: Tag lists

    public func tagList(forKey key: String) -> [SongQuery]? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = file.tags[key], now().timeIntervalSince(entry.storedAt) <= Self.tagTTL else { return nil }
        return entry.queries
    }

    public func storeTagList(_ queries: [SongQuery], forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        file.tags[key] = AIDJCacheFile.TagList(queries: queries, storedAt: now())
        _ = prune()
        save()
    }

    // MARK: Fallback search quota

    /// Takes one of today's fallback searches. False once `limit` have been used today (UTC day).
    public func reserveFallbackSearch(limit: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let today = Self.dayString(now())
        if file.fallback.day != today { file.fallback = AIDJCacheFile.FallbackCounter(day: today, count: 0) }
        guard file.fallback.count < limit else { return false }
        file.fallback.count += 1
        save()
        return true
    }

    public func fallbackSearchesToday() -> Int {
        lock.lock(); defer { lock.unlock() }
        return file.fallback.day == Self.dayString(now()) ? file.fallback.count : 0
    }

    static func dayString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: Housekeeping (caller holds the lock, or is the initializer)

    /// Drops expired entries, then the oldest beyond the size caps. True when something was removed.
    @discardableResult
    private func prune() -> Bool {
        let current = now()
        var removed = false
        let before = file.resolved.count + file.signals.count + file.tags.count
        file.resolved = file.resolved.filter { _, e in
            current.timeIntervalSince(e.storedAt) <= (e.candidate == nil ? Self.notFoundTTL : Self.resolvedTTL)
        }
        file.signals = file.signals.filter { _, e in current.timeIntervalSince(e.storedAt) <= Self.signalTTL }
        file.tags = file.tags.filter { _, e in current.timeIntervalSince(e.storedAt) <= Self.tagTTL }
        if file.resolved.count > Self.maxResolved {
            let keep = file.resolved.sorted { $0.value.storedAt > $1.value.storedAt }.prefix(Self.maxResolved)
            file.resolved = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if file.signals.count > Self.maxSignals {
            let keep = file.signals.sorted { $0.value.storedAt > $1.value.storedAt }.prefix(Self.maxSignals)
            file.signals = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if file.tags.count > Self.maxTags {
            let keep = file.tags.sorted { $0.value.storedAt > $1.value.storedAt }.prefix(Self.maxTags)
            file.tags = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        removed = file.resolved.count + file.signals.count + file.tags.count != before
        return removed
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
    }
}

/// Resolved-query section of the cache: 30 days for a found song, 3 days for "not found".
public struct ResolverCache: Sendable {
    public let backing: AIDJCacheStore

    public init(store: AIDJCacheStore) { self.backing = store }

    /// The shared store at the default `ai_cache.json`.
    public init(url: URL = LyraPaths.applicationSupport.appendingPathComponent("ai_cache.json")) {
        self.backing = AIDJCacheStore.shared(at: url)
    }

    public func lookup(_ query: SongQuery) -> ResolvedLookup { backing.resolved(forKey: AIDJCacheStore.queryKey(query)) }
    public func store(_ candidate: TrackCandidate?, for query: SongQuery) { backing.storeResolved(candidate, forKey: AIDJCacheStore.queryKey(query)) }
    /// Takes one of today's fallback searches (at most `limit` per UTC day).
    public func reserveFallbackSearch(limit: Int = 50) -> Bool { backing.reserveFallbackSearch(limit: limit) }
}

/// Signals section of the cache (7 days).
public struct PopularityCache: Sendable {
    public let backing: AIDJCacheStore

    public init(store: AIDJCacheStore) { self.backing = store }

    public init(url: URL) { self.backing = AIDJCacheStore.shared(at: url) }

    public func entry(forVideoID id: String) -> SignalCacheEntry? { backing.signalEntry(forVideoID: id) }
    public func store(_ entries: [String: SignalCacheEntry]) { backing.storeSignalEntries(entries) }
    public func tagList(_ key: String) -> [SongQuery]? { backing.tagList(forKey: key) }
    public func storeTagList(_ queries: [SongQuery], for key: String) { backing.storeTagList(queries, forKey: key) }
}
