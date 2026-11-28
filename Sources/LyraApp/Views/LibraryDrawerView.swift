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
            \(ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS)
          `;
          (document.head || document.documentElement).appendChild(style);

          \(ServicePageScripts.crateAudibleJS)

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

    @State private var localSearchText = ""
    /// Free crates: the per-tab pane layouts, shared by the inline drawer and the full-height sheet.
    @ObservedObject private var crates = CrateLayoutStore.shared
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
                            case .youtubeMusic: crateTab(.youtubeMusic)
                            case .service(let service): crateTab(service)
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
                .onGeometryChange(for: Bool.self) { $0.size.height >= Self.minimumCrateHeight } action: { hasRoom in
                    if !isFullOverlay, viewModel.crateHasRoom != hasRoom { viewModel.crateHasRoom = hasRoom }
                }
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
        .tutorialAnchor(.crate)
    }

    nonisolated private static let minimumCrateHeight: CGFloat = 240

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
                    .padding(.horizontal, 10)
                    .frame(height: 24)
            }
            .buttonStyle(FlatButtonStyle(prominent: true))
        }
        .padding(.horizontal, 4)
        .frame(height: 40)
    }

    // MARK: - Top bar (expanded header and collapsed dock share it)

    /// Collapsed: the same one-row bar as the expanded header, plus a short summary.
    private var collapsedDock: some View { topBar(collapsed: true) }

    private var expandedHeader: some View { topBar(collapsed: false) }

    /// One row: [⌄/⌃] [Streaming · Local Files · History · Queue] … [one / two panes] [⤢ or Done].
    private func topBar(collapsed: Bool) -> some View {
        HStack(spacing: 10) {
            if isFullOverlay {
                Text("Crate")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .padding(.leading, 4)
            } else {
                FlatIconButton(symbol: collapsed ? "chevron.up" : "chevron.down",
                               help: collapsed ? "Show the Library" : "Hide the Library") {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        viewModel.isLibraryExpanded = collapsed
                    }
                }
            }

            LibraryTabBar(viewModel: viewModel, queueLabel: queueTabLabel) { _ in
                guard collapsed else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    viewModel.isLibraryExpanded = true
                }
            }

            Spacer(minLength: 8)

            if collapsed {
                Text(crateSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let tab = viewModel.selectedLibraryTab.streamingService,
                      !(viewModel.showFullLibrarySheet && !isFullOverlay) {
                paneCountToggle(tab)
            }

            if isFullOverlay {
                Button {
                    // Copies the session of every service the crate shows (cookies + storage) to both decks.
                    syncShownLogins()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                } label: {
                    Text("Done")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                }
                .buttonStyle(FlatButtonStyle(prominent: true))
                .help("Close the full crate and copy the logins to both decks")
            } else {
                FlatIconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open the full-height crate") {
                    if viewModel.selectedLibraryTab.streamingService == nil {
                        viewModel.selectedLibraryTab = .youtubeMusic
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = true
                    }
                }
            }
        }
        .frame(height: 28)
    }

    /// One pane or two side by side (one pane keeps the left pane; its service menu picks anything).
    private func paneCountToggle(_ tab: StreamingService) -> some View {
        let layout = crateLayout(tab)
        let isSplit = layout.mode == .split
        return FlatIconButton(symbol: isSplit ? "rectangle" : "rectangle.split.2x1",
                              help: isSplit ? "Show one pane" : "Show two panes side by side") {
            crates.update(tab: tab, enabled: enabledServices) { $0.settingMode(isSplit ? .leftOnly : .split) }
        }
        .tutorialAnchor(.cratePaneToggle)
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

    // MARK: - Free crates (YouTube Music, Apple Music, Spotify)

    private var enabledServices: [StreamingService] { viewModel.settings.enabledServices }

    /// The layout of a crate tab: each of its two panes shows any enabled service's Browse or Search page.
    private func crateLayout(_ tab: StreamingService) -> CrateLayout {
        crates.layout(for: tab, enabled: enabledServices)
    }

    /// "Done" in the full-height sheet: copies the session of every service the crate shows to both decks.
    private func syncShownLogins() {
        guard let tab = viewModel.selectedLibraryTab.streamingService else {
            viewModel.statusMessage = "Synced YouTube Music login to Deck A & Deck B"
            SharedYTMusicWebStore.shared.setViewModel(viewModel)
            SharedYTMusicWebStore.shared.syncCookies()
            return
        }
        let layout = crateLayout(tab)
        for service in layout.visibleServices {
            guard let side = layout.visibleSide(showing: service) else { continue }
            CratePaneBridge.syncLogin(layout.slot(side), viewModel)
        }
        let names = layout.visibleServices.map(\.displayName).joined(separator: " & ")
        viewModel.statusMessage = layout.visibleServices == [.youtubeMusic]
            ? (viewModel.isYouTubeSignedIn ? "YouTube Music crate updated" : "Synced YouTube Music login to Deck A & Deck B")
            : "\(names) crate updated; syncing login to Deck A & Deck B"
    }

    @ViewBuilder
    private func crateTab(_ tab: StreamingService) -> some View {
        if !enabledServices.contains(tab) {
            // The service was removed while its tab was selected: fall back to YouTube Music.
            Color.clear.onAppear { viewModel.selectedLibraryTab = .youtubeMusic }
        } else {
            let layout = crateLayout(tab)
            VStack(spacing: 8) {
                if isFullOverlay || viewModel.isDraggingYouTubeTrack {
                    dropZoneStrip
                }

                if !isFullOverlay && viewModel.showFullLibrarySheet {
                    // The web views live in the full-height sheet right now (a web view has one host).
                    VStack(spacing: 8) {
                        Image(systemName: layout.visibleServices.count == 1 ? layout.visibleServices[0].symbolName : "music.note.list")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("\(layout.visibleServices.map(\.displayName).joined(separator: " & ")) is open in the full-height crate sheet")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
                } else {
                    GeometryReader { geo in
                        let sides = layout.visibleSides
                        let paneWidth = sides.count == 2 ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width
                        HStack(spacing: 10) {
                            // Identified by side, so a pane keeps its web view when the mode or its slot changes.
                            ForEach(sides, id: \.self) { side in
                                cratePane(tab, side: side, layout: layout)
                                    .frame(width: paneWidth, height: geo.size.height)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func cratePane(_ tab: StreamingService, side: CrateSide, layout: CrateLayout) -> some View {
        let slot = layout.slot(side)
        return GeometryReader { geo in
            VStack(spacing: 6) {
                CratePaneHeader(
                    viewModel: viewModel,
                    slot: slot,
                    width: geo.size.width,
                    enabled: enabledServices,
                    onService: { service in
                        crates.update(tab: tab, enabled: enabledServices) {
                            $0.settingService(service, on: side, enabled: enabledServices)
                        }
                    },
                    onPage: { page in
                        crates.update(tab: tab, enabled: enabledServices) {
                            $0.settingPage(page, on: side, enabled: enabledServices)
                        }
                    }
                )
                .padding(.horizontal, 4)

                CratePaneWebView(slot: slot, viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
            }
        }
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
            HStack(spacing: 6) {
                FlatTextButton(title: "Add Files", symbol: "plus", help: "Add audio files or a folder") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
                    if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
                }

                FlatSearchField(prompt: "Search local tracks", text: $localSearchText)
                    .frame(maxWidth: 260)

                FlatTextButton(title: "Queue All", symbol: "text.badge.plus",
                               help: "Add every track shown to the end of the queue") {
                    QueueIntake.addLocal(filteredLocalFiles, to: viewModel)
                }
                .disabled(filteredLocalFiles.isEmpty)
                Spacer()
                Text("\(filteredLocalFiles.count) tracks")
                    .font(.system(size: 11.5, weight: .medium))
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
                            Text(localTitle(url))
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(localSubtitle(url))
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        rowActions(
                            onQueue: { QueueIntake.addLocal([url], to: viewModel) },
                            onLoad: { viewModel.loadLocalFile(deck: $0, url: url) }
                        )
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
        .tutorialAnchor(.localFiles)
    }

    private var filteredLocalFiles: [URL] {
        localSearchText.isEmpty
            ? viewModel.localLibraryFiles
            : viewModel.localLibraryFiles.filter {
                $0.lastPathComponent.localizedCaseInsensitiveContains(localSearchText)
                    || localTitle($0).localizedCaseInsensitiveContains(localSearchText)
            }
    }

    /// The per-row actions shared by Local Files and History: optional Queue, then Deck A / Deck B.
    private func rowActions(onQueue: (() -> Void)? = nil, onLoad: @escaping (DeckID) -> Void) -> some View {
        HStack(spacing: 2) {
            if let onQueue {
                FlatIconButton(symbol: "text.badge.plus", help: "Add to the end of the queue", action: onQueue)
            }
            ForEach([DeckID.a, .b], id: \.self) { deck in
                FlatTextButton(title: "Deck \(deck.rawValue)", tint: theme.accent(for: deck),
                               help: "Load on Deck \(deck.rawValue)") { onLoad(deck) }
            }
        }
    }

    /// A bundled sample shows its real title; any other file its name without the extension.
    private func localTitle(_ url: URL) -> String {
        TutorialSampleLibrary.sample(forFileURL: url)?.title ?? url.deletingPathExtension().lastPathComponent
    }

    /// A bundled sample says what it is (not a path inside Lyra.app); other files show their folder, with
    /// the home folder written as ~.
    private func localSubtitle(_ url: URL) -> String {
        if let sample = TutorialSampleLibrary.sample(forFileURL: url) {
            return "Sample song · \(sample.artist) · free to use (CC0)"
        }
        return (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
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
                        FlatTag(text: entry.deck.rawValue, tint: theme.accent(for: entry.deck))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.track.title.isEmpty ? "Unknown Track" : entry.track.title)
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(entry.track.artist)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(entry.playedAt, style: .time)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        rowActions(onQueue: queueAction(for: entry), onLoad: { reload(entry, to: $0) })
                    }
                    .listRowBackground(Color.white.opacity(0.03))
                    .contextMenu {
                        if let queue = queueAction(for: entry) { Button("Add to Queue", action: queue) }
                        Button("Load on Deck A") { reload(entry, to: .a) }
                        Button("Load on Deck B") { reload(entry, to: .b) }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .tutorialAnchor(.historyList)
    }

    /// Adds a song you played before to the end of the queue (nil when the entry has nothing to play).
    private func queueAction(for entry: MixHistoryEntry) -> (() -> Void)? {
        let track = entry.track
        let source: QueueSource
        switch track.source {
        case .youtubeMusic(let videoID, _):
            guard !videoID.isEmpty else { return nil }
            source = .youtube(videoID: videoID)
        case .localFile(let path):
            source = .local(path: path)
        case .stream(let service, let trackID, _):
            source = .streaming(service, trackID: trackID)
        case .empty:
            return nil
        }
        return {
            let item = QueueItem(source: source, title: track.title.isEmpty ? "Unknown Track" : track.title,
                                 artist: track.artist, durationSeconds: track.duration > 0 ? track.duration : nil,
                                 artworkURL: track.artworkURL)
            QueueIntake.add([item], from: "History", to: viewModel)
        }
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
