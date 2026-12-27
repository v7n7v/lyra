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
            \(ServicePageScripts.youtubeMusicCrateHideSidebarCSS)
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
