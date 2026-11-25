import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import GlassDeckCore
import GlassDeckDSP

/// Persistent singleton store that owns a single `WKWebView` so switching between
/// the inline drawer and the full-height Sign-In sheet never reloads or drops auth state.
@MainActor
public final class SharedYTMusicWebStore: ObservableObject {
    public static let shared = SharedYTMusicWebStore()

    public let webView: WKWebView
    public let coordinator: Coordinator

    private init() {
        let coordinator = Coordinator()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.add(coordinator, name: "glassdeck")
        config.userContentController.addUserScript(Self.quickLoadScript)
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        webView.navigationDelegate = coordinator
        webView.allowsMagnification = true
        coordinator.webView = webView

        self.webView = webView
        self.coordinator = coordinator

        if let url = URL(string: "https://music.youtube.com") {
            webView.load(URLRequest(url: url))
        }
    }

    private static var quickLoadScript: WKUserScript {
        let source = """
        (() => {
          if (window.__glassdeckInjected) return; window.__glassdeckInjected = true;
          const style = document.createElement('style');
          style.textContent = `
            .gd-pill {
              margin-left: 6px;
              padding: 4px 11px;
              border-radius: 999px;
              font: 600 11px/1 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
              letter-spacing: 0.2px;
              color: rgba(255,255,255,0.95);
              cursor: pointer;
              backdrop-filter: blur(14px);
              -webkit-backdrop-filter: blur(14px);
              transition: transform 0.12s ease, background 0.15s ease;
            }
            .gd-pill:hover { transform: scale(1.05); }
            .gd-pill-a {
              border: 1px solid rgba(122, 184, 250, 0.55);
              background: rgba(122, 184, 250, 0.20);
            }
            .gd-pill-b {
              border: 1px solid rgba(235, 184, 122, 0.55);
              background: rgba(235, 184, 122, 0.20);
            }
            #gd-floating-bar {
              position: fixed;
              top: 72px;
              right: 18px;
              z-index: 99999;
              display: flex;
              align-items: center;
              gap: 8px;
              padding: 7px 12px;
              border-radius: 999px;
              background: rgba(22, 24, 30, 0.78);
              border: 1px solid rgba(255,255,255,0.20);
              backdrop-filter: blur(20px);
              -webkit-backdrop-filter: blur(20px);
              box-shadow: 0 8px 24px rgba(0,0,0,0.35);
              color: #fff;
              font: 600 11.5px -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
            }
            #gd-floating-title {
              max-width: 190px;
              overflow: hidden;
              text-overflow: ellipsis;
              white-space: nowrap;
              opacity: 0.88;
            }
          `;
          (document.head || document.documentElement).appendChild(style);

          function videoIDFrom(root){
            const a = (root && root.querySelector('a[href*="watch?v="]')) || document.querySelector('ytmusic-player-bar a[href*="watch?v="]') || document.querySelector('a[href*="watch?v="]');
            const href = (a && a.href) || location.href;
            const m = href.match(/[?&]v=([A-Za-z0-9_-]{11})/);
            return m ? m[1] : null;
          }

          function meta(root){
            const scope = root || document.querySelector('ytmusic-player-bar') || document;
            const titleEl = scope.querySelector('.title, [class*="title"], yt-formatted-string') || document.querySelector('ytmusic-player-bar .title');
            const textOf = el => (el && (el.textContent || '').trim()) || '';
            const rootText = textOf(scope);
            const artist = textOf(scope.querySelector('.byline, [class*="byline"], [class*="artist"]'));
            return { title: textOf(titleEl) || rootText.split('\\n')[0] || document.title, artist };
          }

          function artwork(){
            const img = document.querySelector('ytmusic-player-bar img, img[src*="ytimg"], img[src*="googleusercontent"]');
            return img ? img.src : '';
          }

          function triggerLoad(deck, root){
            const liveID = videoIDFrom(root);
            if (!liveID) return;
            const liveMeta = meta(root);
            const previewMedia = document.querySelector('video, audio');
            if (previewMedia && !previewMedia.paused) { previewMedia.pause(); }
            window.webkit.messageHandlers.glassdeck.postMessage({
              action: 'load',
              deck,
              videoID: liveID,
              title: liveMeta.title,
              artist: liveMeta.artist,
              artworkURL: artwork()
            });
          }

          function addPills(root){
            if (!root || root.querySelector('.gd-pill')) return;
            const id = videoIDFrom(root);
            if (!id) return;
            for (const deck of ['A','B']) {
              const b = document.createElement('button');
              b.className = deck === 'A' ? 'gd-pill gd-pill-a' : 'gd-pill gd-pill-b';
              b.textContent = 'Deck ' + deck;
              b.title = 'Load on Deck ' + deck;
              b.addEventListener('click', (e) => {
                e.stopPropagation();
                e.preventDefault();
                triggerLoad(deck, root);
              });
              root.appendChild(b);
            }
          }

          function ensureFloatingBar(){
            const isYTMusic = location.hostname.includes('music.youtube.com');
            let bar = document.getElementById('gd-floating-bar');
            const currentID = isYTMusic ? videoIDFrom(null) : null;
            if (!isYTMusic || !currentID) {
              if (bar) bar.style.display = 'none';
              return;
            }
            if (!bar) {
              bar = document.createElement('div');
              bar.id = 'gd-floating-bar';
              const label = document.createElement('span');
              label.id = 'gd-floating-title';
              const btnA = document.createElement('button');
              btnA.className = 'gd-pill gd-pill-a';
              btnA.textContent = 'Load → Deck A';
              btnA.onclick = (e) => { e.preventDefault(); e.stopPropagation(); triggerLoad('A', null); };
              const btnB = document.createElement('button');
              btnB.className = 'gd-pill gd-pill-b';
              btnB.textContent = 'Load → Deck B';
              btnB.onclick = (e) => { e.preventDefault(); e.stopPropagation(); triggerLoad('B', null); };
              bar.appendChild(label);
              bar.appendChild(btnA);
              bar.appendChild(btnB);
              document.body.appendChild(bar);
            }
            bar.style.display = 'flex';
            const titleLabel = document.getElementById('gd-floating-title');
            if (titleLabel) {
              const m = meta(null);
              titleLabel.textContent = m.title || 'Quick Load';
            }
          }

          function scan(){
            document.querySelectorAll('ytmusic-responsive-list-item-renderer, ytmusic-list-item-renderer, ytmusic-player-bar')
              .forEach(addPills);
            ensureFloatingBar();
          }
          new MutationObserver(scan).observe(document.documentElement, { childList: true, subtree: true });
          setInterval(scan, 1500);
          scan();
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    @MainActor
    public final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var viewModel: StudioViewModel?
        weak var webView: WKWebView?

        public func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            guard message.name == "glassdeck", let body = message.body as? [String: Any],
                  (body["action"] as? String) == "load",
                  let videoID = body["videoID"] as? String, !videoID.isEmpty else { return }
            let deck: DeckID = (body["deck"] as? String) == "B" ? .b : .a
            viewModel?.loadYouTubeTrack(
                deck: deck,
                videoID: videoID,
                title: body["title"] as? String ?? "YouTube Track",
                artist: body["artist"] as? String ?? "",
                artworkURL: (body["artworkURL"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                autoPlay: true
            )
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            syncCookies()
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
                }
            }
        }
    }
}

/// Slim bottom Liquid Glass crate dock, expandable drawer, or full-height YouTube Music Sign-In sheet.
@MainActor
public struct LibraryDrawerView: View {
    @ObservedObject public var viewModel: StudioViewModel
    public var isFullOverlay: Bool = false

    @State private var pasteText = ""
    @State private var searchText = ""
    @State private var webCommand: WebCommand?

    public init(viewModel: StudioViewModel, isFullOverlay: Bool = false) {
        self.viewModel = viewModel
        self.isFullOverlay = isFullOverlay
    }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    public var body: some View {
        VStack(spacing: 10) {
            if isFullOverlay || viewModel.isLibraryExpanded {
                expandedHeader
                Group {
                    switch viewModel.selectedLibraryTab {
                    case .youtubeMusic: youTubeTab
                    case .localFiles: localTab
                    case .history: historyTab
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
        .liquidGlassCard(
            tint: nil,
            cornerRadius: isFullOverlay ? 26 : 22,
            glowIntensity: 0.08
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: viewModel.isLibraryExpanded)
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
            .liquidGlassPill(tint: nil, interactive: true)

            HStack(spacing: 6) {
                dockTabButton(.youtubeMusic, title: "YouTube Music", systemImage: "music.note.tv")
                dockTabButton(.localFiles, title: "Local Files", systemImage: "folder")
                dockTabButton(.history, title: "Mix History", systemImage: "clock.arrow.circlepath")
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
            .liquidGlassPill(tint: theme.deckA.opacity(0.16), interactive: true)
        }
    }

    private func dockTabButton(_ tab: LibraryTab, title: String, systemImage: String) -> some View {
        let isSelected = viewModel.selectedLibraryTab == tab
        return Button {
            viewModel.selectedLibraryTab = tab
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                viewModel.isLibraryExpanded = true
            }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 34)
        }
        .buttonStyle(.plain)
        .liquidGlassPill(tint: isSelected ? Color.white.opacity(0.14) : nil, interactive: true)
    }

    private var crateSummary: String {
        let localCount = viewModel.localLibraryFiles.count
        let historyCount = viewModel.history.count
        return "\(localCount) Local • \(historyCount) History"
    }

    // MARK: - Expanded / Full Overlay Header

    private var expandedHeader: some View {
        HStack(spacing: 12) {
            if isFullOverlay {
                Label("Music Crate & YouTube Sign-In", systemImage: "music.note.list")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .liquidGlassPill(tint: nil, interactive: false)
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
                .liquidGlassPill(tint: nil, interactive: true)
            }

            Picker("Library Tab", selection: $viewModel.selectedLibraryTab) {
                Text("YouTube Music").tag(LibraryTab.youtubeMusic)
                Text("Local Files").tag(LibraryTab.localFiles)
                Text("Mix History").tag(LibraryTab.history)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)

            Spacer()

            if isFullOverlay {
                Button {
                    webCommand = .syncCookies
                    viewModel.statusMessage = "Synced YouTube Music login to Deck A & Deck B"
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                } label: {
                    Label("Done & Sync Login to Decks", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .liquidGlassPill(tint: GlassPalette.emerald.opacity(0.28), interactive: true)
            } else {
                Button {
                    viewModel.selectedLibraryTab = .youtubeMusic
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = true
                    }
                } label: {
                    Label("Sign In / Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .liquidGlassPill(tint: theme.deckA.opacity(0.16), interactive: true)
            }
        }
    }

    // MARK: - YouTube Music

    private var youTubeTab: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                navButton("chevron.left") { webCommand = .back }
                navButton("chevron.right") { webCommand = .forward }
                navButton("house") { webCommand = .home }
                TextField("Paste YouTube / YouTube Music link…", text: $pasteText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { loadPasted(.a) }
                loadButton("→ Deck A", deck: .a)
                loadButton("→ Deck B", deck: .b)
                Button {
                    webCommand = .syncCookies
                    viewModel.statusMessage = "Synced YouTube Music login cookies to decks"
                } label: {
                    Label("Sync Login to Decks", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .liquidGlassPill(tint: nil, interactive: true)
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
                YTMusicBrowserWebView(viewModel: viewModel, command: $webCommand)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
            }
        }
    }

    private func navButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
        .liquidGlassPill(tint: nil, interactive: true)
    }

    private func loadButton(_ title: String, deck: DeckID) -> some View {
        let accent = theme.accent(for: deck)
        return Button(title) { loadPasted(deck) }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .liquidGlassPill(tint: accent.opacity(0.18), interactive: true)
            .buttonStyle(.plain)
            .disabled(Self.videoID(from: pasteText) == nil)
    }

    private func loadPasted(_ deck: DeckID) {
        guard let videoID = Self.videoID(from: pasteText) else { return }
        viewModel.loadYouTubeTrack(
            deck: deck, videoID: videoID, title: "YouTube Track", artist: "",
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg", autoPlay: true
        )
    }

    static func videoID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil { return trimmed }
        if let components = URLComponents(string: trimmed) {
            if let v = components.queryItems?.first(where: { $0.name == "v" })?.value, v.count == 11 { return v }
            let parts = components.path.split(separator: "/").map(String.init)
            if components.host?.contains("youtu.be") == true, let first = parts.first, first.count == 11 { return first }
            if let idx = parts.firstIndex(of: "shorts") ?? parts.firstIndex(of: "embed"),
               idx + 1 < parts.count, parts[idx + 1].count == 11 { return parts[idx + 1] }
        }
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
                .liquidGlassPill(tint: nil, interactive: true)

                TextField("Search local tracks…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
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
                        localLoadPill("→ Deck A", deck: .a, url: url)
                        localLoadPill("→ Deck B", deck: .b, url: url)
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
        searchText.isEmpty
            ? viewModel.localLibraryFiles
            : viewModel.localLibraryFiles.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(searchText) }
    }

    private func localLoadPill(_ title: String, deck: DeckID, url: URL) -> some View {
        Button(title) { viewModel.loadLocalFile(deck: deck, url: url) }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 11)
            .frame(height: 34)
            .liquidGlassPill(tint: theme.accent(for: deck).opacity(0.16), interactive: true)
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
                            .liquidGlassPill(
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
            .liquidGlassPill(tint: theme.accent(for: deck).opacity(0.16), interactive: true)
            .buttonStyle(.plain)
    }

    private func reload(_ entry: MixHistoryEntry, to deck: DeckID) {
        switch entry.track.source {
        case .youtubeMusic(let videoID, _):
            viewModel.loadYouTubeTrack(
                deck: deck, videoID: videoID, title: entry.track.title,
                artist: entry.track.artist, artworkURL: entry.track.artworkURL, autoPlay: true
            )
        case .localFile(let path):
            viewModel.loadLocalFile(deck: deck, url: URL(fileURLWithPath: path))
        case .empty:
            break
        }
    }
}

// MARK: - Web command channel

public enum WebCommand: Equatable {
    case back, forward, home, syncCookies
}

/// Lightweight AppKit container hosting the persistent shared `WKWebView` without recreating it.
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

/// Hosts the persistent `SharedYTMusicWebStore.shared.webView` so inline & overlay views
/// seamlessly share the exact YouTube Music / Google Sign-In session with zero reload.
@MainActor
public struct YTMusicBrowserWebView: NSViewRepresentable {
    public var viewModel: StudioViewModel
    @Binding public var command: WebCommand?

    public init(viewModel: StudioViewModel, command: Binding<WebCommand?>) {
        self.viewModel = viewModel
        self._command = command
    }

    public func makeNSView(context: Context) -> WebViewHostNSView {
        let store = SharedYTMusicWebStore.shared
        store.coordinator.viewModel = viewModel
        let host = WebViewHostNSView(frame: .zero)
        host.attach(store.webView)
        return host
    }

    public func updateNSView(_ host: WebViewHostNSView, context: Context) {
        let store = SharedYTMusicWebStore.shared
        store.coordinator.viewModel = viewModel
        host.attach(store.webView)

        guard let command else { return }
        Task { @MainActor in
            self.command = nil
        }
        switch command {
        case .back: if store.webView.canGoBack { store.webView.goBack() }
        case .forward: if store.webView.canGoForward { store.webView.goForward() }
        case .home:
            if let url = URL(string: "https://music.youtube.com") {
                store.webView.load(URLRequest(url: url))
            }
        case .syncCookies:
            store.coordinator.syncCookies()
        }
    }

    public static func dismantleNSView(_ host: WebViewHostNSView, coordinator: ()) {
        // Intentionally preserve SharedYTMusicWebStore.shared.webView across transitions.
    }
}
