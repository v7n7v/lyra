import Foundation
import Combine
import LyraCore
import LyraDSP

// Runs the one search for the song list: the local index
// (`searchTracks(_:in:)`), YouTube Music appended as it arrives (`searchStreamingTracks`, debounced, stale calls
// cancelled), the rows for the song table, the sidebar counts and the genre list for the filter menu.
//
// It runs while the list is on screen (`attach` / `detach`), refreshes after a short quiet (never per keystroke or per
// index write), and never touches a deck: the fit lights read `mixFitReference(for:)`.

@MainActor
final class CrateResultsModel: ObservableObject {
    @Published private(set) var rows: [SongTableRow] = []
    @Published private(set) var resultLine = ""
    /// Why the list is empty, while a search or a filter is on (nil: the list itself has no songs).
    @Published private(set) var nothingFound: ConsoleWords.NothingFound?
    @Published private(set) var counts = CrateSourceCounts()
    @Published private(set) var folders: [String] = []
    @Published private(set) var genres: [String] = []
    /// The playing deck's tempo, for the BPM chip.
    @Published private(set) var referenceBPM: Double?

    private weak var viewModel: StudioViewModel?
    private var cancellables = Set<AnyCancellable>()
    private var streamingTask: Task<Void, Never>?
    private var streamingText = ""
    private var streamingResults: [TrackSearchResult] = []
    private var localResults: [TrackSearchResult] = []
    private var folderKey = -1

    var isAttached: Bool { viewModel != nil }
    /// False until the first search ran (the table shows no "No songs yet" before that).
    @Published private(set) var hasRefreshed = false
    /// The open crate view that attached last: a view that is still fading out must not detach its successor.
    private var owner: UUID?

    func attach(_ viewModel: StudioViewModel, owner newOwner: UUID) {
        owner = newOwner
        guard self.viewModel == nil else { return }
        self.viewModel = viewModel
        let shell = viewModel.crateShell
        let library = viewModel.trackLibrary

        // What the user changes: quick.
        let interaction = shell.$source.map { _ in () }
            .merge(with: shell.$searchText.map { _ in () },
                   shell.$filters.map { _ in () },
                   shell.$sort.map { _ in () },
                   shell.$sortIsUserChosen.map { _ in () })
            .debounce(for: .milliseconds(70), scheduler: DispatchQueue.main)
        interaction
            .sink { [weak self] in self?.refresh(includingFacts: false) }
            .store(in: &cancellables)

        // What the library does by itself: calmer.
        let background = viewModel.crateFitInputs
            .merge(with: library.crates.$crates.map { _ in () },
                   viewModel.queue.$items.map { _ in () },
                   viewModel.queue.$playedIDs.map { _ in () },
                   viewModel.$history.map { _ in () },
                   viewModel.$localLibraryFiles.map { _ in () },
                   viewModel.$settings.map(\.enabledServices).removeDuplicates().map { _ in () })
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
        background
            .sink { [weak self] in self?.refresh(includingFacts: true) }
            .store(in: &cancellables)

        refresh(includingFacts: true)
    }

    func detach(owner leaving: UUID) {
        guard owner == leaving else { return }
        owner = nil
        cancellables.removeAll()
        cancelStreaming()
        localResults = []
        viewModel = nil
    }

    /// "Try again": asks YouTube Music once more for the text in the search field.
    func searchAgain() {
        streamingText = ""
        refresh(includingFacts: false)
    }

    // MARK: Refresh

    private func refresh(includingFacts: Bool) {
        guard let viewModel else { return }
        let shell = viewModel.crateShell
        let library = viewModel.trackLibrary
        let enabled = viewModel.settings.enabledServices

        // Counts, folders and genres for the sidebar and the filter menu (not on every keystroke).
        if includingFacts { refreshFacts(viewModel) }

        // A source that no longer exists (a deleted crate, a removed service) falls back to Search everything.
        let resolved = CrateSidebarBuilder.resolved(shell.source, crates: library.crates.crates, folders: folders,
                                                   enabledServices: enabled,
                                                   includesSounds: true)
        if resolved != shell.source { shell.select(resolved) }
        let source = resolved

        referenceBPM = viewModel.mixFitReference(for: nil)?.bpm
        guard source.showsSongTable else {
            cancelStreaming()
            rows = []
            hasRefreshed = true
            resultLine = ""
            nothingFound = nil
            return
        }

        let sort = CrateSearchRules.effectiveSort(shell.sort, userChose: shell.sortIsUserChosen, source: source)
        let query = CrateSearchRules.query(text: shell.searchText, filters: shell.filters, sort: sort)
        localResults = viewModel.searchTracks(query, in: source)

        let asksStreaming = CrateSearchRules.asksStreaming(text: shell.searchText, source: source, filters: shell.filters)
        updateStreaming(asks: asksStreaming, text: shell.searchText, viewModel: viewModel)
        publishRows(source: source, asksStreaming: asksStreaming, viewModel: viewModel)
    }

    private func publishRows(source: CrateSource, asksStreaming: Bool, viewModel: StudioViewModel) {
        let merged = SongListOrder.keepingPlaces(local: localResults, found: asksStreaming ? streamingResults : [])
        let now = Date()
        let dims = CratePlayedRules.dimsPlayed(in: source)
        var onDeck: [String: DeckID] = [:]
        for deck in DeckID.allCases { if let id = viewModel.deckState(deck).track?.id { onDeck[id] = deck } }
        var built: [SongTableRow] = []
        built.reserveCapacity(merged.count)
        for (offset, result) in merged.enumerated() {
            let deck = onDeck[result.id]
            let played = dims && deck == nil && CratePlayedRules.isPlayedTonight(lastPlayedAt: result.record.lastPlayedAt, now: now)
            built.append(SongTableRow.make(result: result, position: offset + 1, loadedOn: deck, isPlayed: played))
        }
        rows = built
        hasRefreshed = true
        let status = viewModel.trackLibrary.streamingStatus
        resultLine = ConsoleWords.songCount(built.count, streaming: status, asksStreaming: asksStreaming)
        let shell = viewModel.crateShell
        // The first letter of a search of everything is not a search yet.
        let shortest = source == .searchEverything ? CrateSearchRules.streamingMinimumLength : 1
        let isNarrowed = !shell.filters.isEmpty
            || shell.searchText.trimmingCharacters(in: .whitespacesAndNewlines).count >= shortest
        nothingFound = built.isEmpty && isNarrowed
            ? ConsoleWords.nothingFound(streaming: status, asksStreaming: asksStreaming, hasFilters: !shell.filters.isEmpty,
                                        isAllSongs: source == .searchEverything)
            : nil
    }

    // MARK: Sidebar facts

    private func refreshFacts(_ viewModel: StudioViewModel) {
        let library = viewModel.trackLibrary
        let queue = viewModel.queue
        let index = library.index
        let referenced = library.referencedOnlyIDs
        var libraryCount = 0
        var historyCount = 0
        for record in index.records {
            if record.origin == .library, !referenced.contains(record.id) { libraryCount += 1 }
            if record.lastPlayedAt != nil { historyCount += 1 }
        }
        // Folders change only when files are added or removed: the key is a hash of the paths (a count would miss
        // removing one file and adding another).
        let paths = viewModel.localLibraryFiles.map(\.path)
        var hasher = Hasher()
        for path in paths { hasher.combine(path) }
        let pathsKey = hasher.finalize()
        if pathsKey != folderKey {
            folderKey = pathsKey
            let found = CrateFolderGrouping.folders(paths: paths)
            folders = found.map(\.path)
            folderCounts = Dictionary(uniqueKeysWithValues: found.map { ($0.path, $0.count) })
        }
        var crateCounts: [UUID: Int] = [:]
        for crate in library.crates.crates { crateCounts[crate.id] = crate.tracks.count }
        let upcoming = queue.upcoming
        let next = CrateSourceCounts(
            everything: index.count, upNext: upcoming.count, history: historyCount,
            aiDJPicks: upcoming.filter { queue.isAutoAdded($0.id) }.count, library: libraryCount,
            crates: crateCounts, folders: folderCounts)
        if next != counts { counts = next }
        let top = index.topGenres()
        if top != genres { genres = top }
    }

    private var folderCounts: [String: Int] = [:]

    // MARK: Streaming half

    private func cancelStreaming() {
        let hadWork = streamingTask != nil || !streamingText.isEmpty
        streamingTask?.cancel()
        streamingTask = nil
        streamingText = ""
        streamingResults = []
        // A cancelled or abandoned search must not leave the status on "searching".
        if hadWork, let viewModel {
            Task { @MainActor in _ = await viewModel.searchStreamingTracks("", limit: 0) }
        }
    }

    private func updateStreaming(asks: Bool, text: String, viewModel: StudioViewModel) {
        guard asks else {
            cancelStreaming()
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != streamingText else { return }
        streamingTask?.cancel()
        streamingText = trimmed
        streamingResults = []
        streamingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: CrateSearchRules.streamingDebounce)
            guard !Task.isCancelled else { return }
            let found = await viewModel.searchStreamingTracks(trimmed, limit: CrateSearchRules.streamingLimit)
            guard let self else { return }
            guard !Task.isCancelled, self.streamingText == trimmed else {
                // A cancelled older search can finish after the newer one set "searching" and leave the status idle.
                if !self.streamingText.isEmpty { viewModel.trackLibrary.streamingStatus = .searching }
                return
            }
            self.streamingResults = found
            let shell = viewModel.crateShell
            self.publishRows(source: shell.source,
                             asksStreaming: CrateSearchRules.asksStreaming(text: shell.searchText, source: shell.source,
                                                                            filters: shell.filters),
                             viewModel: viewModel)
        }
        // "searching YouTube Music…" shows from the moment the debounce starts.
        viewModel.trackLibrary.streamingStatus = .searching
    }
}
