import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The shared streaming web views (YouTube Music panes, sign-in window, bridge coordinator). See docs/plans/overhaul-ownership.md.

public enum YTMusicPane: String, CaseIterable, Sendable {
    case library
    case search
}

/// Persistent singleton store owning both `libraryWebView` and `searchWebView`
/// sharing `WKWebsiteDataStore.default()`, so login and pages persist across inline/sheet switches.
@MainActor
public final class SharedYTMusicWebStore: ObservableObject {
    public static let shared = SharedYTMusicWebStore()

    public let libraryWebView: WKWebView
    public let searchWebView: WKWebView
    public var webView: WKWebView { libraryWebView }

    public let libraryCoordinator: Coordinator
    public let searchCoordinator: Coordinator
    private var didInitialCookieSync = false

    private init() {
        let libraryCoordinator = Coordinator()
        let searchCoordinator = Coordinator()
        self.libraryCoordinator = libraryCoordinator
        self.searchCoordinator = searchCoordinator

        self.libraryWebView = Self.makeWebView(
            coordinator: libraryCoordinator,
            initialURL: "https://music.youtube.com/library"
        )
        self.searchWebView = Self.makeWebView(
            coordinator: searchCoordinator,
            initialURL: "https://music.youtube.com/search"
        )

        libraryCoordinator.webView = libraryWebView
        searchCoordinator.webView = searchWebView
    }

    public func webView(for pane: YTMusicPane) -> WKWebView {
        pane == .library ? libraryWebView : searchWebView
    }

    public func coordinator(for pane: YTMusicPane) -> Coordinator {
        pane == .library ? libraryCoordinator : searchCoordinator
    }

    public func setViewModel(_ viewModel: StudioViewModel) {
        libraryCoordinator.viewModel = viewModel
        searchCoordinator.viewModel = viewModel
        if !didInitialCookieSync {
            didInitialCookieSync = true
            syncCookies()
        }
    }

    public func syncCookies() {
        libraryCoordinator.syncCookies()
    }

    private static func makeWebView(coordinator: Coordinator, initialURL: String) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.userContentController.add(coordinator, name: "lyra")
        config.userContentController.addUserScript(pageKeysScript)
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsMagnification = true

        if let url = URL(string: initialURL) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    public func openNativeSignInWindow() {
        libraryCoordinator.openNativeSignInWindow()
    }

    public func reloadAuthenticatedPanes() {
        libraryWebView.reload()
        searchWebView.reload()
        syncCookies()
    }

    private static var pageKeysScript: WKUserScript {
        WKUserScript(source: ServicePageScripts.libraryScript(for: .youtubeMusic), injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    @MainActor
    public final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
        weak var viewModel: StudioViewModel?
        weak var webView: WKWebView?

        private var popupWindows: [WKWebView: NSWindow] = [:]
        private var signInWindow: NSWindow?
        private var signInWebView: WKWebView?

        /// Asks the page script to collect the playlist / album tracks and send them back as `queueItems`.
        public func requestQueueScan() {
            guard let webView else { return }
            viewModel?.statusMessage = "Reading the songs on this page…"
            webView.evaluateJavaScript("window.__lyraQueuePage ? window.__lyraQueuePage() : false") { [weak self] result, _ in
                let started = (result as? Bool) == true
                Task { @MainActor [weak self] in
                    if !started { self?.viewModel?.statusMessage = "Open a playlist or an album first, then add it to Up next" }
                }
            }
        }

        public func openNativeSignInWindow() {
            if let existing = signInWindow, existing.isVisible {
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate()
                return
            }

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
            config.preferences.javaScriptCanOpenWindowsAutomatically = true

            let rect = NSRect(x: 0, y: 0, width: 520, height: 680)
            let authWebView = WKWebView(frame: rect, configuration: config)
            authWebView.navigationDelegate = self
            authWebView.uiDelegate = self
            authWebView.allowsMagnification = true

            let window = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Sign in — Google / YouTube Music"
            window.isReleasedWhenClosed = false
            window.contentView = authWebView
            window.delegate = self
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()

            self.signInWindow = window
            self.signInWebView = authWebView

            if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2Flibrary") {
                authWebView.load(URLRequest(url: url))
            }
        }

        public func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            // Only accept bridge messages from the YouTube Music page itself.
            let origin = message.frameInfo.securityOrigin
            guard message.name == "lyra",
                  LibraryBridge.isTrustedSender(
                      service: .youtubeMusic, scheme: origin.protocol, host: origin.host,
                      isMainFrame: message.frameInfo.isMainFrame
                  ),
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }

            switch action {
            case "load":
                // Untrusted page data: video ID, text and artwork URL (https only) are validated in LyraCore.
                guard case let .load(deck, videoID, title, artist, artworkURL, autoPlay)? =
                        LibraryBridge.parseYouTubeLibraryLoad(body) else { return }
                viewModel?.loadYouTubeTrack(
                    deck: deck,
                    videoID: videoID,
                    title: title,
                    artist: artist,
                    artworkURL: artworkURL,
                    autoPlay: autoPlay
                )

            case "dragStart":
                let title = QueueImportParser.clean(body["title"] as? String)
                viewModel?.draggedTrackTitle = title.isEmpty ? "YouTube Track" : title
                viewModel?.isDraggingYouTubeTrack = true

            case "dragEnd":
                viewModel?.isDraggingYouTubeTrack = false
                viewModel?.draggedTrackTitle = ""

            case "queueItems":
                // Untrusted page data: validated, capped and de-duplicated before it touches the queue.
                guard let viewModel else { return }
                let items = QueueImportParser.youtubeItems(
                    from: body["items"] as? [Any] ?? [],
                    isValidVideoID: StudioViewModel.isValidYouTubeVideoID
                )
                QueueIntake.add(items, from: QueueImportParser.clean(body["source"] as? String), to: viewModel)

            case "copyLink":
                // Only an https link on YouTube Music's own allow-list reaches the pasteboard.
                if let urlString = LibraryBridge.safeCopyLinkURL(body["url"] as? String, service: .youtubeMusic) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urlString, forType: .string)
                    viewModel?.statusMessage = "Copied YouTube Music link"
                }

            default:
                break
            }
        }

        public func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // Pop-ups exist only for sign-in: at most two at once, and a concrete target must be on YouTube
            // Music's allow-list or a single sign-on provider (same rules as the deck helpers and Library pages).
            let target = navigationAction.request.url
            guard LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: popupWindows.count, target: target) else {
                if let target, popupWindows.count < LibraryBridge.maxSignInPopups {
                    viewModel?.statusMessage = "Blocked pop-up to \(target.host ?? "an unknown site") from YouTube Music"
                }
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
            window.title = "Sign in — Google / YouTube Music"
            window.isReleasedWhenClosed = false
            window.contentView = popup
            window.delegate = self
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()

            popupWindows[popup] = window
            return popup
        }

        /// Main-frame navigation stays on YouTube Music's allow-list. Sign-in pop-ups, the dedicated sign-in
        /// window and a pane that is not on the player page may also reach the single sign-on providers.
        /// Sub-frames (login iframes, captchas) are not restricted.
        public func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            if let target = navigationAction.targetFrame, !target.isMainFrame { return .allow }
            let onPlayerPage: Bool = {
                guard let current = webView.url, current.scheme == "https", let host = current.host else { return false }
                return StreamingService.youtubeMusic.isPlayerOrigin(host: host)
            }()
            let inSignInContext = popupWindows[webView] != nil || webView === signInWebView || !onPlayerPage
            if StreamingService.youtubeMusic.allowsNavigation(to: url, inSignInPopup: inSignInContext) { return .allow }
            viewModel?.statusMessage = "Blocked navigation to \(url.host ?? "an unknown site") from YouTube Music"
            return .cancel
        }

        public func webViewDidClose(_ webView: WKWebView) {
            var closedAuthWindow = false
            if let popupWindow = popupWindows.removeValue(forKey: webView) {
                popupWindow.close()
                closedAuthWindow = true
            }
            if webView === signInWebView {
                signInWindow?.close()
                signInWindow = nil
                signInWebView = nil
                closedAuthWindow = true
            }
            if closedAuthWindow {
                SharedYTMusicWebStore.shared.reloadAuthenticatedPanes()
                viewModel?.statusMessage = "Both decks use your YouTube Music sign-in now"
            } else {
                syncCookies()
            }
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            syncCookies()

            let isPopup = popupWindows[webView] != nil
            let isDedicatedSignIn = (webView === signInWebView)
            if (isPopup || isDedicatedSignIn), webView.url?.host == "music.youtube.com" {
                if let popupWindow = popupWindows.removeValue(forKey: webView) {
                    popupWindow.close()
                }
                if isDedicatedSignIn {
                    signInWindow?.close()
                    signInWindow = nil
                    signInWebView = nil
                }
                SharedYTMusicWebStore.shared.reloadAuthenticatedPanes()
                viewModel?.statusMessage = "Signed in to YouTube Music. Both decks can play it"
            }
        }

        public func windowWillClose(_ notification: Notification) {
            guard let closedWindow = notification.object as? NSWindow else { return }
            if closedWindow === signInWindow {
                signInWindow = nil
                signInWebView = nil
                syncCookies()
                return
            }
            if let key = popupWindows.first(where: { $0.value === closedWindow })?.key {
                popupWindows.removeValue(forKey: key)
                syncCookies()
            }
        }

        func syncCookies() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                let serializable = cookies.map {
                    SerializableCookie(
                        name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                        expiresDate: $0.expiresDate, isSecure: $0.isSecure, isHTTPOnly: $0.isHTTPOnly
                    )
                }
                Task { @MainActor [weak self] in
                    self?.viewModel?.syncCookiesToAgents(serializable)
                    self?.viewModel?.updateYouTubeSignInStatus(from: serializable)
                }
            }
        }
    }
}

/// Lightweight AppKit container hosting a persistent `WKWebView` without recreating it.
@MainActor
public final class WebViewHostNSView: NSView {
    func attach(_ webView: WKWebView) {
        // A pane's slot can change (free crates): drop the web view it showed before. It stays alive in
        // its store and moves to whichever host wants it next.
        for stale in subviews where stale !== webView { stale.removeFromSuperview() }
        guard webView.superview !== self else { return }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}
