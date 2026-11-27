import SwiftUI
import AppKit
import WebKit
import LyraCore

// Phase D / S3: the Library browser for a non-YouTube streaming service (Apple Music, Spotify).
//
// One WKWebView per enabled service, created lazily the first time its tab is shown and released when
// the service is removed. It shares `WKWebsiteDataStore.default()` with the other Library web views, so
// one sign-in serves the tab; the deck helpers get the session through `syncSessionToAgents`.
//
// Security rules (plan §3.5, AS7):
//  - Bridge messages are accepted only from the main frame of the service's own https player origin
//    (`LibraryBridge.isTrustedSender`) and are validated field by field (`LibraryBridge.parse`).
//  - Main-frame navigation is limited to `service.allowsNavigation(to:)`; sign-in pop-ups and login pages
//    may additionally reach the single sign-on providers.
//  - Cookie and storage values are never logged; only the service's session domains / player origins
//    are copied to the helpers.

// MARK: - Store

/// The two panes of a service crate, like YouTube Music's split view: browse on the left, search on the right.
enum ServicePane: Hashable, CaseIterable {
    case library
    case search

    /// Where the pane starts (and where Home goes).
    func startURL(for service: StreamingService) -> URL {
        switch (self, service) {
        case (.search, .appleMusic): return URL(string: "https://music.apple.com/search")!
        case (.search, .spotify): return URL(string: "https://open.spotify.com/search")!
        default: return service.homeURL
        }
    }
}

/// Owns the per-service Library browsers, one per pane (lazily created, released on removal).
@MainActor
final class ServiceLibraryStore {
    static let shared = ServiceLibraryStore()
    private struct Key: Hashable { let service: StreamingService; let pane: ServicePane }
    private var browsers: [Key: ServiceLibraryBrowser] = [:]

    private init() {}

    /// The browser for `service` / `pane`, created on first use. YouTube Music has its own store.
    func browser(for service: StreamingService, pane: ServicePane = .library,
                 viewModel: StudioViewModel) -> ServiceLibraryBrowser {
        let key = Key(service: service, pane: pane)
        if let existing = browsers[key] {
            existing.viewModel = viewModel
            return existing
        }
        let browser = ServiceLibraryBrowser(service: service, pane: pane, viewModel: viewModel)
        browsers[key] = browser
        return browser
    }

    /// Drops both panes' browsers (web views, pop-ups, message handlers) when a service tab is removed.
    func release(_ service: StreamingService) {
        for pane in ServicePane.allCases {
            browsers.removeValue(forKey: Key(service: service, pane: pane))?.tearDown()
        }
    }
}

// MARK: - Browser

/// Forwards script messages without letting the user content controller retain the browser.
@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: ServiceLibraryBrowser?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handle(message)
    }
}

@MainActor
final class ServiceLibraryBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    let service: StreamingService
    let pane: ServicePane
    let webView: WKWebView
    weak var viewModel: StudioViewModel?

    private let messageHandler: WeakScriptMessageHandler
    private let contentController: WKUserContentController
    private var popupWindows: [WKWebView: NSWindow] = [:]
    private var sessionSyncTask: Task<Void, Never>?
    private var queueRequestedAt: Date?
    private var lastQueueItemsAt: Date?
    private var isTornDown = false

    init(service: StreamingService, pane: ServicePane = .library, viewModel: StudioViewModel) {
        self.service = service
        self.pane = pane
        self.viewModel = viewModel

        // Everything is configured before the web view exists: it copies its configuration at creation.
        let handler = WeakScriptMessageHandler()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        // No autoplay: audio should only start from the user's own click in the page.
        config.mediaTypesRequiringUserActionForPlayback = .all
        if let source = ServicePageScripts.libraryScript(for: service) {
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            )
        }
        config.userContentController.add(handler, name: "lyra")
        self.messageHandler = handler
        self.contentController = config.userContentController
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        handler.target = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsMagnification = true
        webView.load(URLRequest(url: pane.startURL(for: service)))
    }

    /// Releases everything the browser holds (called when the service tab is removed).
    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        sessionSyncTask?.cancel()
        for (popup, window) in popupWindows {
            popup.navigationDelegate = nil
            popup.uiDelegate = nil
            window.delegate = nil
            window.close()
        }
        popupWindows.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        contentController.removeScriptMessageHandler(forName: "lyra")
        contentController.removeAllUserScripts()
        webView.removeFromSuperview()
        messageHandler.target = nil
    }

    // MARK: Toolbar actions

    func goBack() { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }
    func reload() { webView.reload() }
    func goHome() { webView.load(URLRequest(url: pane.startURL(for: service))) }

    /// Opens the service's sign-in page in this Library web view (the session is copied to the decks
    /// once the page returns to the player).
    func beginSignIn() {
        // Free crates: the login page must load into a web view that is on screen, so a pane that is
        // hidden (or showing something else) is revealed in the selected crate tab first.
        if let viewModel, let tab = viewModel.selectedLibraryTab.streamingService {
            CrateLayoutStore.shared.reveal(
                CratePaneSlot(service: service, page: pane.cratePage), tab: tab,
                enabled: viewModel.settings.enabledServices
            )
        }
        webView.load(URLRequest(url: service.signInURL))
        viewModel?.statusMessage = "Sign in to \(service.displayName) in the Library tab"
    }

    /// "Queue Playlist": asks the page to scrape the open playlist / album; it answers with one
    /// `queueItems` message, or none when the page shows no playlist.
    func requestQueuePlaylist() {
        let requestedAt = Date()
        queueRequestedAt = requestedAt
        viewModel?.statusMessage = "Scanning \(service.displayName) page for tracks…"
        // Wrapped so a missing function, an exception or a returned Promise all yield a plain string.
        let script = """
        (() => {
          try {
            const f = window.__lyraQueuePlaylist;
            if (typeof f !== 'function') return 'missing';
            const r = f();
            if (r && typeof r.then === 'function') { r.then(() => {}, () => {}); return 'started'; }
            return r === false ? 'none' : 'started';
          } catch (e) { return 'error'; }
        })()
        """
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = (try? await self.webView.evaluateJavaScript(script)) as? String
            switch outcome {
            case "missing":
                self.viewModel?.statusMessage = "\(self.service.displayName) playlists can't be queued in this Lyra version"
            case "none", "error":
                self.viewModel?.statusMessage = "Open a \(self.service.displayName) playlist or album first, then Queue Playlist"
            default:
                // The page answers asynchronously; tell the user when it never does.
                try? await Task.sleep(for: .seconds(6))
                if self.lastQueueItemsAt.map({ $0 < requestedAt }) ?? true, self.queueRequestedAt == requestedAt {
                    self.viewModel?.statusMessage = "No playlist or album found on this \(self.service.displayName) page"
                }
            }
        }
    }

    // MARK: Bridge

    fileprivate func handle(_ message: WKScriptMessage) {
        guard message.name == "lyra", !isTornDown, message.webView === webView else { return }
        let origin = message.frameInfo.securityOrigin
        guard LibraryBridge.isTrustedSender(
                service: service, scheme: origin.protocol, host: origin.host,
                isMainFrame: message.frameInfo.isMainFrame),
              let parsed = LibraryBridge.parse(message.body, service: service),
              let viewModel else { return }

        switch parsed {
        case .load(let deck, let trackID, let title, let artist, let artworkURL, let autoPlay):
            viewModel.loadStreamTrack(
                deck: deck, service: service, trackID: trackID,
                title: title, artist: artist, artworkURL: artworkURL, autoPlay: autoPlay
            )

        case .queueItems(let source, let items):
            lastQueueItemsAt = Date()
            QueueIntake.add(items, from: source, to: viewModel)

        case .dragStart(let title, let trackID):
            viewModel.beginStreamDrag(service: service, title: title, trackID: trackID)

        case .dragEnd:
            viewModel.finishStreamDragUI()

        case .copyLink(let url):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url, forType: .string)
            viewModel.statusMessage = "Copied \(service.displayName) link"
        }
    }

    // MARK: Navigation policy

    private func isPlayerPage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host else { return false }
        return service.isPlayerOrigin(host: host)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // Sub-frames (login iframes, captchas) are not restricted; main-frame navigations must be allow-listed.
        if let target = navigationAction.targetFrame, !target.isMainFrame { return .allow }
        // Sign-in pop-ups, and login pages (the main view while it is not on the player), may reach the
        // single sign-on providers (Google, Apple, Facebook). The player page itself may not.
        let inSignInContext = popupWindows[webView] != nil || (webView === self.webView && !isPlayerPage(webView.url))
        if service.allowsNavigation(to: url, inSignInPopup: inSignInContext) { return .allow }
        viewModel?.statusMessage = "Blocked navigation to \(url.host ?? "an unknown site") from \(service.displayName)"
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView {
            if isPlayerPage(webView.url) { scheduleSessionCapture() }
            return
        }
        // A sign-in pop-up that landed back on the player: close it, reload the Library, copy the session.
        if popupWindows[webView] != nil, isPlayerPage(webView.url) {
            closePopup(webView)
            self.webView.reload()
            scheduleSessionCapture()
        }
    }

    // MARK: Pop-ups (single sign-on)

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // The target is often about:blank at this point; a concrete URL must be allowed for a sign-in pop-up.
        if let url = navigationAction.request.url, !service.allowsNavigation(to: url, inSignInPopup: true) {
            viewModel?.statusMessage = "Blocked pop-up to \(url.host ?? "an unknown site") from \(service.displayName)"
            return nil
        }
        let rect = NSRect(x: 0, y: 0, width: 540, height: 680)
        let popup = WKWebView(frame: rect, configuration: configuration)
        popup.uiDelegate = self
        popup.navigationDelegate = self
        popup.allowsMagnification = true

        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sign in — \(service.displayName)"
        window.isReleasedWhenClosed = false
        window.contentView = popup
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        popupWindows[popup] = window
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard popupWindows[webView] != nil else { return }
        closePopup(webView)
        self.webView.reload()
        scheduleSessionCapture()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow,
              let popup = popupWindows.first(where: { $0.value === closed })?.key else { return }
        popupWindows.removeValue(forKey: popup)
        popup.navigationDelegate = nil
        popup.uiDelegate = nil
        scheduleSessionCapture()
    }

    private func closePopup(_ popup: WKWebView) {
        guard let window = popupWindows.removeValue(forKey: popup) else { return }
        popup.navigationDelegate = nil
        popup.uiDelegate = nil
        window.delegate = nil
        window.close()
    }

    // MARK: Session capture

    /// Copies this service's session (cookies on its session domains plus the player origin's
    /// localStorage) to both deck helpers. Debounced: a burst of page loads captures once.
    func scheduleSessionCapture() {
        sessionSyncTask?.cancel()
        sessionSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            await self.captureSession()
        }
    }

    private func captureSession() async {
        guard !isTornDown, let viewModel else { return }
        let service = self.service
        let wasSignedIn = viewModel.serviceSignedIn.contains(service)

        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let session = cookies
            .filter { service.isSessionCookieDomain($0.domain) }
            .map {
                SerializableCookie(
                    name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                    expiresDate: $0.expiresDate, isSecure: $0.isSecure, isHTTPOnly: $0.isHTTPOnly
                )
            }

        // localStorage only exists on the player origin's own page.
        var storage: [String: [String: String]] = [:]
        if isPlayerPage(webView.url),
           let json = (try? await webView.evaluateJavaScript(LibraryBridge.storageDumpScript)) as? String,
           let data = json.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let dump = LibraryBridge.parseStorageDump(object, service: service) {
            storage[dump.origin] = dump.entries
        }

        guard !isTornDown else { return }
        viewModel.syncSessionToAgents(service: service, cookies: session, storage: storage)
        if !wasSignedIn, viewModel.serviceSignedIn.contains(service) {
            viewModel.statusMessage = "Signed in to \(service.displayName); session synced to both decks"
        }
    }
}

// MARK: - SwiftUI host

/// Hosts the persistent Library web view of a non-YouTube service (moves it between the inline drawer
/// and the full-height sheet without reloading).
@MainActor
struct ServiceBrowserWebView: NSViewRepresentable {
    let service: StreamingService
    var pane: ServicePane = .library
    let viewModel: StudioViewModel

    func makeNSView(context: Context) -> WebViewHostNSView {
        let host = WebViewHostNSView(frame: .zero)
        host.attach(ServiceLibraryStore.shared.browser(for: service, pane: pane, viewModel: viewModel).webView)
        return host
    }

    func updateNSView(_ host: WebViewHostNSView, context: Context) {
        host.attach(ServiceLibraryStore.shared.browser(for: service, pane: pane, viewModel: viewModel).webView)
    }

    static func dismantleNSView(_ host: WebViewHostNSView, coordinator: ()) {
        // The browser (and its web view) outlives the view; the store releases it when the tab is removed.
    }
}
