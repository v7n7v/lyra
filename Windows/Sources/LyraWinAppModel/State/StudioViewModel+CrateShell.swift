import Foundation
import LyraCore
import LyraWinAudio

// Overhaul ownership: U5 (wave 2). The view-model side of the crate shell (crate plan §3): the three heights, the
// selected source, the search text and filter chips, ⌘K.
// FROZEN (consumed by U3 folded decks, U4 stage, U6 table, L1): `CrateShellModel` (`source`, `searchText`, `filters`,
// `sort`), `crateBrowseState` (get / set), `openCrateSearch()`, `collapseCrate()`.
//
// The three heights stay stored in today's two flags (`isLibraryExpanded` = browse, `showFullLibrarySheet` = full):
// the menu commands and the lessons write them directly, so they keep working. The state the console SHOWS is
// `CrateBrowseRules.effectiveState` (Browse becomes Full on a short window); the request itself is never rewritten.

/// Runs `body` with animations off (`disablesAnimations`: nothing below animates, not even the transitions). Used for
/// the changes that must be a clean cut: Browse <-> Full and the Up next fold / unfold. The song table (an
/// NSTableView) and the stage below must never be laid out frame by frame.
///
/// Windows: there is no implicit animation transaction in the Windows UI toolkit, so these two are plain calls. The
/// names and call sites stay the same as the Mac code; the Windows view layer decides what a clean cut means (it never
/// tweens these changes) and which swaps may fade.
@MainActor
func withoutCrateAnimation(_ body: () -> Void) {
    body()
}

/// Runs `body` for the collapsed <-> open swap (opening, closing, Cmd+L / Cmd+K / Cmd+F, Esc, the chevrons). The
/// transaction carries NO animation but does not set `disablesAnimations`, so the region swap in MainConsoleView still
/// animates its own insert / remove transitions (opacity and a small scale: layer transforms on the render server, no
/// relayout), while nothing laid out (the stage height, the region frame, the table) is animated frame by frame.
@MainActor
func withCrateRegionSwap(_ body: () -> Void) {
    body()
}

/// Crate shell state (U5 adds members here, never in StudioViewModel.swift).
@MainActor
public final class CrateShellModel: ObservableObject {
    @Published public var source: CrateSource = .searchEverything
    @Published public var searchText: String = ""
    @Published public var filters = TrackFilters()
    @Published public var sort = TrackSort()

    // Additive (U5).

    /// The user clicked a column header: the table keeps `sort` until the source changes. Until then a crate, History or
    /// Up next list keeps its own order and the other lists sort by best fit.
    @Published public internal(set) var sortIsUserChosen = false
    /// ⌘K / ⌘F asked for the cursor in the search field; the field takes it and clears the flag.
    @Published public var searchFocusRequested = false
    /// The user folded Up next into its rail (the rail is also automatic on narrow windows).
    @Published public var upNextFolded = false
    /// The crate whose songs are being rearranged in the centre column (nil: the table).
    @Published public var arrangingCrate: UUID?
    /// Set by the crate's own Full button, so the "Sign-In Studio" menu command (which toggles the same flag from
    /// outside) can be told apart from it.
    var fullRequestedFromShell = false

    // Windows additions: state the Mac keeps in SwiftUI `@State` or statics of the console views.

    /// Smart Order is running (the Up next header's key shows it lit; a second press is ignored).
    @Published public internal(set) var isOrdering = false
    /// The launch state (crate collapsed) was applied; once per launch (Mac: a static of the console view).
    var launchStateApplied = false

    /// Results, counts and the streaming half of the one search (see `CrateResultsModel`). A separate store, so typing
    /// refreshes the table and the result line, not every view that reads the shell.
    public let results = CrateResultsModel()

    public init() {}

    private var cachedFitInputs: AnyPublisher<Void, Never>?
    private var cachedTabChanges: AnyPublisher<LibraryTab, Never>?
    private var cachedSettingsChanges: AnyPublisher<Void, Never>?
    private var cachedThemeChanges: AnyPublisher<Void, Never>?
    private var cachedQueueChanges: AnyPublisher<Void, Never>?
    private var cachedLibraryCount: AnyPublisher<Int, Never>?
    private var cachedEnabledServices: AnyPublisher<[StreamingService], Never>?

    /// Shared change publishers for views that re-read on a change (`onReceive` in a view body must not build a new
    /// publisher on every redraw; the console redraws at the deck publish rate). Each drops the replayed first value.
    func tabChanges(for viewModel: StudioViewModel) -> AnyPublisher<LibraryTab, Never> {
        if let cachedTabChanges { return cachedTabChanges }
        let shared = viewModel.$selectedLibraryTab.dropFirst().share().eraseToAnyPublisher()
        cachedTabChanges = shared
        return shared
    }

    func settingsChanges(for viewModel: StudioViewModel) -> AnyPublisher<Void, Never> {
        if let cachedSettingsChanges { return cachedSettingsChanges }
        let shared = viewModel.$settings.dropFirst().map { _ in () }.share().eraseToAnyPublisher()
        cachedSettingsChanges = shared
        return shared
    }

    func themeChanges(for viewModel: StudioViewModel) -> AnyPublisher<Void, Never> {
        if let cachedThemeChanges { return cachedThemeChanges }
        let shared = viewModel.$colorTheme.dropFirst().map { _ in () }.share().eraseToAnyPublisher()
        cachedThemeChanges = shared
        return shared
    }

    func queueChanges(for viewModel: StudioViewModel) -> AnyPublisher<Void, Never> {
        if let cachedQueueChanges { return cachedQueueChanges }
        let shared = viewModel.queue.$items.dropFirst().map { _ in () }.share().eraseToAnyPublisher()
        cachedQueueChanges = shared
        return shared
    }

    /// The local library's song count (replays the current value to a new subscriber, then only changes).
    func libraryCountChanges(for viewModel: StudioViewModel) -> AnyPublisher<Int, Never> {
        if let cachedLibraryCount { return cachedLibraryCount }
        let publisher = viewModel.$localLibraryFiles.map(\.count).removeDuplicates().eraseToAnyPublisher()
        cachedLibraryCount = publisher
        return publisher
    }

    /// The enabled streaming services (replays the current value, then only changes).
    func enabledServicesChanges(for viewModel: StudioViewModel) -> AnyPublisher<[StreamingService], Never> {
        if let cachedEnabledServices { return cachedEnabledServices }
        let publisher = viewModel.$settings.map(\.enabledServices).removeDuplicates().eraseToAnyPublisher()
        cachedEnabledServices = publisher
        return publisher
    }

    /// The shared "fit inputs changed" publisher (see `StudioViewModel.crateFitInputs`).
    func fitInputs(for viewModel: StudioViewModel) -> AnyPublisher<Void, Never> {
        if let cachedFitInputs { return cachedFitInputs }
        let shared = viewModel.makeCrateFitInputs().share().eraseToAnyPublisher()
        cachedFitInputs = shared
        return shared
    }

    /// Chooses a source: the table starts from that source's own order again.
    func select(_ newSource: CrateSource) {
        guard newSource != source else { return }
        source = newSource
        sortIsUserChosen = false
        arrangingCrate = nil
    }

    /// The table sorted by a column (the user's choice).
    func userSorted(_ newSort: TrackSort) {
        sort = newSort
        sortIsUserChosen = true
    }
}

extension StudioViewModel {
    /// Collapsed / Browse / Full (the stored request; see `CrateShellLayout` for what is shown).
    public var crateBrowseState: CrateBrowseState {
        get {
            if showFullLibrarySheet { return .full }
            return isLibraryExpanded ? .browse : .collapsed
        }
        set {
            switch newValue {
            case .collapsed:
                showFullLibrarySheet = false
                isLibraryExpanded = false
            case .browse:
                showFullLibrarySheet = false
                isLibraryExpanded = true
            case .full:
                showFullLibrarySheet = true
            }
        }
    }

    /// ⌘K / ⌘F: opens the crate in Browse with the cursor in the search field, on Search everything.
    public func openCrateSearch() {
        if crateBrowseState == .collapsed { crateBrowseState = .browse }
        if crateShell.source.streamingService != nil { selectCrateSource(.searchEverything) }
        crateShell.searchFocusRequested = true
    }

    /// Esc: collapses the crate.
    public func collapseCrate() {
        crateBrowseState = .collapsed
    }

    /// Chooses a sidebar source. Opens the crate when it is collapsed. The streaming sources and the three lists the
    /// old tabs showed also set `selectedLibraryTab`, which the sign-in flows and the lessons still read.
    public func selectCrateSource(_ source: CrateSource) {
        crateShell.select(source)
        if let tab = Self.libraryTab(for: source), selectedLibraryTab != tab { selectedLibraryTab = tab }
        if crateBrowseState == .collapsed { crateBrowseState = .browse }
    }

    /// The legacy tab a source stands for (nil for sources the old tabs did not have).
    static func libraryTab(for source: CrateSource) -> LibraryTab? {
        switch source {
        case .streaming(let service): return .streaming(service)
        case .library: return .localFiles
        case .history: return .history
        case .upNext: return .queue
        case .searchEverything, .aiDJPicks, .crate, .folder, .sounds: return nil
        }
    }

    /// The source a legacy tab write means (the menu's "Show Queue", the lessons, "Add a service").
    static func crateSource(for tab: LibraryTab) -> CrateSource {
        switch tab {
        case .youtubeMusic: return .streaming(.youtubeMusic)
        case .service(let service): return .streaming(service)
        case .localFiles: return .library
        case .history: return .history
        case .queue: return .upNext
        }
    }

    /// A write to `selectedLibraryTab` from outside the crate: the shell follows it.
    func crateShellFollowsLibraryTab(_ tab: LibraryTab) {
        let wanted = Self.crateSource(for: tab)
        if Self.libraryTab(for: crateShell.source) != tab { crateShell.select(wanted) }
    }

    /// Opens or changes the crate's height. A switch between Browse and Full is a plain cut (the table must not resize
    /// frame by frame); opening from or closing to the collapsed strip keeps the fold's own transition.
    func setCrateHeight(_ state: CrateBrowseState) {
        if state == .full { crateShell.fullRequestedFromShell = true }
        if crateBrowseState == .collapsed || state == .collapsed {
            withCrateRegionSwap { crateBrowseState = state }
        } else {
            withoutCrateAnimation { crateBrowseState = state }
        }
    }

    /// The deck a song loaded from the crate lands on: the one that is not playing (never the live deck), the empty
    /// one first.
    func crateLoadTarget() -> DeckID {
        let a = deckState(.a), b = deckState(.b)
        switch (a.isPlaying, b.isPlaying) {
        case (true, false): return .b
        case (false, true): return .a
        default:
            if a.track == nil { return .a }
            if b.track == nil { return .b }
            return a.currentTime <= b.currentTime ? .a : .b
        }
    }

    /// Fires (after a short quiet) when anything the fit lights depend on changed: the songs on the decks, their
    /// tempo and key, the library index. Views refresh their rows from it, never from the decks' 30 Hz publishers.
    /// One shared publisher (`onReceive` in a view body must not get a new one on every redraw).
    var crateFitInputs: AnyPublisher<Void, Never> { crateShell.fitInputs(for: self) }
    var crateTabChanges: AnyPublisher<LibraryTab, Never> { crateShell.tabChanges(for: self) }
    var crateSettingsChanges: AnyPublisher<Void, Never> { crateShell.settingsChanges(for: self) }
    var crateThemeChanges: AnyPublisher<Void, Never> { crateShell.themeChanges(for: self) }
    var crateQueueChanges: AnyPublisher<Void, Never> { crateShell.queueChanges(for: self) }

    /// Builds the fit-inputs publisher (`CrateShellModel` keeps the one shared instance).
    func makeCrateFitInputs() -> AnyPublisher<Void, Never> {
        struct DeckKey: Equatable {
            var trackID: String?
            var isPlaying: Bool
            var manualBPM: Double?
            var bpmOverride: Double?
            var tempoMultiplier: Double
            var rate: Double
        }
        func key(_ state: DeckUIState) -> DeckKey {
            DeckKey(trackID: state.track?.id, isPlaying: state.isPlaying, manualBPM: state.manualBPM,
                    bpmOverride: state.bpmOverride, tempoMultiplier: state.tempoMultiplier,
                    rate: (state.playbackRate * 1000).rounded() / 1000)
        }
        let decks = $deckA.map(key).removeDuplicates().map { _ in () }
            .merge(with: $deckB.map(key).removeDuplicates().map { _ in () })
        let analysis = $deckAnalysis.map { _ in () }
        let index = trackLibrary.$index.dropFirst().throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .map { _ in () }
        return decks.merge(with: analysis).merge(with: index)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
