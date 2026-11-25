import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import GlassDeckCore
import GlassDeckDSP

/// Collapsible bottom Liquid Glass library drawer.
@MainActor
public struct LibraryDrawerView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var pasteText = ""
    @State private var searchText = ""
    @State private var webCommand: WebCommand?

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    public var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                        viewModel.isLibraryExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: viewModel.isLibraryExpanded ? "chevron.down" : "chevron.up")
                        Text("LIBRARY").font(.system(size: 11, weight: .black))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .liquidGlassPill(tint: .white.opacity(0.10), interactive: true)
                }
                .buttonStyle(.plain)

                Picker("Library Tab", selection: $viewModel.selectedLibraryTab) {
                    Text("YouTube Music").tag(LibraryTab.youtubeMusic)
                    Text("Local Files").tag(LibraryTab.localFiles)
                    Text("Mix History").tag(LibraryTab.history)
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: 420)
                Spacer()
            }

            if viewModel.isLibraryExpanded {
                Group {
                    switch viewModel.selectedLibraryTab {
                    case .youtubeMusic: youTubeTab
                    case .localFiles: localTab
                    case .history: historyTab
                    }
                }
                .frame(height: 340)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(12)
        .liquidGlassCard(tint: .white.opacity(0.06), cornerRadius: 22)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: viewModel.isLibraryExpanded)
    }

    // MARK: - YouTube Music

    private var youTubeTab: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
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
                } label: {
                    Label("Sync Login to Decks", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .liquidGlassPill(tint: .green.opacity(0.25), interactive: true)
                }
                .buttonStyle(.plain)
            }
            YTMusicBrowserWebView(viewModel: viewModel, command: $webCommand)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)))
        }
    }

    private func navButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 26, height: 24) }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: .white.opacity(0.08), interactive: true)
    }

    private func loadButton(_ title: String, deck: DeckID) -> some View {
        Button(title) { loadPasted(deck) }
            .font(.system(size: 10, weight: .black))
            .padding(.horizontal, 9).padding(.vertical, 6)
            .liquidGlassPill(tint: (deck == .a ? Color.cyan : Color.orange).opacity(0.30), interactive: true)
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
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
                    if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
                } label: {
                    Label("Add Folder / Files", systemImage: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .liquidGlassPill(tint: .cyan.opacity(0.25), interactive: true)
                }
                .buttonStyle(.plain)
                TextField("Search local tracks…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Spacer()
                Text("\(filteredLocalFiles.count) tracks")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if filteredLocalFiles.isEmpty {
                ContentUnavailableView(
                    "No Local Tracks",
                    systemImage: "music.note.list",
                    description: Text("Add files or drop audio here (MP3 / WAV / FLAC / M4A / AIFF / AAC).")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(filteredLocalFiles, id: \.self) { url in
                    HStack(spacing: 10) {
                        Image(systemName: "waveform").foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(url.deletingPathExtension().lastPathComponent)
                                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(url.path).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        localLoadPill("→ A", deck: .a, url: url)
                        localLoadPill("→ B", deck: .b, url: url)
                    }
                    .listRowBackground(Color.white.opacity(0.04))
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
            .font(.system(size: 10, weight: .black))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .liquidGlassPill(tint: (deck == .a ? Color.cyan : Color.orange).opacity(0.30), interactive: true)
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
            } else {
                List(viewModel.history) { entry in
                    HStack(spacing: 10) {
                        Text(entry.deck.rawValue)
                            .font(.system(size: 10, weight: .black))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .liquidGlassPill(
                                tint: (entry.deck == .a ? Color.cyan : Color.orange).opacity(0.35),
                                interactive: false
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.track.title.isEmpty ? "Unknown Track" : entry.track.title)
                                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(entry.track.artist).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(entry.playedAt, style: .time)
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        localHistoryPill("→ A", deck: .a, entry: entry)
                        localHistoryPill("→ B", deck: .b, entry: entry)
                    }
                    .listRowBackground(Color.white.opacity(0.04))
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func localHistoryPill(_ title: String, deck: DeckID, entry: MixHistoryEntry) -> some View {
        Button(title) { reload(entry, to: deck) }
            .font(.system(size: 10, weight: .black))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .liquidGlassPill(tint: (deck == .a ? Color.cyan : Color.orange).opacity(0.30), interactive: true)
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

// MARK: - YouTube Music browser

/// Hosts YouTube Music in a `WKWebView` sharing the default website data store,
/// injects floating A/B quick-load pills, and syncs cookies to the deck agents.
@MainActor
public struct YTMusicBrowserWebView: NSViewRepresentable {
    public var viewModel: StudioViewModel
    @Binding public var command: WebCommand?

    public init(viewModel: StudioViewModel, command: Binding<WebCommand?>) {
        self.viewModel = viewModel
        self._command = command
    }

    public func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel) }

    public func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.add(context.coordinator, name: "glassdeck")
        config.userContentController.addUserScript(Self.quickLoadScript)
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        webView.navigationDelegate = context.coordinator
        webView.allowsMagnification = true
        context.coordinator.webView = webView
        webView.load(URLRequest(url: URL(string: "https://music.youtube.com")!))
        return webView
    }

    public func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.viewModel = viewModel
        guard let command else { return }
        DispatchQueue.main.async { self.command = nil }
        switch command {
        case .back: if webView.canGoBack { webView.goBack() }
        case .forward: if webView.canGoForward { webView.goForward() }
        case .home: webView.load(URLRequest(url: URL(string: "https://music.youtube.com")!))
        case .syncCookies: context.coordinator.syncCookies()
        }
    }

    public static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "glassdeck")
        webView.navigationDelegate = nil
    }

    private static var quickLoadScript: WKUserScript {
        let source = """
        (() => {
          if (window.__glassdeckInjected) return; window.__glassdeckInjected = true;
          const style = document.createElement('style');
          style.textContent = '.gd-pill{margin-left:6px;padding:2px 9px;border-radius:999px;border:1px solid rgba(255,255,255,.35);background:rgba(20,20,30,.55);color:#fff;font:700 11px system-ui;cursor:pointer;backdrop-filter:blur(8px)}.gd-pill:hover{background:rgba(80,180,255,.6)}';
          document.head.appendChild(style);
          function videoIDFrom(root){
            const a = root.querySelector('a[href*="watch?v="]') || document.querySelector('a[href*="watch?v="]');
            const href = (a && a.href) || location.href;
            const m = href.match(/[?&]v=([A-Za-z0-9_-]{11})/); return m ? m[1] : null;
          }
          function meta(root){
            const titleEl = root.querySelector('.title, [class*="title"], yt-formatted-string') || document.querySelector('ytmusic-player-bar .title');
            const textOf = el => (el && (el.textContent || '').trim()) || '';
            const rootText = textOf(root);
            const artist = textOf(root.querySelector('.byline, [class*="byline"], [class*="artist"]'));
            return { title: textOf(titleEl) || rootText.split('\\n')[0] || document.title, artist };
          }
          function artwork(){
            const img = document.querySelector('ytmusic-player-bar img, img[src*="ytimg"], img[src*="googleusercontent"]');
            return img ? img.src : '';
          }
          function addPills(root){
            if (!root || root.querySelector('.gd-pill')) return;
            const id = videoIDFrom(root); if (!id) return;
            for (const deck of ['A','B']) {
              const b = document.createElement('button');
              b.className = 'gd-pill'; b.textContent = deck; b.title = 'Load on Deck ' + deck;
              b.addEventListener('click', (e) => {
                e.stopPropagation(); e.preventDefault();
                const liveMeta = meta(root);
                const liveID = videoIDFrom(root) || id;
                const previewMedia = document.querySelector('video, audio');
                if (previewMedia && !previewMedia.paused) { previewMedia.pause(); }
                window.webkit.messageHandlers.glassdeck.postMessage(
                  { action:'load', deck, videoID: liveID, title: liveMeta.title, artist: liveMeta.artist, artworkURL: artwork() });
              });
              root.appendChild(b);
            }
          }
          function scan(){
            document.querySelectorAll('ytmusic-responsive-list-item-renderer, ytmusic-list-item-renderer, ytmusic-player-bar')
              .forEach(addPills);
          }
          new MutationObserver(scan).observe(document.documentElement, { childList:true, subtree:true });
          setInterval(scan, 1500); scan();
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    @MainActor
    public final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var viewModel: StudioViewModel
        weak var webView: WKWebView?

        init(viewModel: StudioViewModel) { self.viewModel = viewModel }

        public func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            guard message.name == "glassdeck", let body = message.body as? [String: Any],
                  (body["action"] as? String) == "load",
                  let videoID = body["videoID"] as? String, !videoID.isEmpty else { return }
            let deck: DeckID = (body["deck"] as? String) == "B" ? .b : .a
            viewModel.loadYouTubeTrack(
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
                    self?.viewModel.syncCookiesToAgents(serializable)
                }
            }
        }
    }
}
