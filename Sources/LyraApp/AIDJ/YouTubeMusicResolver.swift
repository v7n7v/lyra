import AppKit
import Foundation
import WebKit
import LyraCore

/// Finds a song on YouTube Music by driving a hidden search page.
///
/// There is no programmatic search, so this loads `music.youtube.com/search?q=...` in an off-screen
/// web view that shares the default website data store with the Library and deck web views (cookie
/// consent and sign-in carry over), reads the result shelves with a page script, and lets
/// `ResolverRules` pick the clean studio version. Nothing plays: media needs a user gesture here.
/// The view is restricted to the YouTube Music navigation allow-list and has no message handler.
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

    private var host: SearchHost?
    private var idleTask: Task<Void, Never>?
    private var lastSearchEnd: Date?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    convenience init() {
        self.init(secrets: KeychainStore(), cache: ResolverCache(), transport: URLSessionPopularityTransport())
    }

    init(secrets: any AISecretStore, cache: ResolverCache, transport: any PopularityHTTPTransport) {
        self.secrets = secrets
        self.cache = cache
        self.transport = transport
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
        // No visible app window (the user closed them all): do not keep Lyra alive for a search.
        guard let host = ensureHost() else { return .failed }
        #if DEBUG || LYRA_DEV_HOOKS
        if searchesToFail > 0 {
            searchesToFail -= 1
            try? await Task.sleep(for: .seconds(3))
            return .failed
        }
        #endif
        let isLoaded = await host.load(url, timeout: Self.navigationBudget)
        #if DEBUG || LYRA_DEV_HOOKS
        await logPage(host, "\(isLoaded ? "loaded" : "not loaded") for \(text)")
        #endif
        guard isLoaded else { return .failed }

        var tracker = SearchPollTracker(expectedQuery: text)
        let deadline = Date().addingTimeInterval(Self.pollBudget)
        while Date() < deadline, !Task.isCancelled {
            let snapshot = SearchPageSnapshot.decode(await host.run(YouTubeMusicSearchScript.source))
            #if DEBUG || LYRA_DEV_HOOKS
            await logPage(host, snapshot.map { "\($0.state) q=\($0.query ?? "-") rows \($0.rows.count)" } ?? "no answer")
            #endif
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

    #if DEBUG || LYRA_DEV_HOOKS
    /// LYRA_QA_SEARCH_FAILS=<count>: the first searches get no answer (compiled out of release builds).
    private lazy var searchesToFail = Int(ProcessInfo.processInfo.environment["LYRA_QA_SEARCH_FAILS"] ?? "") ?? 0

    /// LYRA_QA_SEARCH_LOG=1|<file>: what the hidden search page shows, at every look (compiled out of release builds). A
    /// file holds a page script of its own that describes the page.
    private func logPage(_ host: SearchHost, _ what: String) async {
        guard let choice = ProcessInfo.processInfo.environment["LYRA_QA_SEARCH_LOG"] else { return }
        let script = (try? String(contentsOfFile: choice, encoding: .utf8)) ?? """
            (() => {
              const count = s => document.querySelectorAll(s).length;
              return 'cards ' + count('ytmusic-card-shelf-renderer') + ', shelves ' + count('ytmusic-shelf-renderer') + ', rows '
                + count('ytmusic-responsive-list-item-renderer') + ', messages ' + count('ytmusic-message-renderer');
            })()
            """
        let page = await host.run(script) ?? "-"
        FileHandle.standardError.write(Data("[search] \(ProcessInfo.processInfo.systemUptime) \(what) :: \(page)\n".utf8))
    }
    #endif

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

    private func ensureHost() -> SearchHost? {
        if let host { return host }
        guard SearchHost.hasVisibleAppWindow(excluding: nil) else { return nil }
        let created = SearchHost { [weak self] in
            self?.host?.tearDown()
            self?.host = nil
        }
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

/// The off-screen web view and its navigation delegate. Never visible, never plays.
@MainActor
private final class SearchHost: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let webView: WKWebView
    private var window: NSWindow?
    private var pending: CheckedContinuation<Bool, Never>?
    private var loadGeneration = 0
    private var currentNavigation: WKNavigation?
    private var closeObserver: (any NSObjectProtocol)?
    private let onTerminate: () -> Void

    /// True when some ordinary app window (not `excluded`) is on screen or minimised.
    static func hasVisibleAppWindow(excluding excluded: NSWindow?) -> Bool {
        NSApp.windows.contains { window in
            window !== excluded && !(window is NSPanel) && window.level == .normal
                && window.styleMask.contains(.titled) && (window.isVisible || window.isMiniaturized)
        }
    }

    init(onTerminate: @escaping () -> Void) {
        self.onTerminate = onTerminate
        let configuration = WKWebViewConfiguration()
        // Same website data store as the Library and deck views, so consent and sign-in state are shared.
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self

        // YouTube Music renders its shelves lazily, so the view sits in a real but invisible window
        // far outside every screen: alpha 0, no shadow, no mouse events, not in the Window menu.
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1100, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.canHide = false
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.contentView = webView
        window.orderBack(nil)
        self.window = window

        // The invisible window must never keep Lyra alive: when the last real window closes, drop it.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let mine = self.window, closing !== mine else { return }
                let others = NSApp.windows.contains { w in
                    w !== mine && w !== closing && !(w is NSPanel) && w.level == .normal
                        && w.styleMask.contains(.titled) && (w.isVisible || w.isMiniaturized)
                }
                if !others { self.onTerminate() }
            }
        }
    }

    /// Loads `url`; true once the page finished loading (false on failure or timeout).
    func load(_ url: URL, timeout: TimeInterval) async -> Bool {
        finishPending(false)
        loadGeneration += 1
        let generation = loadGeneration
        currentNavigation = webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: timeout))
        return await withCheckedContinuation { continuation in
            pending = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                // Only the load this timer was started for may be timed out.
                if let self, self.loadGeneration == generation { self.finishPending(false) }
            }
        }
    }

    /// Runs the script and returns its string result (nil on any error).
    func run(_ script: String) async -> String? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result as? String)
            }
        }
    }

    /// Belt and braces: nothing may play from the search page.
    func quiet() {
        webView.pauseAllMediaPlayback {}
    }

    func tearDown() {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        finishPending(false)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
    }

    private func finishPending(_ value: Bool) {
        currentNavigation = nil
        guard let continuation = pending else { return }
        pending = nil
        continuation.resume(returning: value)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Main-frame navigations stay inside the YouTube Music allow-list. A consent redirect on a
        // youtube.com host is allowed (and then reported as an interstitial by the page script).
        guard navigationAction.targetFrame?.isMainFrame ?? false else {
            decisionHandler(navigationAction.targetFrame == nil ? .cancel : .allow)
            return
        }
        if let url = navigationAction.request.url, StreamingService.youtubeMusic.allowsNavigation(to: url) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    // Only the navigation this host started last may complete the pending load: a cancelled or superseded
    // navigation reports its failure late and must not fail the next search.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === currentNavigation else { return }
        finishPending(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(navigation, error)
    }

    private func navigationFailed(_ navigation: WKNavigation?, _ error: Error) {
        guard navigation === currentNavigation else { return }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        finishPending(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishPending(false)
        onTerminate()
    }

    // MARK: WKUIDelegate

    /// No pop-ups: the hidden view never opens another window.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}
