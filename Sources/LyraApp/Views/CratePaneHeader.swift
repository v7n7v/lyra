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
//  - CratePaneHeader: the slim per-pane header (service picker, Browse | Search, back / forward /
//    reload / home, Queue Playlist, and the YouTube Music extras).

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

    /// The valid layout of a crate tab.
    func layout(for tab: StreamingService, enabled: [StreamingService]) -> CrateLayout {
        layouts.layout(for: tab, enabled: enabled)
    }

    /// Applies an edit to a tab's layout and persists it.
    func update(tab: StreamingService, enabled: [StreamingService], _ edit: (CrateLayout) -> CrateLayout) {
        let current = layout(for: tab, enabled: enabled)
        let next = edit(current).normalized(tab: tab, enabled: enabled)
        guard next != current else { return }
        layouts = layouts.with(next, for: tab)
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

struct CratePaneHeader: View {
    @ObservedObject var viewModel: StudioViewModel
    let slot: CratePaneSlot
    /// Pane width: below `compactBreakpoint` the header shows icons only.
    let width: CGFloat
    let enabled: [StreamingService]
    let onService: (StreamingService) -> Void
    let onPage: (CratePage) -> Void

    @State private var searchText = ""

    /// Width tiers: icons only below `compactBreakpoint`; the service name above it; page names from
    /// `pageTextBreakpoint`; Queue Playlist / Sections wording from `roomyBreakpoint`. Every tier fits its
    /// range without clipping, so the header never jumps or wraps.
    static let compactBreakpoint: CGFloat = 460
    private static let pageTextBreakpoint: CGFloat = 540
    private static let roomyBreakpoint: CGFloat = 720

    private var compact: Bool { width < Self.compactBreakpoint }
    private var pageText: Bool { width >= Self.pageTextBreakpoint }
    private var roomy: Bool { width >= Self.roomyBreakpoint }
    private var isYouTube: Bool { slot.service == .youtubeMusic }

    var body: some View {
        HStack(spacing: 5) {
            servicePicker
            pageKeys
            navKey("chevron.left", "Back") { CratePaneBridge.goBack(slot, viewModel) }
            navKey("chevron.right", "Forward") { CratePaneBridge.goForward(slot, viewModel) }
            navKey("arrow.clockwise", "Reload") { CratePaneBridge.reload(slot, viewModel) }
            navKey("house", "Home") { CratePaneBridge.goHome(slot, viewModel) }
            queueKey
            if isYouTube && slot.page == .browse { sectionsMenu }
            if isYouTube && slot.page == .search && !compact {
                TextField("Search any song, artist, or remix…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 90)
                    .onSubmit { submitSearch() }
                    .onChange(of: slot) { _, _ in searchText = "" }
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(height: 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    // MARK: Service picker

    private var servicePicker: some View {
        Menu {
            ForEach(enabled) { service in
                Button {
                    onService(service)
                } label: {
                    Label(service.displayName, systemImage: service == slot.service ? "checkmark" : service.symbolName)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: slot.service.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                if !compact {
                    Text(slot.service.displayName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: 26)
            .hardwarePill(tint: nil, interactive: true)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Service shown in this pane: \(slot.service.displayName)")
        .accessibilityLabel("Pane service, \(slot.service.displayName)")
    }

    // MARK: Browse | Search

    private var pageKeys: some View {
        HStack(spacing: 4) {
            ForEach(CratePage.allCases, id: \.self) { page in
                pageKey(page)
            }
        }
    }

    private func pageKey(_ page: CratePage) -> some View {
        let isOn = slot.page == page
        return Button {
            onPage(page)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: page == .browse ? "books.vertical" : "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                if pageText {
                    Text(page == .browse ? "Browse" : "Search")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .ledLegend(StudioPalette.ledBlue, isOn: isOn, offColor: Color.white.opacity(0.72))
            .padding(.horizontal, pageText ? 10 : 8)
            .offset(y: -1.5)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: isOn, cornerRadius: 7)
        .help(page == .browse ? "Show \(slot.service.displayName) library / home" : "Show \(slot.service.displayName) search")
        .accessibilityLabel(page == .browse ? "Browse" : "Search")
    }

    // MARK: Navigation

    private func navKey(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .hardwarePill(tint: nil, interactive: true)
        .help(label)
        .accessibilityLabel(label)
    }

    private var queueKey: some View {
        Button {
            CratePaneBridge.queuePlaylist(slot, viewModel)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 10.5, weight: .semibold))
                if roomy {
                    Text("Queue Playlist")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, roomy ? 10 : 7)
            .frame(height: 26)
        }
        .buttonStyle(.plain)
        .hardwarePill(tint: nil, interactive: true)
        .help("Queue Playlist: add every track of the open \(slot.service.displayName) playlist or album in this pane to the queue")
        .accessibilityLabel("Queue Playlist from this pane")
    }

    // MARK: YouTube Music extras

    /// The old toolbar's quick sections, now on the pane showing the YouTube Music library.
    private var sectionsMenu: some View {
        Menu {
            sectionButton("Playlists", "https://music.youtube.com/library/playlists")
            sectionButton("Liked", "https://music.youtube.com/playlist?list=LM")
            sectionButton("Albums", "https://music.youtube.com/library/albums")
            sectionButton("Home", "https://music.youtube.com")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 10.5, weight: .semibold))
                if roomy {
                    Text("Sections")
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize()
                }
            }
            .padding(.horizontal, roomy ? 10 : 7)
            .frame(height: 26)
            .hardwarePill(tint: nil, interactive: true)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("YouTube Music sections")
        .accessibilityLabel("YouTube Music sections")
    }

    private func sectionButton(_ title: String, _ urlString: String) -> some View {
        Button(title) {
            if let url = URL(string: urlString) { CratePaneBridge.load(url, in: slot, viewModel) }
        }
    }

    private func submitSearch() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = "https://music.youtube.com/search"
        if trimmed.isEmpty {
            if let url = URL(string: base) { CratePaneBridge.load(url, in: slot, viewModel) }
            return
        }
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(base)?q=\(encoded)") else { return }
        CratePaneBridge.load(url, in: slot, viewModel)
    }
}

// MARK: - Account chip (crate toolbar)

/// Sign-in state and actions for one service shown in the crate. With two or more services on screen the
/// chip names its service, so each account control is unambiguous.
struct CrateAccountChip: View {
    @ObservedObject var viewModel: StudioViewModel
    let service: StreamingService
    /// The visible pane that shows this service (sign-in and Sync Login act through it).
    let slot: CratePaneSlot
    let named: Bool
    let theme: StudioColorTheme

    private var signedIn: Bool {
        service == .youtubeMusic ? viewModel.isYouTubeSignedIn : viewModel.serviceSignedIn.contains(service)
    }

    private var shortName: String {
        switch service {
        case .youtubeMusic: return "YouTube"
        case .appleMusic: return "Apple"
        case .spotify: return "Spotify"
        }
    }

    private func title(_ text: String) -> String { named ? "\(shortName): \(text)" : text }

    var body: some View {
        if service == .youtubeMusic && !signedIn {
            // Signed out: the direct Sign In and Sync Login buttons of the original YouTube Music crate.
            HStack(spacing: 8) {
                Button {
                    CratePaneBridge.beginSignIn(slot, viewModel)
                } label: {
                    Label(title("Sign In"), systemImage: "person.crop.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: theme.deckA.opacity(0.16), interactive: true)

                Button {
                    CratePaneBridge.syncLogin(slot, viewModel)
                    viewModel.statusMessage = "Synced YouTube Music login cookies to decks"
                } label: {
                    Label(named ? "Sync YouTube Login" : "Sync Login to Decks", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
            }
        } else {
            Menu {
                Button(signedIn ? "Switch Account…" : "Sign in…") {
                    CratePaneBridge.beginSignIn(slot, viewModel)
                }
                Button(service == .youtubeMusic ? "Sync Cookies to Decks" : "Sync Login to Decks") {
                    CratePaneBridge.syncLogin(slot, viewModel)
                    viewModel.statusMessage = service == .youtubeMusic
                        ? "Synced YouTube Music cookies to decks"
                        : "\(service.displayName) crate updated; syncing login to Deck A & Deck B"
                }
                if service != .youtubeMusic {
                    Button("Sign in on decks") { viewModel.signInOnDecks(service) }
                    Divider()
                    Button("Remove \(service.displayName) Tab", role: .destructive) {
                        viewModel.removeService(service)
                    }
                }
            } label: {
                Label(title(signedIn ? "Signed In" : "Sign In"),
                      systemImage: signedIn ? "checkmark.circle" : "person.crop.circle")
                    .font(.system(size: 11.5, weight: signedIn ? .medium : .semibold))
                    .foregroundStyle(signedIn ? Color.secondary : Color.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .hardwarePill(tint: signedIn ? nil : theme.deckA.opacity(0.16), interactive: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help("\(service.displayName) account")
        }
    }
}
