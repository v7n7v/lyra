import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

public enum YTMusicPane: String, CaseIterable, Sendable {
    case library
    case search
}

private enum YTMusicLayoutMode: String, CaseIterable, Identifiable {
    case split = "Split"
    case library = "Library"
    case search = "Search"

    var id: String { rawValue }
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
        config.userContentController.addUserScript(quickLoadScript)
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

    private static var quickLoadScript: WKUserScript {
        let source = """
        (() => {
          if (location.hostname !== 'music.youtube.com') return;
          if (window.__lyraInjected) return;
          window.__lyraInjected = true;

          const style = document.createElement('style');
          style.textContent = `
            .gd-hover-actions {
              display: inline-flex;
              align-items: center;
              gap: 6px;
              margin-left: 8px;
              opacity: 0;
              pointer-events: none;
              transition: opacity 0.14s ease;
              z-index: 20;
            }
            ytmusic-responsive-list-item-renderer:hover .gd-hover-actions,
            ytmusic-list-item-renderer:hover .gd-hover-actions,
            ytmusic-two-row-item-renderer:hover .gd-hover-actions,
            ytmusic-player-bar:hover .gd-hover-actions,
            ytmusic-player-bar .gd-hover-actions {
              opacity: 1;
              pointer-events: auto;
            }
            ytmusic-two-row-item-renderer {
              position: relative;
            }
            ytmusic-two-row-item-renderer .gd-hover-actions {
              position: absolute;
              top: 8px;
              right: 8px;
              margin-left: 0;
            }
            .gd-pill {
              padding: 4px 10px;
              border-radius: 999px;
              font: 600 11px/1 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
              letter-spacing: 0.15px;
              color: rgba(255,255,255,0.95);
              cursor: pointer;
              backdrop-filter: blur(14px);
              -webkit-backdrop-filter: blur(14px);
              transition: transform 0.12s ease, background 0.15s ease;
              border: 1px solid rgba(255,255,255,0.22);
              background: rgba(28, 30, 38, 0.78);
            }
            .gd-pill:hover { transform: scale(1.05); }
            .gd-pill-a {
              border-color: rgba(122, 184, 250, 0.52);
              background: rgba(122, 184, 250, 0.24);
            }
            .gd-pill-b {
              border-color: rgba(235, 184, 122, 0.52);
              background: rgba(235, 184, 122, 0.24);
            }
            #gd-context-menu {
              position: fixed;
              z-index: 2147483647;
              min-width: 210px;
              padding: 6px;
              border-radius: 14px;
              background: rgba(24, 26, 34, 0.88);
              border: 1px solid rgba(255, 255, 255, 0.22);
              backdrop-filter: blur(24px);
              -webkit-backdrop-filter: blur(24px);
              box-shadow: 0 14px 36px rgba(0, 0, 0, 0.52);
              color: #fff;
              font: 500 12.5px/1.2 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
              display: none;
            }
            .gd-ctx-header {
              padding: 5px 10px 7px;
              font-size: 11px;
              font-weight: 600;
              color: rgba(255,255,255,0.58);
              border-bottom: 1px solid rgba(255,255,255,0.10);
              margin-bottom: 4px;
              max-width: 230px;
              overflow: hidden;
              text-overflow: ellipsis;
              white-space: nowrap;
            }
            .gd-ctx-item {
              display: flex;
              align-items: center;
              justify-content: space-between;
              width: 100%;
              padding: 7px 10px;
              border: none;
              border-radius: 9px;
              background: transparent;
              color: rgba(255,255,255,0.94);
              font: inherit;
              text-align: left;
              cursor: pointer;
            }
            .gd-ctx-item:hover {
              background: rgba(255, 255, 255, 0.14);
            }
            .gd-ctx-sep {
              height: 1px;
              background: rgba(255,255,255,0.10);
              margin: 4px 6px;
            }
          `;
          (document.head || document.documentElement).appendChild(style);

          const ROW_SELECTOR = 'ytmusic-responsive-list-item-renderer, ytmusic-list-item-renderer, ytmusic-two-row-item-renderer, ytmusic-player-bar';

          function videoIDFrom(root){
            if (!root) return null;
            const link = root.querySelector('a[href*="watch?v="], a[href*="youtu.be/"]');
            let href = link && link.href ? link.href : '';
            if (!href && root.tagName === 'YTMUSIC-PLAYER-BAR') {
              href = location.href;
            }
            if (!href) return null;
            const m = href.match(/[?&]v=([A-Za-z0-9_-]{11})/) || href.match(/youtu\\.be\\/([A-Za-z0-9_-]{11})/);
            return m ? m[1] : null;
          }

          function meta(root){
            const scope = root || document.querySelector('ytmusic-player-bar') || document;
            const titleEl = scope.querySelector('.title, yt-formatted-string.title, [class*="title"]');
            const textOf = el => (el && (el.textContent || '').trim()) || '';
            const rootText = textOf(scope);
            const artist = textOf(scope.querySelector('.byline, .subtitle, [class*="byline"], [class*="artist"]'));
            return {
              title: textOf(titleEl) || rootText.split('\\n')[0] || document.title || 'YouTube Track',
              artist
            };
          }

          function artwork(root){
            const img = (root && root.querySelector('img')) || document.querySelector('ytmusic-player-bar img, img[src*="ytimg"], img[src*="googleusercontent"]');
            return img && img.src ? img.src : '';
          }

          function lyraPayloadURL(id, m, art){
            return 'lyra://load?v=' + encodeURIComponent(id) +
              '&title=' + encodeURIComponent(m.title || 'YouTube Track') +
              '&artist=' + encodeURIComponent(m.artist || '') +
              '&art=' + encodeURIComponent(art || '');
          }

          function triggerLoad(deck, root, autoPlay){
            const liveID = videoIDFrom(root);
            if (!liveID) return;
            const liveMeta = meta(root);
            const previewMedia = document.querySelector('video, audio');
            if (previewMedia && !previewMedia.paused) { previewMedia.pause(); }
            const payload = {
              action: 'load',
              deck,
              videoID: liveID,
              title: liveMeta.title,
              artist: liveMeta.artist,
              artworkURL: artwork(root)
            };
            if (typeof autoPlay === 'boolean') {
              payload.autoPlay = autoPlay;
            }
            window.webkit.messageHandlers.lyra.postMessage(payload);
          }

          let ctxMenu = null;
          function closeContextMenu(){
            if (ctxMenu) ctxMenu.style.display = 'none';
          }

          function ensureContextMenu(){
            if (ctxMenu) return ctxMenu;
            ctxMenu = document.createElement('div');
            ctxMenu.id = 'gd-context-menu';
            document.body.appendChild(ctxMenu);
            document.addEventListener('click', closeContextMenu);
            document.addEventListener('scroll', closeContextMenu, true);
            document.addEventListener('keydown', (e) => {
              if (e.key === 'Escape') closeContextMenu();
            });
            return ctxMenu;
          }

          function openContextMenu(x, y, root){
            const id = videoIDFrom(root);
            if (!id) return false;
            const m = meta(root);
            const menu = ensureContextMenu();
            menu.innerHTML = '';

            const header = document.createElement('div');
            header.className = 'gd-ctx-header';
            header.textContent = m.title || 'YouTube Music Track';
            menu.appendChild(header);

            const items = [
              { label: 'Load on Deck 1', fn: () => triggerLoad('A', root, false) },
              { label: 'Load on Deck 2', fn: () => triggerLoad('B', root, false) },
              { label: 'Load & Play on Deck 1', fn: () => triggerLoad('A', root, true) },
              { label: 'Load & Play on Deck 2', fn: () => triggerLoad('B', root, true) },
              { label: 'Add to Queue', fn: () => { const info = queueRowInfo(root, null); if (info) postQueueItems([info], ''); } }
            ];
            for (const item of items) {
              const btn = document.createElement('button');
              btn.className = 'gd-ctx-item';
              btn.textContent = item.label;
              btn.onclick = (e) => {
                e.stopPropagation();
                closeContextMenu();
                item.fn();
              };
              menu.appendChild(btn);
            }

            const sep = document.createElement('div');
            sep.className = 'gd-ctx-sep';
            menu.appendChild(sep);

            const copyBtn = document.createElement('button');
            copyBtn.className = 'gd-ctx-item';
            copyBtn.textContent = 'Copy Link';
            copyBtn.onclick = (e) => {
              e.stopPropagation();
              closeContextMenu();
              const ytURL = 'https://music.youtube.com/watch?v=' + id;
              window.webkit.messageHandlers.lyra.postMessage({ action: 'copyLink', url: ytURL });
              if (navigator.clipboard && navigator.clipboard.writeText) {
                navigator.clipboard.writeText(ytURL).catch(() => {});
              }
            };
            menu.appendChild(copyBtn);

            menu.style.display = 'block';
            const rect = menu.getBoundingClientRect();
            const posX = Math.min(x, Math.max(8, window.innerWidth - rect.width - 10));
            const posY = Math.min(y, Math.max(8, window.innerHeight - rect.height - 10));
            menu.style.left = posX + 'px';
            menu.style.top = posY + 'px';
            return true;
          }

          function bindRowInteractions(root){
            if (!root || root.dataset.gdBound === '1') return;
            const id = videoIDFrom(root);
            if (!id) return;
            root.dataset.gdBound = '1';

            // 1. Hover Quick-Load Pills (Deck 1 / Deck 2)
            if (!root.querySelector('.gd-hover-actions')) {
              const wrap = document.createElement('span');
              wrap.className = 'gd-hover-actions';
              for (const spec of [{ deck: 'A', label: 'Deck 1', cls: 'gd-pill gd-pill-a' },
                                   { deck: 'B', label: 'Deck 2', cls: 'gd-pill gd-pill-b' }]) {
                const b = document.createElement('button');
                b.className = spec.cls;
                b.textContent = spec.label;
                b.title = 'Load (Cued) on ' + spec.label;
                b.addEventListener('click', (e) => {
                  e.stopPropagation();
                  e.preventDefault();
                  triggerLoad(spec.deck, root, null);
                });
                wrap.appendChild(b);
              }
              root.appendChild(wrap);
            }

            // 2. Right-Click Context Menu
            root.addEventListener('contextmenu', (e) => {
              if (openContextMenu(e.clientX, e.clientY, root)) {
                e.preventDefault();
                e.stopPropagation();
              }
            });

            // 3. Drag-and-Drop Support
            root.setAttribute('draggable', 'true');
            root.addEventListener('dragstart', (e) => {
              const liveID = videoIDFrom(root) || id;
              const m = meta(root);
              const payload = lyraPayloadURL(liveID, m, artwork(root));
              if (e.dataTransfer) {
                e.dataTransfer.effectAllowed = 'copy';
                e.dataTransfer.setData('text/uri-list', payload);
                e.dataTransfer.setData('text/plain', payload);
              }
              window.webkit.messageHandlers.lyra.postMessage({
                action: 'dragStart',
                title: m.title || 'YouTube Track'
              });
            });
            root.addEventListener('dragend', () => {
              window.webkit.messageHandlers.lyra.postMessage({ action: 'dragEnd' });
            });
          }

          // ---- Queue import (Phase B / B2) -------------------------------------
          const QUEUE_MAX = 500;
          const NOT_AN_ARTIST = /^(song|video|single|album|ep|playlist|artist|episode|podcast)$/i;
          const PLAY_COUNT = /^[\\d.,]+[KMB]?\\s+(plays|views)$/i;

          function parseDuration(text){
            const m = (text || '').trim().match(/^(?:(\\d{1,2}):)?(\\d{1,2}):(\\d{2})$/);
            if (!m) return null;
            return parseInt(m[1] || '0', 10) * 3600 + parseInt(m[2], 10) * 60 + parseInt(m[3], 10);
          }

          function queueTextOf(el){
            return (el && (el.textContent || '').trim()) || '';
          }

          function pageHeaderInfo(){
            const h = document.querySelector('ytmusic-responsive-header-renderer, ytmusic-detail-header-renderer, ytmusic-immersive-header-renderer, ytmusic-editable-playlist-detail-header-renderer');
            if (!h) return { title: '', artist: '', art: '' };
            const img = h.querySelector('img');
            return {
              title: queueTextOf(h.querySelector('h1 yt-formatted-string, h1, .title')),
              artist: queueTextOf(h.querySelector('a[href*="channel/"]')),
              art: img && img.src && img.src.indexOf('https://') === 0 ? img.src : ''
            };
          }

          // One queue entry for a row; null when the row has no playable video.
          function queueRowInfo(row, albumHeader){
            const videoID = videoIDFrom(row);
            if (!videoID) return null;
            const titleEl = row.querySelector('.title-column yt-formatted-string.title, .title-column .title, yt-formatted-string.title, .title');
            const title = queueTextOf(titleEl) || meta(row).title;

            // Playlists have an Artist and an Album column; search rows have one "Song • Artist • Album • 3:45" line.
            let artist = '';
            let durationSeconds = null;
            const secondary = row.querySelectorAll('.secondary-flex-columns yt-formatted-string, .secondary-flex-columns .byline');
            secondary.forEach((el, index) => {
              queueTextOf(el).split('\\u2022').map(s => s.trim()).filter(Boolean).forEach(part => {
                const d = parseDuration(part);
                if (d !== null) { if (durationSeconds === null) durationSeconds = d; return; }
                if (index === 0 && !artist && !NOT_AN_ARTIST.test(part) && !PLAY_COUNT.test(part)) artist = part;
              });
            });
            if (durationSeconds === null) {
              durationSeconds = parseDuration(queueTextOf(row.querySelector('.fixed-columns yt-formatted-string, .fixed-column, yt-formatted-string.fixed-column')));
            }
            if (!artist && albumHeader) artist = albumHeader.artist;

            const img = row.querySelector('img');
            let artworkURL = img && img.src && img.src.indexOf('https://') === 0 ? img.src : '';
            if (!artworkURL && albumHeader) artworkURL = albumHeader.art;
            if (!artworkURL) artworkURL = 'https://i.ytimg.com/vi/' + videoID + '/hqdefault.jpg';
            return { videoID, title, artist, durationSeconds, artworkURL };
          }

          function postQueueItems(items, source){
            window.webkit.messageHandlers.lyra.postMessage({ action: 'queueItems', source: source || '', items });
          }

          function isQueueablePage(){
            const p = location.pathname;
            return p === '/playlist' || p === '/library/songs' || /^\\/browse\\/(MPRE|VL|OLAK)/.test(p);
          }

          // Called from Swift (the "Queue Playlist" button). Scrolls the page so lazily loaded
          // rows appear, collects up to QUEUE_MAX tracks, then posts them back through the bridge.
          // Returns true when a scan started.
          window.__lyraQueuePage = function(){
            if (location.hostname !== 'music.youtube.com' || !isQueueablePage() || window.__lyraQueueBusy) return false;
            window.__lyraQueueBusy = true;
            (async () => {
              try {
                const header = pageHeaderInfo();
                const albumHeader = /^\\/browse\\/MPRE/.test(location.pathname) ? header : null;
                const seen = new Map();
                let stable = 0;
                let lastCount = -1;
                let firstRow = null;
                for (let pass = 0; pass < 40 && seen.size < QUEUE_MAX && stable < 3; pass++) {
                  let lastRow = null;
                  document.querySelectorAll('ytmusic-responsive-list-item-renderer').forEach(row => {
                    firstRow = firstRow || row;
                    lastRow = row;
                    if (seen.size >= QUEUE_MAX) return;
                    const info = queueRowInfo(row, albumHeader);
                    if (info && !seen.has(info.videoID)) seen.set(info.videoID, info);
                  });
                  stable = seen.size === lastCount ? stable + 1 : 0;
                  lastCount = seen.size;
                  if (lastRow && stable < 3 && seen.size < QUEUE_MAX) {
                    lastRow.scrollIntoView({ block: 'end' });
                    await new Promise(resolve => setTimeout(resolve, 450));
                  }
                }
                if (firstRow) firstRow.scrollIntoView({ block: 'start' });
                postQueueItems(Array.from(seen.values()), header.title);
              } catch (err) {
                postQueueItems([], '');
              } finally {
                window.__lyraQueueBusy = false;
              }
            })();
            return true;
          };
          // ----------------------------------------------------------------------

          function scan(){
            if (location.hostname !== 'music.youtube.com') return;
            document.querySelectorAll(ROW_SELECTOR).forEach(bindRowInteractions);
          }

          let scanTimer = null;
          function scheduleScan(){
            if (scanTimer) clearTimeout(scanTimer);
            scanTimer = setTimeout(() => {
              scanTimer = null;
              scan();
            }, 250);
          }

          new MutationObserver(scheduleScan).observe(document.documentElement, { childList: true, subtree: true });
          scan();
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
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
            viewModel?.statusMessage = "Scanning page for tracks…"
            webView.evaluateJavaScript("window.__lyraQueuePage ? window.__lyraQueuePage() : false") { [weak self] result, _ in
                let started = (result as? Bool) == true
                Task { @MainActor [weak self] in
                    if !started { self?.viewModel?.statusMessage = "Open a YouTube Music playlist or album first, then Queue Playlist" }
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
                  message.frameInfo.isMainFrame,
                  origin.protocol == "https", origin.host == "music.youtube.com",
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }

            switch action {
            case "load":
                guard let videoID = body["videoID"] as? String, !videoID.isEmpty else { return }
                let deck: DeckID = (body["deck"] as? String) == "B" ? .b : .a
                let autoPlay = body["autoPlay"] as? Bool
                viewModel?.loadYouTubeTrack(
                    deck: deck,
                    videoID: videoID,
                    title: body["title"] as? String ?? "YouTube Track",
                    artist: body["artist"] as? String ?? "",
                    artworkURL: (body["artworkURL"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    autoPlay: autoPlay
                )

            case "dragStart":
                viewModel?.draggedTrackTitle = body["title"] as? String ?? "YouTube Track"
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
                if let urlString = body["url"] as? String, !urlString.isEmpty {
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
                viewModel?.statusMessage = "Synced YouTube Music login to decks"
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
                viewModel?.statusMessage = "Signed in to YouTube Music & synced to decks"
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

/// Slim bottom crate dock, expandable drawer, or full-height 2-pane YT Music Crate & Sign-In sheet.
@MainActor
public struct LibraryDrawerView: View {
    @ObservedObject public var viewModel: StudioViewModel
    public var isFullOverlay: Bool = false
    @ObservedObject private var queue: QueueModel

    @State private var pasteText = ""
    @State private var localSearchText = ""
    @State private var ytSearchQuery = ""
    @State private var layoutMode: YTMusicLayoutMode = .split
    /// Split / Library / Search for the Apple Music and Spotify crates (shared by both services).
    @State private var serviceLayoutMode: YTMusicLayoutMode = .split
    @State private var libraryCommand: WebCommand?
    @State private var searchCommand: WebCommand?
    @State private var dropTargetedA = false
    @State private var dropTargetedB = false

    public init(viewModel: StudioViewModel, isFullOverlay: Bool = false) {
        self.viewModel = viewModel
        self.isFullOverlay = isFullOverlay
        self.queue = viewModel.queue
    }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    public var body: some View {
        VStack(spacing: 10) {
            if isFullOverlay || viewModel.isLibraryExpanded {
                expandedHeader
                GeometryReader { proxy in
                    // Never squeeze the web crate into a sliver (YouTube's own
                    // player bar would overlap its header); offer the full crate instead.
                    if isFullOverlay || proxy.size.height >= Self.minimumCrateHeight {
                        Group {
                            switch viewModel.selectedLibraryTab {
                            case .youtubeMusic: youTubeTab
                            case .service(let service): serviceTab(service)
                            case .localFiles: localTab
                            case .history: historyTab
                            case .queue:
                                QueuePanelView(
                                    viewModel: viewModel,
                                    nowPlayingA: viewModel.deckA.track?.id,
                                    nowPlayingB: viewModel.deckB.track?.id
                                )
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    } else {
                        notEnoughRoomBar
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                collapsedDock
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isFullOverlay || viewModel.isLibraryExpanded ? 12 : 9)
        .hardwarePanel(
            tint: nil,
            cornerRadius: isFullOverlay ? 26 : 22,
            glowIntensity: 0.08
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: viewModel.isLibraryExpanded)
        .animation(.easeInOut(duration: 0.18), value: viewModel.isDraggingYouTubeTrack)
    }

    private static let minimumCrateHeight: CGFloat = 240

    private var notEnoughRoomBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.expand.vertical")
                .foregroundStyle(.secondary)
            Text("Make the window taller to browse here, or open the full crate.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.showFullLibrarySheet = true
                }
            } label: {
                Label("Open Crate", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: false, cornerRadius: 9)
        }
        .padding(.horizontal, 4)
        .frame(height: 40)
    }

    // MARK: - Slim Floating Bottom Dock (Collapsed State)

    private var collapsedDock: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    viewModel.isLibraryExpanded = true
                }
            } label: {
                Label("Library", systemImage: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
            }
            .buttonStyle(.plain)
            .hardwarePill(tint: nil, interactive: true)

            ViewThatFits(in: .horizontal) {
                dockTabs(compact: false)
                dockTabs(compact: true)
            }

            Spacer()

            Text(crateSummary)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.showFullLibrarySheet = true
                }
            } label: {
                Label("Open Full Crate", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 34)
            }
            .buttonStyle(.plain)
            .hardwarePill(tint: theme.deckA.opacity(0.16), interactive: true)
        }
    }

    /// The dock's tab buttons. `compact` shows service tabs as icons only so three services still fit.
    private func dockTabs(compact: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(viewModel.libraryTabItems(queueLabel: queueTabLabel)) { item in
                dockTabButton(item, iconOnly: compact && item.tab.streamingService != nil)
            }
            ServicesAddMenu(viewModel: viewModel)
        }
    }

    private func dockTabButton(_ item: LibraryTabItem, iconOnly: Bool) -> some View {
        let isSelected = viewModel.selectedLibraryTab == item.tab
        return Button {
            viewModel.selectedLibraryTab = item.tab
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                viewModel.isLibraryExpanded = true
            }
        } label: {
            Group {
                if iconOnly {
                    Image(systemName: item.symbol)
                } else {
                    Label(item.title, systemImage: item.symbol)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, iconOnly ? 10 : 12)
            .frame(height: 34)
        }
        .buttonStyle(.plain)
        .hardwarePill(tint: isSelected ? Color.white.opacity(0.14) : nil, interactive: true)
        .help(item.title)
    }

    private var crateSummary: String {
        let localCount = viewModel.localLibraryFiles.count
        let historyCount = viewModel.history.count
        return "\(localCount) Local • \(historyCount) History • \(queue.upcoming.count) Queued"
    }

    private var queueTabLabel: String {
        let queued = queue.upcoming.count
        return queued > 0 ? "Queue \(queued)" : "Queue"
    }

    // MARK: - Expanded / Full Overlay Header

    /// True while a non-YouTube service tab is selected (the header's YouTube sign-in wording doesn't apply).
    private var headerServiceIsNotYouTube: Bool {
        if let service = viewModel.selectedLibraryTab.streamingService { return service != .youtubeMusic }
        return false
    }

    private var expandedHeader: some View {
        HStack(spacing: 12) {
            if isFullOverlay {
                Label(
                    (viewModel.isYouTubeSignedIn || headerServiceIsNotYouTube) ? "Music Crate" : "Music Crate & YouTube Sign-In",
                    systemImage: "music.note.list"
                )
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .hardwarePill(tint: nil, interactive: false)
            } else {
                Button {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        viewModel.isLibraryExpanded = false
                    }
                } label: {
                    Label("Collapse", systemImage: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
            }

            LibraryTabBar(viewModel: viewModel, queueLabel: queueTabLabel)

            Spacer()

            if isFullOverlay {
                Button {
                    if let service = viewModel.selectedLibraryTab.streamingService, service != .youtubeMusic {
                        // A service tab: copy its session (cookies + storage) to both decks.
                        ServiceLibraryStore.shared.browser(for: service, viewModel: viewModel).scheduleSessionCapture()
                        viewModel.statusMessage = "\(service.displayName) crate updated; syncing login to Deck A & Deck B"
                    } else {
                        libraryCommand = .syncCookies
                        viewModel.statusMessage = viewModel.isYouTubeSignedIn
                            ? "YouTube Music crate updated"
                            : "Synced YouTube Music login to Deck A & Deck B"
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                } label: {
                    Label(
                        (viewModel.isYouTubeSignedIn || headerServiceIsNotYouTube) ? "Done" : "Done & Sync Login to Decks",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: StudioPalette.emerald.opacity(0.28), interactive: true)
            } else {
                Button {
                    // Stay on the current service tab; other tabs open the YouTube Music crate as before.
                    if viewModel.selectedLibraryTab.streamingService == nil {
                        viewModel.selectedLibraryTab = .youtubeMusic
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = true
                    }
                } label: {
                    Label(
                        (viewModel.isYouTubeSignedIn || headerServiceIsNotYouTube) ? "Expand Crate" : "Sign In / Expand",
                        systemImage: "arrow.up.left.and.arrow.down.right"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: theme.deckA.opacity(0.16), interactive: true)
            }
        }
    }

    // MARK: - Streaming service crate (Apple Music, Spotify)

    /// The pane the toolbar's navigation buttons act on: Search when only Search is shown, else Library.
    private func serviceBrowser(_ service: StreamingService) -> ServiceLibraryBrowser {
        ServiceLibraryStore.shared.browser(for: service, pane: serviceLayoutMode == .search ? .search : .library,
                                           viewModel: viewModel)
    }

    private func servicePane(_ service: StreamingService, _ pane: ServicePane) -> some View {
        ServiceBrowserWebView(service: service, pane: pane, viewModel: viewModel)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            )
    }

    @ViewBuilder
    private func serviceTab(_ service: StreamingService) -> some View {
        if !viewModel.settings.enabledServices.contains(service) {
            // The service was removed while its tab was selected: fall back to YouTube Music.
            Color.clear.onAppear { viewModel.selectedLibraryTab = .youtubeMusic }
        } else {
            VStack(spacing: 8) {
                serviceToolbar(service)

                if isFullOverlay || viewModel.isDraggingYouTubeTrack {
                    dropZoneStrip
                }

                if !isFullOverlay && viewModel.showFullLibrarySheet {
                    VStack(spacing: 8) {
                        Image(systemName: service.symbolName)
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("\(service.displayName) is open in the full-height crate sheet")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
                } else {
                    // Same split as the YouTube Music crate: browse (left) and search (right).
                    GeometryReader { geo in
                        HStack(spacing: 10) {
                            if serviceLayoutMode != .search {
                                servicePane(service, .library)
                                    .frame(width: serviceLayoutMode == .split ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width,
                                           height: geo.size.height)
                            }
                            if serviceLayoutMode != .library {
                                servicePane(service, .search)
                                    .frame(width: serviceLayoutMode == .split ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width,
                                           height: geo.size.height)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func serviceToolbar(_ service: StreamingService) -> some View {
        HStack(spacing: 8) {
            Label(service.displayName, systemImage: service.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 4)

            HardwareSegmented(
                selection: $serviceLayoutMode,
                options: YTMusicLayoutMode.allCases.map { (value: $0, label: $0.rawValue) },
                height: 22
            )
            .frame(width: 170)

            navButton("chevron.left") { serviceBrowser(service).goBack() }
            navButton("chevron.right") { serviceBrowser(service).goForward() }
            navButton("arrow.clockwise") { serviceBrowser(service).reload() }
            navButton("house") { serviceBrowser(service).goHome() }

            ServiceAccountMenu(viewModel: viewModel, service: service)

            Group {
                if serviceLayoutMode == .split {
                    Menu {
                        Button("From Library Pane") {
                            ServiceLibraryStore.shared.browser(for: service, pane: .library, viewModel: viewModel).requestQueuePlaylist()
                        }
                        Button("From Search Pane") {
                            ServiceLibraryStore.shared.browser(for: service, pane: .search, viewModel: viewModel).requestQueuePlaylist()
                        }
                    } label: {
                        Label("Queue Playlist", systemImage: "text.badge.plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    Button {
                        serviceBrowser(service).requestQueuePlaylist()
                    } label: {
                        Label("Queue Playlist", systemImage: "text.badge.plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                    }
                    .buttonStyle(.plain)
                }
            }
            .hardwarePill(tint: nil, interactive: true)
            .help("Add every track of the open \(service.displayName) playlist or album to the queue")

            Spacer(minLength: 4)

            if !viewModel.serviceSignedIn.contains(service) {
                Text("Sign in to browse your library and play on the decks")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - 2-Section YouTube Music Crate (Library + Search)

    private var youTubeTab: some View {
        VStack(spacing: 8) {
            ytCrateToolbar

            if isFullOverlay || viewModel.isDraggingYouTubeTrack {
                dropZoneStrip
            }

            if !isFullOverlay && viewModel.showFullLibrarySheet {
                VStack(spacing: 8) {
                    Image(systemName: "person.badge.key")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text("YouTube Music is open in the full-height crate sheet")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
            } else {
                GeometryReader { geo in
                    HStack(spacing: 10) {
                        if layoutMode != .search {
                            libraryPane
                                .frame(
                                    width: layoutMode == .split ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width,
                                    height: geo.size.height
                                )
                        }
                        if layoutMode != .library {
                            searchPane
                                .frame(
                                    width: layoutMode == .split ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width,
                                    height: geo.size.height
                                )
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var ytCrateToolbar: some View {
        HStack(spacing: 8) {
            HardwareSegmented(
                selection: $layoutMode,
                options: YTMusicLayoutMode.allCases.map { (value: $0, label: $0.rawValue) },
                height: 22
            )
            .frame(width: 200)

            quickSectionPill("Playlists", url: "https://music.youtube.com/library/playlists")
            quickSectionPill("Liked", url: "https://music.youtube.com/playlist?list=LM")
            quickSectionPill("Albums", url: "https://music.youtube.com/library/albums")
            quickSectionPill("Home", url: "https://music.youtube.com")

            if viewModel.isYouTubeSignedIn {
                Menu {
                    Button("Switch Account…") {
                        SharedYTMusicWebStore.shared.setViewModel(viewModel)
                        SharedYTMusicWebStore.shared.openNativeSignInWindow()
                    }
                    Button("Sync Cookies to Decks") {
                        libraryCommand = .syncCookies
                        viewModel.statusMessage = "Synced YouTube Music cookies to decks"
                    }
                } label: {
                    Label("Signed In", systemImage: "checkmark.circle")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .hardwarePill(tint: nil, interactive: true)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
            } else {
                Button {
                    SharedYTMusicWebStore.shared.setViewModel(viewModel)
                    SharedYTMusicWebStore.shared.openNativeSignInWindow()
                } label: {
                    Label("Sign In", systemImage: "person.crop.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: theme.deckA.opacity(0.16), interactive: true)

                Button {
                    libraryCommand = .syncCookies
                    viewModel.statusMessage = "Synced YouTube Music login cookies to decks"
                } label: {
                    Label("Sync Login to Decks", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
            }

            queuePlaylistControl

            Spacer(minLength: 4)

            TextField("Paste YT link…", text: $pasteText)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140, maxWidth: 210)
                .onSubmit { loadPasted(.a) }

            loadButton("→ 1", deck: .a)
            loadButton("→ 2", deck: .b)
        }
    }

    /// "Queue Playlist": asks the page script of the pane showing the playlist / album to send its tracks.
    @ViewBuilder
    private var queuePlaylistControl: some View {
        let label = Label("Queue Playlist", systemImage: "text.badge.plus")
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 32)
        if layoutMode == .split {
            Menu {
                Button("From Library Pane") { queuePlaylist(from: .library) }
                Button("From Search Pane") { queuePlaylist(from: .search) }
            } label: {
                label.hardwarePill(tint: nil, interactive: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .help("Add every track of the open playlist or album to the queue")
        } else {
            Button {
                queuePlaylist(from: layoutMode == .search ? .search : .library)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .hardwarePill(tint: nil, interactive: true)
            .help("Add every track of the open playlist or album to the queue")
        }
    }

    private func queuePlaylist(from pane: YTMusicPane) {
        let store = SharedYTMusicWebStore.shared
        store.setViewModel(viewModel)
        store.coordinator(for: pane).requestQueueScan()
    }

    private var dropZoneStrip: some View {
        let expandedHeight: CGFloat = viewModel.isDraggingYouTubeTrack ? 46 : 34
        return HStack(spacing: 10) {
            deckDropZone(
                deck: .a,
                title: viewModel.isDraggingYouTubeTrack
                    ? "Drop \"\(viewModel.draggedTrackTitle)\" to Load Deck 1 (A)"
                    : "Drop Track Here → Deck 1 (A)",
                isTargeted: $dropTargetedA
            )
            deckDropZone(
                deck: .b,
                title: viewModel.isDraggingYouTubeTrack
                    ? "Drop \"\(viewModel.draggedTrackTitle)\" to Load Deck 2 (B)"
                    : "Drop Track Here → Deck 2 (B)",
                isTargeted: $dropTargetedB
            )
        }
        .frame(height: expandedHeight)
    }

    private func deckDropZone(deck: DeckID, title: String, isTargeted: Binding<Bool>) -> some View {
        let accent = theme.accent(for: deck)
        return HStack(spacing: 6) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 11.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isTargeted.wrappedValue ? .primary : .secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isTargeted.wrappedValue ? accent.opacity(0.24) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted.wrappedValue ? accent.opacity(0.85) : Color.white.opacity(0.16),
                    style: StrokeStyle(lineWidth: isTargeted.wrappedValue ? 1.5 : 1, dash: [5, 4])
                )
        )
        .onDrop(of: [.url, .plainText], isTargeted: isTargeted) { providers in
            handleYouTubeDrop(providers, deck: deck)
        }
    }

    private var libraryPane: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Label("Your Library", systemImage: "books.vertical")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                navButton("chevron.left") { libraryCommand = .back }
                navButton("chevron.right") { libraryCommand = .forward }
                navButton("arrow.clockwise") { libraryCommand = .reload }
                navButton("house") { libraryCommand = .loadURL("https://music.youtube.com/library") }
            }
            .padding(.horizontal, 4)

            YTMusicBrowserWebView(viewModel: viewModel, pane: .library, command: $libraryCommand)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
        }
    }

    private var searchPane: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Label("Search Any Song", systemImage: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                TextField("Search any song, artist, or remix…", text: $ytSearchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submitYouTubeSearch() }

                Button {
                    submitYouTubeSearch()
                } label: {
                    Text("Search")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: theme.deckA.opacity(0.18), interactive: true)

                navButton("chevron.left") { searchCommand = .back }
                navButton("chevron.right") { searchCommand = .forward }
            }
            .padding(.horizontal, 4)

            YTMusicBrowserWebView(viewModel: viewModel, pane: .search, command: $searchCommand)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
        }
    }

    private func submitYouTubeSearch() {
        let trimmed = ytSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            searchCommand = .loadURL("https://music.youtube.com/search")
            return
        }
        searchCommand = .loadURL("https://music.youtube.com/search?q=\(encoded)")
    }

    private func quickSectionPill(_ title: String, url: String) -> some View {
        Button(title) {
            if layoutMode == .search { layoutMode = .split }
            libraryCommand = .loadURL(url)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .hardwarePill(tint: nil, interactive: true)
        .buttonStyle(.plain)
    }

    private func navButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .hardwarePill(tint: nil, interactive: true)
    }

    private func loadButton(_ title: String, deck: DeckID) -> some View {
        let accent = theme.accent(for: deck)
        return Button(title) { loadPasted(deck) }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .hardwarePill(tint: accent.opacity(0.18), interactive: true)
            .buttonStyle(.plain)
            .disabled(Self.videoID(from: pasteText) == nil)
    }

    private func loadPasted(_ deck: DeckID) {
        guard let videoID = Self.videoID(from: pasteText) else { return }
        viewModel.loadYouTubeTrack(
            deck: deck, videoID: videoID, title: "YouTube Track", artist: "",
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg", autoPlay: nil
        )
    }

    static func videoID(from text: String) -> String? {
        StudioViewModel.extractYouTubeVideoID(from: text)
    }

    private func handleYouTubeDrop(_ providers: [NSItemProvider], deck: DeckID) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let text = Self.extractString(from: item)
                    guard let text else { return }
                    Task { @MainActor in
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text = Self.extractString(from: item)
                    guard let text else { return }
                    Task { @MainActor in
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                    }
                }
            }
        }
        return handled
    }

    nonisolated private static func extractString(from item: NSSecureCoding?) -> String? {
        if let url = item as? URL { return url.absoluteString }
        if let str = item as? String { return str }
        if let data = item as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }

    // MARK: - Local Files

    private var localTab: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
                    if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
                } label: {
                    Label("Add Folder / Files", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)

                TextField("Search local tracks…", text: $localSearchText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    QueueIntake.addLocal(filteredLocalFiles, to: viewModel)
                } label: {
                    Label("Queue All", systemImage: "text.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
                .disabled(filteredLocalFiles.isEmpty)
                Spacer()
                Text("\(filteredLocalFiles.count) tracks")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if filteredLocalFiles.isEmpty {
                ContentUnavailableView(
                    "No Local Tracks",
                    systemImage: "music.note.list",
                    description: Text("Add files or drop audio here (MP3 / WAV / FLAC / M4A / AIFF / AAC).")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredLocalFiles, id: \.self) { url in
                    HStack(spacing: 12) {
                        Image(systemName: "waveform")
                            .foregroundStyle(theme.deckA)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.deletingPathExtension().lastPathComponent)
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(url.path)
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        localQueuePill(url: url)
                        localLoadPill("→ Deck A", deck: .a, url: url)
                        localLoadPill("→ Deck B", deck: .b, url: url)
                    }
                    .contextMenu {
                        Button("Add to Queue") { QueueIntake.addLocal([url], to: viewModel) }
                        Divider()
                        Button("Load on Deck A") { viewModel.loadLocalFile(deck: .a, url: url) }
                        Button("Load on Deck B") { viewModel.loadLocalFile(deck: .b, url: url) }
                    }
                    .listRowBackground(Color.white.opacity(0.03))
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers)
        }
    }

    private var filteredLocalFiles: [URL] {
        localSearchText.isEmpty
            ? viewModel.localLibraryFiles
            : viewModel.localLibraryFiles.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(localSearchText) }
    }

    private func localQueuePill(url: URL) -> some View {
        Button {
            QueueIntake.addLocal([url], to: viewModel)
        } label: {
            Label("Queue", systemImage: "plus")
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 11)
                .frame(height: 34)
        }
        .buttonStyle(.plain)
        .hardwarePill(tint: nil, interactive: true)
        .help("Add to the end of the queue")
    }

    private func localLoadPill(_ title: String, deck: DeckID, url: URL) -> some View {
        Button(title) { viewModel.loadLocalFile(deck: deck, url: url) }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 11)
            .frame(height: 34)
            .hardwarePill(tint: theme.accent(for: deck).opacity(0.16), interactive: true)
            .buttonStyle(.plain)
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in viewModel.addLocalFiles([url]) }
            }
        }
        return handled
    }

    // MARK: - Mix History

    private var historyTab: some View {
        Group {
            if viewModel.history.isEmpty {
                ContentUnavailableView(
                    "No Mix History Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Tracks you play on Deck A or B will appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(viewModel.history) { entry in
                    HStack(spacing: 12) {
                        Text(entry.deck.rawValue)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .hardwarePill(
                                tint: theme.accent(for: entry.deck).opacity(0.16),
                                interactive: false
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.track.title.isEmpty ? "Unknown Track" : entry.track.title)
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(entry.track.artist)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(entry.playedAt, style: .time)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        localHistoryPill("→ Deck A", deck: .a, entry: entry)
                        localHistoryPill("→ Deck B", deck: .b, entry: entry)
                    }
                    .listRowBackground(Color.white.opacity(0.03))
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func localHistoryPill(_ title: String, deck: DeckID, entry: MixHistoryEntry) -> some View {
        Button(title) { reload(entry, to: deck) }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 11)
            .frame(height: 34)
            .hardwarePill(tint: theme.accent(for: deck).opacity(0.16), interactive: true)
            .buttonStyle(.plain)
    }

    private func reload(_ entry: MixHistoryEntry, to deck: DeckID) {
        switch entry.track.source {
        case .youtubeMusic(let videoID, _):
            viewModel.loadYouTubeTrack(
                deck: deck, videoID: videoID, title: entry.track.title,
                artist: entry.track.artist, artworkURL: entry.track.artworkURL, autoPlay: nil
            )
        case .localFile(let path):
            viewModel.loadLocalFile(deck: deck, url: URL(fileURLWithPath: path), autoPlay: nil)
        case .stream(let service, let trackID, _):
            viewModel.loadStreamTrack(deck: deck, service: service, trackID: trackID, title: entry.track.title,
                                      artist: entry.track.artist, artworkURL: entry.track.artworkURL, autoPlay: nil)
        case .empty:
            break
        }
    }
}

// MARK: - Web command channel

public enum WebCommand: Equatable {
    case back, forward, home, reload, syncCookies
    case loadURL(String)
}

/// Lightweight AppKit container hosting a persistent `WKWebView` without recreating it.
@MainActor
public final class WebViewHostNSView: NSView {
    func attach(_ webView: WKWebView) {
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

// MARK: - YouTube Music browser

/// Hosts a persistent `SharedYTMusicWebStore` `WKWebView` so inline & overlay views
/// seamlessly share the exact YouTube Music / Google Sign-In session with zero reload.
@MainActor
public struct YTMusicBrowserWebView: NSViewRepresentable {
    public var viewModel: StudioViewModel
    public var pane: YTMusicPane
    @Binding public var command: WebCommand?

    public init(viewModel: StudioViewModel, pane: YTMusicPane = .library, command: Binding<WebCommand?>) {
        self.viewModel = viewModel
        self.pane = pane
        self._command = command
    }

    public func makeNSView(context: Context) -> WebViewHostNSView {
        let store = SharedYTMusicWebStore.shared
        store.setViewModel(viewModel)
        let host = WebViewHostNSView(frame: .zero)
        host.attach(store.webView(for: pane))
        return host
    }

    public func updateNSView(_ host: WebViewHostNSView, context: Context) {
        let store = SharedYTMusicWebStore.shared
        store.setViewModel(viewModel)
        let targetWebView = store.webView(for: pane)
        host.attach(targetWebView)

        guard let command else { return }
        Task { @MainActor in
            self.command = nil
        }
        switch command {
        case .back:
            if targetWebView.canGoBack { targetWebView.goBack() }
        case .forward:
            if targetWebView.canGoForward { targetWebView.goForward() }
        case .reload:
            targetWebView.reload()
        case .home:
            let homeURL = pane == .library
                ? "https://music.youtube.com/library"
                : "https://music.youtube.com/search"
            if let url = URL(string: homeURL) {
                targetWebView.load(URLRequest(url: url))
            }
        case .loadURL(let urlString):
            if let url = URL(string: urlString) {
                targetWebView.load(URLRequest(url: url))
            }
        case .syncCookies:
            store.syncCookies()
        }
    }

    public static func dismantleNSView(_ host: WebViewHostNSView, coordinator: ()) {
        // Intentionally preserve SharedYTMusicWebStore.shared WebViews across transitions.
    }
}
