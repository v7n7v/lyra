import Foundation
import Combine
import SwiftUI
import LyraCore
import LyraDSP

// The song list's state: which songs it shows, the search text and the filters, and its size. The list is always on
// screen, under the decks; the bigger list (`isListBig`) folds the decks into one line.

/// Runs `body` with animations off. A change of the list's size or of Up next is a clean cut: the song table (an
/// NSTableView) and the lanes must never be laid out frame by frame.
@MainActor
func withoutCrateAnimation(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, body)
}

/// The song list's selection and search. Views observe this, never the whole view model.
@MainActor
public final class CrateShellModel: ObservableObject {
    @Published public var source: CrateSource = .searchEverything
    @Published public var searchText: String = ""
    @Published public var filters = TrackFilters()
    @Published public var sort = TrackSort()

    /// The user clicked a column header: the table keeps `sort` until the source changes. Until then a crate, History or
    /// Up next list keeps its own order and the other lists sort by best fit.
    @Published public internal(set) var sortIsUserChosen = false
    /// ⌘K / ⌘F asked for the cursor in the search field; the field takes it and clears the flag.
    @Published public var searchFocusRequested = false
    /// The user folded Up next into its rail (a low list or a narrow window does so by itself).
    @Published public var upNextFolded = false
    /// The crate whose songs are being rearranged in the centre column (nil: the table).
    @Published public var arrangingCrate: UUID?

    /// Results, counts and the streaming half of the one search (see `CrateResultsModel`). A separate store, so typing
    /// refreshes the table and the result line, not every view that reads the shell.
    let results = CrateResultsModel()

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
    /// The bigger list, or back to the decks above it.
    public func setListBig(_ big: Bool) {
        guard isListBig != big else { return }
        withoutCrateAnimation { isListBig = big }
    }

    /// ⌘K and ⌘F: the cursor in the search field. A streaming site has its own search; this one looks through your songs
    /// and YouTube Music.
    public func openCrateSearch() {
        if crateShell.source.streamingService != nil { selectCrateSource(.searchEverything) }
        crateShell.searchFocusRequested = true
    }

    /// Chooses what the list shows. A streaming site is a whole web page, so it opens in the bigger list.
    public func selectCrateSource(_ source: CrateSource) {
        pickCrateSource(source)
        if source.streamingService != nil { setListBig(true) }
    }

    private func pickCrateSource(_ source: CrateSource) {
        crateShell.select(source)
        // The streaming sites and the lists the old tabs showed also set the tab the sign-in flows still read.
        if let tab = Self.libraryTab(for: source), selectedLibraryTab != tab { selectedLibraryTab = tab }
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
        guard Self.libraryTab(for: crateShell.source) != tab else { return }
        let wanted = Self.crateSource(for: tab)
        crateShell.select(wanted)
        if wanted.streamingService != nil { setListBig(true) }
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
