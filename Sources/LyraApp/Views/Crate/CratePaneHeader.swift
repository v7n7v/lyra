import SwiftUI
import AppKit
import WebKit
import LyraCore

// X1 / free crates: the pieces that make every crate pane free.
//  - CrateLayoutStore: the shared, persisted layouts (the inline drawer and the full-height sheet read
//    the same store, so both show the same panes).
//  - CratePaneBridge: resolves a pane slot (service + Browse/Search) to its web view and acts on it. The
//    web views stay owned by their stores (SharedYTMusicWebStore, ServiceLibraryStore), so switching a
//    pane's service never reloads a page; browsers are created only when a pane first shows them.
//  - CratePaneWebView: hosts a slot's web view (re-attaching it, never two hosts at once).
//  - CratePaneHeader: the slim per-pane header (service menu, Library | Search, back / forward,
//    add-playlist-to-queue, and a ⋯ menu for the rest).

// MARK: - Shared layout store

@MainActor
final class CrateLayoutStore: ObservableObject {
    static let shared = CrateLayoutStore()

    @Published private(set) var layouts: LibraryCrateLayouts
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.layouts = LibraryCrateLayouts.load(from: defaults)
    }

    /// All streaming services share ONE crate (the single Streaming tab); its layout is kept under the
    /// YouTube Music key, the one service that is always enabled. `tab` is accepted for older callers.
    static let sharedKey: StreamingService = .youtubeMusic

    /// The valid layout of the Streaming crate.
    func layout(for tab: StreamingService, enabled: [StreamingService]) -> CrateLayout {
        layouts.layout(for: Self.sharedKey, enabled: enabled)
    }

    /// Applies an edit to the Streaming crate's layout and persists it.
    func update(tab: StreamingService, enabled: [StreamingService], _ edit: (CrateLayout) -> CrateLayout) {
        let current = layout(for: tab, enabled: enabled)
        let next = edit(current).normalized(tab: Self.sharedKey, enabled: enabled)
        guard next != current else { return }
        layouts = layouts.with(next, for: Self.sharedKey)
        layouts.save(to: defaults)
    }

    /// Makes sure a sign-in page that is about to load into `slot` is on screen in `tab`'s crate.
    func reveal(_ slot: CratePaneSlot, tab: StreamingService, enabled: [StreamingService]) {
        update(tab: tab, enabled: enabled) { $0.revealing(slot, enabled: enabled) }
    }
}

// MARK: - Slot <-> web view

extension CratePage {
    var servicePane: ServicePane { self == .browse ? .library : .search }
}

extension ServicePane {
    var cratePage: CratePage { self == .library ? .browse : .search }
}

@MainActor
enum CratePaneBridge {
    private static func ytPane(_ slot: CratePaneSlot) -> YTMusicPane { slot.page == .browse ? .library : .search }

    /// The persistent web view for a slot (created on first use; the stores own it).
    static func webView(for slot: CratePaneSlot, viewModel: StudioViewModel) -> WKWebView {
        if slot.service == .youtubeMusic {
            let store = SharedYTMusicWebStore.shared
            store.setViewModel(viewModel)
            return store.webView(for: ytPane(slot))
        }
        return ServiceLibraryStore.shared.browser(for: slot.service, pane: slot.page.servicePane, viewModel: viewModel).webView
    }

    private static func browser(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) -> ServiceLibraryBrowser {
        ServiceLibraryStore.shared.browser(for: slot.service, pane: slot.page.servicePane, viewModel: viewModel)
    }

    /// Where the pane starts, and where Home goes.
    static func startURL(for slot: CratePaneSlot) -> URL {
        if slot.service == .youtubeMusic {
            return URL(string: slot.page == .browse ? "https://music.youtube.com/library" : "https://music.youtube.com/search")!
        }
        return slot.page.servicePane.startURL(for: slot.service)
    }

    static func goBack(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        let view = webView(for: slot, viewModel: viewModel)
        if view.canGoBack { view.goBack() }
    }

    static func goForward(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        let view = webView(for: slot, viewModel: viewModel)
        if view.canGoForward { view.goForward() }
    }

    static func reload(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        webView(for: slot, viewModel: viewModel).reload()
    }

    static func goHome(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        webView(for: slot, viewModel: viewModel).load(URLRequest(url: startURL(for: slot)))
    }

    /// Loads a fixed https page (YouTube Music quick sections, search).
    static func load(_ url: URL, in slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        webView(for: slot, viewModel: viewModel).load(URLRequest(url: url))
    }

    /// "Queue Playlist" from this pane: its page script sends the open playlist / album's tracks.
    static func queuePlaylist(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        if slot.service == .youtubeMusic {
            let store = SharedYTMusicWebStore.shared
            store.setViewModel(viewModel)
            store.coordinator(for: ytPane(slot)).requestQueueScan()
        } else {
            browser(slot, viewModel).requestQueuePlaylist()
        }
    }

    /// Copies a service's session to the decks, through the pane that shows it.
    static func syncLogin(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        if slot.service == .youtubeMusic {
            let store = SharedYTMusicWebStore.shared
            store.setViewModel(viewModel)
            store.syncCookies()
        } else {
            browser(slot, viewModel).scheduleSessionCapture()
        }
    }

    /// Opens the service's sign-in: the Google sign-in window for YouTube Music, else the visible pane's
    /// web view loads the service's login page.
    static func beginSignIn(_ slot: CratePaneSlot, _ viewModel: StudioViewModel) {
        if slot.service == .youtubeMusic {
            let store = SharedYTMusicWebStore.shared
            store.setViewModel(viewModel)
            store.openNativeSignInWindow()
        } else {
            browser(slot, viewModel).beginSignIn()
        }
    }
}

// MARK: - Web view host

/// Hosts the web view of a pane slot. The slot may change (service picker, page keys); the host moves
/// the new web view in and the old one out without reloading either.
@MainActor
struct CratePaneWebView: NSViewRepresentable {
    let slot: CratePaneSlot
    let viewModel: StudioViewModel

    func makeNSView(context: Context) -> WebViewHostNSView {
        let host = WebViewHostNSView(frame: .zero)
        host.attach(CratePaneBridge.webView(for: slot, viewModel: viewModel))
        return host
    }

    func updateNSView(_ host: WebViewHostNSView, context: Context) {
        host.attach(CratePaneBridge.webView(for: slot, viewModel: viewModel))
    }

    static func dismantleNSView(_ host: WebViewHostNSView, coordinator: ()) {
        // The stores own the web views and keep them alive across transitions.
    }
}

// MARK: - Pane header

/// One slim row per pane: [service ▾] [Library | Search] … [Sign in] [‹] [›] [+≡] [⋯].
/// The service menu also adds services and holds the account actions; ⋯ holds reload, home, the YouTube
/// Music sections and "load a copied YouTube link". Flat controls (see FlatControls.swift).
struct CratePaneHeader: View {
    @ObservedObject var viewModel: StudioViewModel
    let slot: CratePaneSlot
    /// Pane width: below `compactBreakpoint` the service and page controls show icons only.
    let width: CGFloat
    let enabled: [StreamingService]
    let onService: (StreamingService) -> Void
    let onPage: (CratePage) -> Void
    /// Extra control before the ⋯ menu (the crate's "one pane / two panes" switch).
    var accessory: AnyView? = nil
    /// The crate's own search field carries the `crateSearch` lesson anchor; the pane tabs keep it only where
    /// there is no such field (the Lite drawer).
    var tagsSearchAnchor = true

    @State private var searchText = ""

    static let compactBreakpoint: CGFloat = 460
    private var compact: Bool { width < Self.compactBreakpoint }
    private var isYouTube: Bool { slot.service == .youtubeMusic }

    private var signedIn: Bool {
        isYouTube ? viewModel.isYouTubeSignedIn : viewModel.serviceSignedIn.contains(slot.service)
    }

    var body: some View {
        HStack(spacing: 4) {
            servicePicker
            pageTabs
            if isYouTube && slot.page == .search && !compact {
                TextField("Search songs, artists, remixes…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(minWidth: 80, maxWidth: 260)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
                    .onSubmit { submitSearch() }
                    .onChange(of: slot) { _, _ in searchText = "" }
                    .padding(.leading, 4)
            }
            Spacer(minLength: 4)
            if !signedIn {
                Button { CratePaneBridge.beginSignIn(slot, viewModel) } label: {
                    Text("Sign in")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                }
                .buttonStyle(FlatButtonStyle(prominent: true))
                .help("Sign in to \(slot.service.displayName)")
            }
            FlatIconButton(symbol: "chevron.left", help: "Back") { CratePaneBridge.goBack(slot, viewModel) }
            FlatIconButton(symbol: "chevron.right", help: "Forward") { CratePaneBridge.goForward(slot, viewModel) }
            FlatIconButton(symbol: "text.badge.plus",
                           help: "Add the open \(slot.service.displayName) playlist or album to the queue") {
                CratePaneBridge.queuePlaylist(slot, viewModel)
            }
            if let accessory { accessory }
            moreMenu
        }
        .frame(height: 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    // MARK: Service menu

    private var addable: [StreamingService] {
        StreamingService.allCases.filter { !enabled.contains($0) }
    }

    private var servicePicker: some View {
        Menu {
            Section("Show in this pane") {
                ForEach(enabled) { service in
                    Button {
                        onService(service)
                    } label: {
                        Label(service.displayName, systemImage: service == slot.service ? "checkmark" : service.symbolName)
                    }
                }
            }
            if !addable.isEmpty {
                Section("Add a service") {
                    ForEach(addable) { service in
                        Button {
                            viewModel.addService(service)
                            onService(service)
                        } label: {
                            Label(service.displayName, systemImage: "plus")
                        }
                    }
                }
            }
            Section(slot.service.displayName) {
                Button(signedIn ? "Switch Account…" : "Sign In…") { CratePaneBridge.beginSignIn(slot, viewModel) }
                Button("Sync Login to Decks") {
                    CratePaneBridge.syncLogin(slot, viewModel)
                    viewModel.statusMessage = "Syncing the \(slot.service.displayName) login to Deck A & Deck B"
                }
                if !isYouTube {
                    Button("Sign In on Decks") { viewModel.signInOnDecks(slot.service) }
                    Button("Remove \(slot.service.displayName)", role: .destructive) {
                        viewModel.removeService(slot.service)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(signedIn ? StudioPalette.ledGreen : Color.white.opacity(0.25))
                    .frame(width: 5, height: 5)
                Image(systemName: slot.service.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                if !compact {
                    Text(slot.service.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.6)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .flatChrome()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("\(slot.service.displayName) (\(signedIn ? "signed in" : "not signed in")): choose what this pane shows, add a service, or manage the account")
        .accessibilityLabel("Pane service, \(slot.service.displayName)")
        .tutorialAnchor(.crateServiceMenu)
    }

    // MARK: Library | Search

    private var pageTabs: some View {
        FlatTabGroup {
            ForEach(CratePage.allCases, id: \.self) { page in
                if compact {
                    FlatIconButton(symbol: page == .browse ? "books.vertical" : "magnifyingglass",
                                   help: page.displayName, isOn: slot.page == page) { onPage(page) }
                } else {
                    FlatTab(title: page.displayName, isOn: slot.page == page) { onPage(page) }
                }
            }
        }
        .help("Show \(slot.service.displayName)'s library or its search")
        .modifier(OptionalSearchAnchor(isOn: tagsSearchAnchor))
    }

    // MARK: More

    private var moreMenu: some View {
        Menu {
            Button("Reload") { CratePaneBridge.reload(slot, viewModel) }
            Button("Home") { CratePaneBridge.goHome(slot, viewModel) }
            if isYouTube {
                Menu("Sections") {
                    sectionButton("Playlists", "https://music.youtube.com/library/playlists")
                    sectionButton("Liked", "https://music.youtube.com/playlist?list=LM")
                    sectionButton("Albums", "https://music.youtube.com/library/albums")
                    sectionButton("Home", "https://music.youtube.com")
                }
                Divider()
                let copied = Self.copiedYouTubeVideoID()
                Button("Load Copied YouTube Link to Deck A") { loadCopied(.a) }.disabled(copied == nil)
                Button("Load Copied YouTube Link to Deck B") { loadCopied(.b) }.disabled(copied == nil)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .frame(width: 26, height: 24)
                .flatChrome()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More pane actions")
    }

    private func sectionButton(_ title: String, _ urlString: String) -> some View {
        Button(title) {
            if let url = URL(string: urlString) { CratePaneBridge.load(url, in: slot, viewModel) }
        }
    }

    /// A YouTube video ID on the clipboard (read only when the user opens the menu or picks the item).
    private static func copiedYouTubeVideoID() -> String? {
        guard let text = NSPasteboard.general.string(forType: .string) else { return nil }
        return StudioViewModel.extractYouTubeVideoID(from: text)
    }

    private func loadCopied(_ deck: DeckID) {
        guard let videoID = Self.copiedYouTubeVideoID() else { return }
        viewModel.loadYouTubeTrack(
            deck: deck, videoID: videoID, title: "YouTube Track", artist: "",
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg", autoPlay: nil
        )
    }

    private func submitSearch() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(string: "https://music.youtube.com/search")!
        if !trimmed.isEmpty { components.queryItems = [URLQueryItem(name: "q", value: trimmed)] }
        // URLComponents leaves "+" as is, which a query reads as a space ("C++" would search "C  ").
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return }
        CratePaneBridge.load(url, in: slot, viewModel)
    }
}

/// `.tutorialAnchor(.crateSearch)` on the pane tabs only where nothing else in the crate carries it.
private struct OptionalSearchAnchor: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn { content.tutorialAnchor(.crateSearch) } else { content }
    }
}
