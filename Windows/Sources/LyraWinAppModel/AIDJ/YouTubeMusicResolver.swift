import Foundation
import LyraCore

/// Finds a song on YouTube Music by driving a hidden search page.
///
/// There is no programmatic search, so this loads `music.youtube.com/search?q=...` in an off-screen
/// web view (a `YouTubeMusicSearching` host: WKWebView on the Mac, WebView2 on Windows), reads the result
/// shelves with a page script, and lets `ResolverRules` pick the clean studio version. Nothing plays.
/// The view is restricted to the YouTube Music navigation allow-list and has no message handler.
///
/// Windows port: the page search is behind `YouTubeMusicSearching`. Until a WebView2 host is plugged in
/// (`makeHost`), the default host throws `YouTubeMusicSearchError.notAvailableYet`, the page search counts
/// as failed (never cached as "not found") and only the Data API fallback below can answer.
///
/// One search runs at a time and at least 800 ms separates two searches. A consent or sign-in page,
/// an empty page or a timeout gives nil. When the page search finds nothing and a YouTube Data API
/// key exists, `search.list` is tried (at most 50 times a day).
@MainActor
final class YouTubeMusicResolver: SongResolving {
    /// Optional hook the AI DJ session may set for Ethiopian sets: Ge'ez matching is then used on the first
    /// pass. Not required: `ResolverRules.resolve` retries with Ge'ez/transliteration matching (strong artist
    /// match only) when the plain pass finds nothing. While set, a cached "not found" is not trusted.
    var isEthiopianContext = false

    static let minimumGap: TimeInterval = 0.8
    static let pollInterval: TimeInterval = 0.3
    static let pollBudget: TimeInterval = 8
    static let navigationBudget: TimeInterval = 10
    static let idleTeardown: TimeInterval = 30
    static let fallbackSearchesPerDay = 50

    private let secrets: any AISecretStore
    private let cache: ResolverCache
    private let transport: any PopularityHTTPTransport
    /// Builds the hidden search view; nil when no view may be created (the Mac: no visible app window).
    private let makeHost: @MainActor (_ onTerminate: @escaping @MainActor () -> Void) -> (any YouTubeMusicSearching)?

    private var host: (any YouTubeMusicSearching)?
    private var idleTask: Task<Void, Never>?
    private var lastSearchEnd: Date?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    convenience init() {
        self.init(secrets: KeychainStore(), cache: ResolverCache(), transport: URLSessionPopularityTransport())
    }

    init(secrets: any AISecretStore, cache: ResolverCache, transport: any PopularityHTTPTransport,
         makeHost: @escaping @MainActor (_ onTerminate: @escaping @MainActor () -> Void) -> (any YouTubeMusicSearching)? = { _ in
             UnavailableYouTubeMusicSearchHost()
         }) {
        self.secrets = secrets
        self.cache = cache
        self.transport = transport
        self.makeHost = makeHost
    }

    // MARK: SongResolving

    func resolve(_ query: SongQuery) async throws -> TrackCandidate? {
        let title = ResolverText.cleanField(query.title, max: 200)
        let artist = ResolverText.cleanField(query.artist, max: 200)
        guard !title.isEmpty else { return nil }
        let clean = SongQuery(title: title, artist: artist, yearHint: query.yearHint)

        switch cache.lookup(clean) {
        case .found(let candidate): return candidate
        case .notFound where !isEthiopianContext: return nil
        case .notFound, .miss: break
        }

        await acquire()
        defer { release() }
        try Task.checkCancellation()

        // A search that ran while this call waited may have answered the same query.
        switch cache.lookup(clean) {
        case .found(let candidate): return candidate
        case .notFound where !isEthiopianContext: return nil
        case .notFound, .miss: break
        }

        idleTask?.cancel()
        let wait = SearchSpacing.remaining(since: lastSearchEnd, now: Date(), gap: Self.minimumGap)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()

        let geez = isEthiopianContext
        let searchText = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")

        let outcome = await searchPage(text: searchText)
        lastSearchEnd = Date()
        scheduleIdleTeardown()
        try Task.checkCancellation()

        var rowsSeen = false
        var pick: TrackCandidate?
        switch outcome {
        case .rows(let rows):
            rowsSeen = true
            pick = ResolverRules.resolve(rows: rows, query: clean, contextGeEz: geez)
        case .noResults:
            rowsSeen = true
        case .failed:
            break
        }

        if pick == nil, let found = await fallbackSearch(text: searchText, query: clean, geez: geez) {
            pick = found
            rowsSeen = true
        }

        // "Not found" is remembered only when the page really answered; a blocked or timed-out page may work later.
        if pick != nil || rowsSeen { cache.store(pick, for: clean) }
        return pick
    }

    // MARK: Crate search (the one search field's YouTube Music half)

    /// The result rows of a YouTube Music search for the crate's search field, through the same hidden page, the
    /// same one-at-a-time queue and the same 0.8 s spacing as `resolve` (no second web view). Nil when the page
    /// could not answer (blocked, no app window, timeout); an empty array when it answered with nothing.
    /// Throws `CancellationError` when the caller moved on to a newer query.
    func crateSearchRows(for rawText: String) async throws -> [SearchRow]? {
        let text = StreamingCrateSearch.cleanQuery(rawText)
        guard !text.isEmpty else { return [] }

        await acquire()
        defer { release() }
        try Task.checkCancellation()

        idleTask?.cancel()
        let wait = SearchSpacing.remaining(since: lastSearchEnd, now: Date(), gap: Self.minimumGap)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()

        let outcome = await searchPage(text: text)
        lastSearchEnd = Date()
        scheduleIdleTeardown()
        try Task.checkCancellation()

        switch outcome {
        case .rows(let rows): return rows
        case .noResults: return []
        case .failed: return nil
        }
    }

    // MARK: Serialising searches

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()   // the next caller inherits the busy flag
        }
    }

    // MARK: Page search

    private enum PageOutcome {
        case rows([SearchRow])
        case noResults
        case failed
    }

    private func searchPage(text: String) async -> PageOutcome {
        guard let url = URL(string: "https://music.youtube.com/search?q=" + ResolverText.encodeQueryValue(text)),
              StreamingService.youtubeMusic.allowsNavigation(to: url) else { return .failed }
        // No host available (the Mac: no visible app window): do not keep Lyra alive for a search.
        guard let host = ensureHost() else { return .failed }
        guard let loaded = try? await host.load(url, timeout: Self.navigationBudget), loaded else { return .failed }

        var tracker = SearchPollTracker(expectedQuery: text)
        let deadline = Date().addingTimeInterval(Self.pollBudget)
        while Date() < deadline, !Task.isCancelled {
            let snapshot = SearchPageSnapshot.decode(try? await host.run(YouTubeMusicSearchScript.source))
            switch tracker.ingest(snapshot) {
            case .rows(let rows):
                host.quiet()
                return .rows(rows)
            case .noResults:
                host.quiet()
                return .noResults
            case .blocked:
                return .failed
            case .wait:
                try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
            }
        }
        if let rows = tracker.rowsAtTimeout { return .rows(rows) }
        return .failed
    }

    // MARK: Data API fallback

    private func fallbackSearch(text: String, query: SongQuery, geez: Bool) async -> TrackCandidate? {
        guard let key = secrets.secret(for: .youtubeDataAPI)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let request = YouTubeDataAPIClient.searchRequest(query: text, key: key),
              cache.reserveFallbackSearch(limit: Self.fallbackSearchesPerDay) else { return nil }
        // The request URL holds the key: it is never logged and a transport error is dropped unread.
        guard let response = try? await transport.send(request), response.status == 200 else { return nil }
        let rows = YouTubeDataAPIClient.parseSearch(response.data)
        return ResolverRules.resolve(rows: rows, query: query, contextGeEz: geez)
    }

    // MARK: The hidden web view

    private func ensureHost() -> (any YouTubeMusicSearching)? {
        if let host { return host }
        guard let created = makeHost({ [weak self] in
            self?.host?.tearDown()
            self?.host = nil
        }) else { return nil }
        host = created
        return created
    }

    private func scheduleIdleTeardown() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleTeardown * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.busy else { return }
            self.host?.tearDown()
            self.host = nil
        }
    }
}

// MARK: - Search host

/// The hidden web view the resolver drives: never visible, never plays. The Mac host is a WKWebView in an
/// off-screen window; the Windows host (a later phase) is a WebView2 control. All three calls may throw when
/// the host cannot work at all; the resolver treats that like a failed page.
@MainActor
protocol YouTubeMusicSearching: AnyObject {
    /// Loads `url`; true once the page finished loading (false on a failed or timed-out load).
    func load(_ url: URL, timeout: TimeInterval) async throws -> Bool
    /// Runs the script (an expression) and returns its string result (nil when the page returned none).
    func run(_ script: String) async throws -> String?
    /// Belt and braces: pause anything that might play from the search page.
    func quiet()
    func tearDown()
}

enum YouTubeMusicSearchError: Error, LocalizedError {
    case notAvailableYet
    var errorDescription: String? { "YouTube Music search is not available yet on Windows" }
}

/// TODO(WebView2 phase): replace with a host that loads the search page in a hidden WebView2 (sharing the
/// Library's profile so consent and sign-in carry over) or asks the agent helper to do it. Until then every
/// call throws and the resolver falls back to the YouTube Data API key (when one is saved).
@MainActor
final class UnavailableYouTubeMusicSearchHost: YouTubeMusicSearching {
    func load(_ url: URL, timeout: TimeInterval) async throws -> Bool { throw YouTubeMusicSearchError.notAvailableYet }
    func run(_ script: String) async throws -> String? { throw YouTubeMusicSearchError.notAvailableYet }
    func quiet() {}
    func tearDown() {}
}
