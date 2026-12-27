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

    /// All sites share one layout, kept under the YouTube Music key.
    static let sharedKey: StreamingService = .youtubeMusic
    /// Every site is always there: nobody has to look for a place to add one.
    static let sites = StreamingService.allCases

    var layout: CrateLayout { layouts.layout(for: Self.sharedKey, enabled: Self.sites) }

    /// Applies an edit to the layout and keeps it.
    func update(_ edit: (CrateLayout) -> CrateLayout) {
        let current = layout
        let next = edit(current).normalized(tab: Self.sharedKey, enabled: Self.sites)
        guard next != current else { return }
        layouts = layouts.with(next, for: Self.sharedKey)
        layouts.save(to: defaults)
    }

    /// Makes sure a sign-in page that is about to load into `slot` is on screen.
    func reveal(_ slot: CratePaneSlot) {
        update { $0.revealing(slot, enabled: Self.sites) }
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

    /// "Add all to Up next": this pane's page script sends the songs of the open playlist or album.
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

/// One slim row per pane: [Library | Search] … [Sign in] [‹] [›] [+ Add all to Up next] [Page ▾].
/// "Page" goes to the site's parts, loads the page again, shows two pages side by side and holds the account. Which site it
/// is is chosen in the song list's own menu; only the second of two pages has a menu for it here. Flat controls (see
/// FlatControls.swift).
struct CratePaneHeader: View {
    @ObservedObject var viewModel: StudioViewModel
    let slot: CratePaneSlot
    /// Pane width: below `compactBreakpoint` the controls show icons only.
    let width: CGFloat
    let onPage: (CratePage) -> Void
    /// Shows another site on this side; nil on the side that follows the song list's menu.
    var onSite: ((StreamingService) -> Void)? = nil
    /// Shows the site's two pages side by side, or one again; nil where there is no such choice.
    var sideBySide: Binding<Bool>? = nil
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
            if let onSite { siteMenu(onSite) }
            pageTabs
            // Every service gets the field: the crate CSS hides the sites' own left columns, and on Apple Music that
            // column holds the search box.
            if slot.page == .search && !compact {
                TextField(isYouTube ? "Search songs, artists, remixes…" : "Search \(slot.service.displayName)…",
                          text: $searchText)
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
                .hint(ConsoleHints.pageSignIn(slot.service.displayName))
            }
            FlatIconButton(symbol: "chevron.left", help: "Back") { CratePaneBridge.goBack(slot, viewModel) }
            FlatIconButton(symbol: "chevron.right", help: "Forward") { CratePaneBridge.goForward(slot, viewModel) }
            Group {
                if compact {
                    FlatIconButton(symbol: "plus", help: "Add all to Up next") { CratePaneBridge.queuePlaylist(slot, viewModel) }
                } else {
                    FlatTextButton(title: "Add all to Up next", symbol: "plus") { CratePaneBridge.queuePlaylist(slot, viewModel) }
                }
            }
            .hint(ConsoleHints.pageAddAll)
            pageMenu
        }
        .frame(height: 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    // MARK: The second page's site

    private func siteMenu(_ show: @escaping (StreamingService) -> Void) -> some View {
        Menu {
            ForEach(CrateLayoutStore.sites) { service in
                Button { show(service) } label: {
                    if service == slot.service {
                        Label(service.displayName, systemImage: "checkmark")
                    } else {
                        Text(service.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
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
        .hint(ConsoleHints.pageSite)
        .accessibilityLabel("Site, \(slot.service.displayName)")
        .tutorialAnchor(.crateServiceMenu)
    }

    // MARK: Library | Search

    private var pageTabs: some View {
        FlatTabGroup {
            ForEach(CratePage.allCases, id: \.self) { page in
                if compact {
                    FlatIconButton(symbol: page == .browse ? "books.vertical" : "magnifyingglass",
                                   help: page.displayName, isOn: slot.page == page) { show(page) }
                } else {
                    FlatTab(title: page.displayName, isOn: slot.page == page) { show(page) }
                }
            }
        }
        .hint(ConsoleHints.pageTabs(slot.service.displayName))
        .modifier(OptionalSearchAnchor(isOn: tagsSearchAnchor))
    }

    /// The other page, or back to the start of the one that is shown.
    private func show(_ page: CratePage) {
        if page == slot.page { CratePaneBridge.goHome(slot, viewModel) } else { onPage(page) }
    }

    // MARK: Page

    private var pageMenu: some View {
        Menu {
            // The parts the site's own left side leads to: that side is hidden here to leave room for songs.
            ForEach(CrateServiceSections.sections(for: slot.service)) { section in
                Button(section.title) { CratePaneBridge.load(section.url, in: slot, viewModel) }
            }
            Divider()
            Button("Load the Page Again") { CratePaneBridge.reload(slot, viewModel) }
            if let sideBySide {
                Divider()
                Toggle("Library and Search Side by Side", isOn: sideBySide)
            }
            accountItems
        } label: {
            FlatMenuLabel(title: "Page")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .hint(ConsoleHints.pageMenu)
        .accessibilityLabel("Page")
    }

    /// Signing in for the first time has a button of its own beside the menu. The rest helps when a deck doesn't know of a
    /// sign-in by itself.
    @ViewBuilder
    private var accountItems: some View {
        if signedIn || !isYouTube {
            Section("Your \(slot.service.displayName) Account") {
                if signedIn {
                    Button("Switch Account…") { CratePaneBridge.beginSignIn(slot, viewModel) }
                    Button("Share the Sign-In with Both Decks") {
                        CratePaneBridge.syncLogin(slot, viewModel)
                        viewModel.statusMessage = "Sharing the \(slot.service.displayName) sign-in with both decks"
                    }
                }
                if !isYouTube {
                    Button("Sign In on Each Deck…") { viewModel.signInOnDecks(slot.service) }
                }
            }
        }
    }

    private func submitSearch() {
        guard let url = CrateServiceSections.searchURL(for: slot.service, query: searchText) else { return }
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
