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
    /// Set by the AI DJ session for Ethiopian sets: accepts Ge'ez-script titles and spelling variants.
    /// A query written in Ethiopic script turns this on by itself.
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
        case .notFound: return nil
        case .miss: break
        }

        await acquire()
        defer { release() }
        try Task.checkCancellation()

        // A search that ran while this call waited may have answered the same query.
        switch cache.lookup(clean) {
        case .found(let candidate): return candidate
        case .notFound: return nil
        case .miss: break
        }

        idleTask?.cancel()
        let wait = SearchSpacing.remaining(since: lastSearchEnd, now: Date(), gap: Self.minimumGap)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()

        let geez = isEthiopianContext || ResolverText.containsEthiopic(title + artist)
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
            pick = ResolverRules.pick(rows: rows, query: clean, matchesGeEz: geez)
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
        let host = ensureHost()
        guard await host.load(url, timeout: Self.navigationBudget) else { return .failed }

        var tracker = SearchPollTracker(expectedQuery: text)
        let deadline = Date().addingTimeInterval(Self.pollBudget)
        while Date() < deadline, !Task.isCancelled {
            let snapshot = SearchPageSnapshot.decode(await host.run(YouTubeMusicSearchScript.source))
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
        return ResolverRules.pick(rows: rows, query: query, matchesGeEz: geez)
    }

    // MARK: The hidden web view

    private func ensureHost() -> SearchHost {
        if let host { return host }
        let created = SearchHost { [weak self] in self?.host = nil }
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
    private let onTerminate: () -> Void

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
    }

    /// Loads `url`; true once the page finished loading (false on failure or timeout).
    func load(_ url: URL, timeout: TimeInterval) async -> Bool {
        finishPending(false)
        loadGeneration += 1
        let generation = loadGeneration
        webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: timeout))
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
        finishPending(false)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
    }

    private func finishPending(_ value: Bool) {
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishPending(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishPending(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishPending(false) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishPending(false)
        onTerminate()
    }

    // MARK: WKUIDelegate

    /// No pop-ups: the hidden view never opens another window.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}
