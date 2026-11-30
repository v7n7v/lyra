import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// The crate's lists: sidebar actions, the one search (results model), Up next, empty states and the streaming
/// layout store (Mac: CrateShellParts, UpNextColumn, CrateCentreColumn, CrateResultsModel, CratePaneHeader).
final class OverhaulCrateListTests: XCTestCase {

    private static func drag(_ title: String, artist: String = "", path: String) -> CrateTrackDrag {
        CrateTrackDrag(source: .local(path: path), title: title, artist: artist, durationSeconds: 60, artworkURL: nil)
    }

    // MARK: Sidebar and crates

    func testSidebarCratesAreCreatedRenamedQueuedAndDeleted() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.crateScenario(box)
    }

    @MainActor
    private static func crateScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let crates = model.trackLibrary.crates
        let one = try TestAudio.writeTone(named: "one", seconds: 2, in: box.directory)
        let two = try TestAudio.writeTone(named: "two", seconds: 2, in: box.directory)

        // An empty name becomes "New crate" and the new crate is selected.
        let crate = try XCTUnwrap(model.commitNewCrate(named: "   "))
        XCTAssertEqual(crate.name, "New crate")
        XCTAssertEqual(model.crateShell.source, .crate(crate.id))

        model.commitCrateRename(crate.id, to: "  Warm-up  ")
        XCTAssertEqual(crates.crate(withID: crate.id)?.name, "Warm-up")
        model.commitCrateRename(crate.id, to: "   ")
        XCTAssertEqual(crates.crate(withID: crate.id)?.name, "Warm-up", "an empty rename keeps the name")

        // The sidebar lists it; the header counts its songs and enables Arrange from two songs on.
        XCTAssertTrue(model.crateSidebarSections().flatMap(\.rows).contains { $0.source == .crate(crate.id) })
        XCTAssertEqual(model.crateHeader(for: crate.id).countText, "0 songs")
        XCTAssertFalse(model.crateHeader(for: crate.id).canQueueAll)
        model.dropOnCrateRow([drag("Alpha", path: one.path)], crate: crate.id)
        XCTAssertEqual(model.crateHeader(for: crate.id).countText, "1 song")
        XCTAssertFalse(model.crateHeader(for: crate.id).canArrange)
        model.dropOnCrateRow([drag("Beta", path: two.path)], crate: crate.id)
        let header = model.crateHeader(for: crate.id)
        XCTAssertEqual(header.countText, "2 songs")
        XCTAssertTrue(header.canArrange)
        XCTAssertTrue(header.canQueueAll)

        // Queue All Songs fills Up next in crate order, once.
        model.queueAllSongs(ofCrate: crate.id)
        XCTAssertEqual(model.queue.items.map(\.title), ["Alpha", "Beta"])
        XCTAssertTrue(model.statusMessage.contains("Warm-up"), model.statusMessage)

        // Arrange toggles the flag the centre column reads (and selects the crate).
        model.selectCrateSource(.library)
        model.toggleArrangingCrate(crate.id)
        XCTAssertEqual(model.crateShell.arrangingCrate, crate.id)
        XCTAssertEqual(model.crateShell.source, .crate(crate.id))
        model.toggleArrangingCrate(crate.id)
        XCTAssertNil(model.crateShell.arrangingCrate)

        // Deleting the selected crate falls back to the library; the songs stay where they are.
        model.deleteCrate(crate.id)
        XCTAssertNil(crates.crate(withID: crate.id))
        XCTAssertEqual(model.crateShell.source, .library)
        XCTAssertEqual(model.queue.items.count, 2)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testResultsMenuQueuesAndSavesTheSongsShown() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.resultsMenuScenario(box)
    }

    @MainActor
    private static func resultsMenuScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let one = try TestAudio.writeTone(named: "alpha - one", seconds: 2, in: box.directory)
        let two = try TestAudio.writeTone(named: "beta - two", seconds: 2, in: box.directory)
        model.addLocalFiles([one, two])
        model.selectCrateSource(.library)
        let owner = UUID()
        model.crateShell.results.attach(model, owner: owner)
        defer { model.crateShell.results.detach(owner: owner) }
        XCTAssertEqual(model.crateShell.results.rows.count, 2)

        XCTAssertEqual(model.crateSourceName, "Library")
        model.queueAllShownCrateRows()
        XCTAssertEqual(model.queue.items.count, 2)

        // Plain search names a new crate "New crate"; any other source names it after itself.
        model.selectCrateSource(.searchEverything)
        XCTAssertEqual(model.crateSourceName, "Search")
        model.crateShell.searchText = String(repeating: "x", count: 80)
        XCTAssertEqual(model.crateSourceName.count, 40, "a search names the source with its first 40 characters")
        model.crateShell.searchText = ""
        model.selectCrateSource(.library)
        model.addAllShownCrateRowsToNewCrate()
        let created = try XCTUnwrap(model.trackLibrary.crates.crates.first)
        XCTAssertEqual(created.name, "Library")
        XCTAssertEqual(created.tracks.count, 2)
        model.selectCrateSource(.history)
        XCTAssertEqual(model.crateSourceName, "History")
        model.selectCrateSource(.upNext)
        XCTAssertEqual(model.crateSourceName, "Up next")
        model.selectCrateSource(.aiDJPicks)
        XCTAssertEqual(model.crateSourceName, "AI DJ picks")
        model.selectCrateSource(.crate(created.id))
        XCTAssertEqual(model.crateSourceName, "Library")
        model.selectCrateSource(.streaming(.youtubeMusic))
        XCTAssertEqual(model.crateSourceName, StreamingService.youtubeMusic.displayName)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: The one search

    func testTheResultsModelSearchesTheIndexAfterAShortQuietAndCountsTheSources() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.searchScenario(box)
    }

    @MainActor
    private static func searchScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let one = try TestAudio.writeTone(named: "alpha - first", seconds: 2, in: box.directory)
        let two = try TestAudio.writeTone(named: "beta - second", seconds: 2, in: box.directory)
        let three = try TestAudio.writeTone(named: "gamma - third", seconds: 2, in: box.directory)
        model.addLocalFiles([one, two, three])
        model.selectCrateSource(.library)

        let results = model.crateShell.results
        XCTAssertFalse(results.isAttached)
        XCTAssertFalse(results.hasRefreshed)
        let owner = UUID()
        results.attach(model, owner: owner)
        XCTAssertTrue(results.isAttached)
        XCTAssertTrue(results.hasRefreshed, "attaching runs the first search at once")
        XCTAssertEqual(results.rows.count, 3)
        XCTAssertEqual(results.counts.library, 3)
        XCTAssertEqual(results.counts.everything, 3)
        XCTAssertEqual(results.counts.upNext, 0)
        XCTAssertEqual(results.rows.map(\.position), [1, 2, 3])

        // Typing refreshes after a short quiet (70 ms), not per keystroke.
        model.crateShell.searchText = "bet"
        model.crateShell.searchText = "beta"
        await waitUntil(5, "search narrowed to one row") { results.rows.count == 1 }
        XCTAssertEqual(results.rows.first?.result.record.id, two.path)

        // A filter refreshes it too, and clearing everything brings the rows back.
        model.crateShell.searchText = ""
        await waitUntil(5, "all rows again") { results.rows.count == 3 }

        // A stale view that is still fading out must not detach its successor.
        let successor = UUID()
        results.attach(model, owner: successor)
        results.detach(owner: owner)
        XCTAssertTrue(results.isAttached)
        results.detach(owner: successor)
        XCTAssertFalse(results.isAttached)

        // A source that no longer exists falls back to Search everything.
        let crate = model.trackLibrary.crates.create(name: "Temp")
        results.attach(model, owner: owner)
        model.selectCrateSource(.crate(crate.id))
        await waitUntil(5, "crate selected") { model.crateShell.source == .crate(crate.id) }
        model.trackLibrary.crates.delete(crate.id)
        await waitUntil(5, "fell back to Search everything") { model.crateShell.source == .searchEverything }
        results.detach(owner: owner)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Empty states and sorting

    func testEmptyStatesUseTheMacsWordingAndLiteChangesTwoLines() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.emptyStateScenario(box)
    }

    @MainActor
    private static func emptyStateScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let shell = model.crateShell

        var state = model.crateEmptyState()
        XCTAssertEqual(state.title, "No songs yet")
        XCTAssertEqual(state.detail, "Add audio files or a folder, or drop them here (MP3, WAV, FLAC, M4A, AIFF, AAC).")
        XCTAssertTrue(state.offersAdd)
        XCTAssertFalse(state.offersClearFilters)

        shell.select(.history)
        XCTAssertEqual(model.crateEmptyState().title, "Nothing played yet")
        shell.select(.upNext)
        XCTAssertEqual(model.crateEmptyState().detail, "Press Return on a song, or drag it onto Up next.")
        XCTAssertEqual(model.crateEmptyState(lite: true).detail, "Press a song's + key, or drag it onto Up next.")
        shell.select(.aiDJPicks)
        XCTAssertEqual(model.crateEmptyState().title, "No AI DJ picks waiting")
        shell.select(.crate(UUID()))
        XCTAssertEqual(model.crateEmptyState().title, "This crate is empty")
        XCTAssertEqual(model.crateEmptyState().detail, "Drag songs onto it in the sidebar, or use Add to Crate on a song.")
        XCTAssertEqual(model.crateEmptyState(lite: true).detail, "Right-click a song and choose Add to Crate.")

        // A search or a filter changes it to "No songs match" and offers to clear the filters.
        shell.select(.library)
        shell.searchText = "zzz"
        state = model.crateEmptyState()
        XCTAssertEqual(state.title, "No songs match")
        XCTAssertEqual(state.detail, "Try fewer words, or remove a filter.")
        XCTAssertEqual(model.crateEmptyState(lite: true).detail, "Try fewer words.")
        XCTAssertFalse(state.offersAdd)
        XCTAssertFalse(state.offersClearFilters, "no filters, so nothing to clear")
        shell.searchText = ""
        shell.filters = TrackFilters(genre: "dub")
        XCTAssertTrue(model.crateEmptyState().offersClearFilters)
        model.clearCrateFilters()
        XCTAssertTrue(shell.filters.isEmpty)

        // The table's sort is the user's once chosen, else the source's own.
        let byTitle = TrackSort(key: .title, ascending: false)
        model.crateUserSorted(byTitle)
        XCTAssertEqual(model.crateEffectiveSort, byTitle)
        model.selectCrateSource(.history)
        XCTAssertFalse(shell.sortIsUserChosen)
        XCTAssertNotEqual(model.crateEffectiveSort, byTitle)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Up next

    func testUpNextRowsReorderDropAndAskBeforeClearing() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.upNextScenario(box)
    }

    @MainActor
    private static func upNextScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let files = try (1...4).map { try TestAudio.writeTone(named: "song\($0)", seconds: 2, in: box.directory) }
        let q = model.queue
        XCTAssertNil(model.crateNextUpRow(), "Nothing queued")
        q.append(files.prefix(3).enumerated().map { QueueItem(source: .local(path: $0.element.path), title: "Song \($0.offset + 1)", artist: "A") })
        XCTAssertEqual(model.crateUpNextRows().map(\.title), ["Song 1", "Song 2", "Song 3"])
        XCTAssertEqual(model.crateNextUpRow()?.title, "Song 1")
        XCTAssertEqual(model.crateUpNextRows(limit: 2).count, 2)

        // Drag Song 3 to the front (the rows as shown).
        model.moveUpNextRows(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(q.items.map(\.title), ["Song 3", "Song 1", "Song 2"])

        // A drop between rows and at the end.
        model.dropOnUpNext([drag("Song 4", path: files[3].path)], atVisibleIndex: 1)
        XCTAssertEqual(q.items.map(\.title), ["Song 3", "Song 4", "Song 1", "Song 2"])
        model.dropOnUpNextEnd([drag("Song 4", path: files[3].path)])
        XCTAssertEqual(q.items.count, 4, "a song already waiting is not queued twice")
        XCTAssertEqual(model.statusMessage, "Already in the queue")

        // Played songs keep their slots when the waiting ones move.
        q.markPlayed(q.items[0].id)
        XCTAssertEqual(model.crateUpNextRows().map(\.title), ["Song 4", "Song 1", "Song 2"], "played songs are not rows")
        model.moveUpNextRows(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(q.items.map(\.title), ["Song 3", "Song 1", "Song 2", "Song 4"])

        // Play next moves a waiting song to the front of the waiting run.
        let last = try XCTUnwrap(model.crateUpNextRows().last)
        model.playUpNextRowNext(last)
        XCTAssertEqual(q.upcoming.first?.title, "Song 4")

        // "Clear Queue…" asks first when more than one song would go.
        XCTAssertTrue(model.requestClearQueue())
        XCTAssertEqual(q.items.count, 4)
        q.clear()
        q.append([QueueItem(source: .local(path: files[0].path), title: "Only", artist: "")])
        XCTAssertFalse(model.requestClearQueue(), "one song is cleared without asking")
        XCTAssertTrue(q.items.isEmpty)

        XCTAssertEqual(StudioViewModel.upNextDropZoneText(targeted: false), "Drop songs here to queue them")
        XCTAssertEqual(StudioViewModel.upNextDropZoneText(targeted: true), "Release to queue it")
        model.setUpNextFolded(true)
        XCTAssertTrue(model.crateShell.upNextFolded)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testSmartOrderRunsOnceAndReportsTheArc() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.smartOrderScenario(box)
    }

    @MainActor
    private static func smartOrderScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let a = try TestAudio.writeClickTrack(named: "a", bpm: 120, seconds: 6, in: box.directory)
        let b = try TestAudio.writeClickTrack(named: "b", bpm: 126, seconds: 6, in: box.directory)
        model.queue.append([QueueItem(source: .local(path: a.path), title: "A", artist: ""),
                            QueueItem(source: .local(path: b.path), title: "B", artist: "")])
        model.updateAutopilotSettings { $0.arc = .build }
        XCTAssertFalse(model.crateShell.isOrdering)
        model.runUpNextSmartOrder()
        XCTAssertTrue(model.crateShell.isOrdering)
        model.runUpNextSmartOrder()   // ignored while one runs
        await waitUntil(60, "Smart Order finished") { !model.crateShell.isOrdering }
        XCTAssertEqual(model.statusMessage, "Smart Order applied (build)")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Legacy tabs and labels

    func testLibraryTabItemsAndLabelsKeepTheMacsWording() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.tabScenario(box)
    }

    @MainActor
    private static func tabScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(model.queueTabLabel, "Queue")
        XCTAssertEqual(model.libraryTabItems(queueLabel: model.queueTabLabel).map(\.title),
                       ["Streaming", "Local Files", "History", "Queue"])
        model.queue.append([QueueItem(source: .local(path: box.directory.appendingPathComponent("x.wav").path), title: "X", artist: "")])
        XCTAssertEqual(model.queueTabLabel, "Queue 1")
        XCTAssertEqual(model.crateSummary, "0 Local • 0 History • 1 Queued")

        model.selectedLibraryTab = .history
        XCTAssertTrue(model.isLibraryTabSelected(.history))
        XCTAssertFalse(model.isLibraryTabSelected(.streaming(.youtubeMusic)))
        model.selectedLibraryTab = .streaming(.youtubeMusic)
        XCTAssertTrue(model.isLibraryTabSelected(.streaming(.youtubeMusic)), "any streaming tab counts as Streaming")
        XCTAssertEqual(model.libraryTabItems(queueLabel: "Queue").first?.id, "streaming")
        XCTAssertEqual(StudioViewModel.minimumCrateHeight, 240)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Streaming layout

    func testTheStreamingCrateStartsOnOnePaneOnceAndKeepsTheUsersChoice() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.layoutStoreScenario(box)
    }

    @MainActor
    private static func layoutStoreScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let enabled = model.settings.enabledServices
        XCTAssertTrue(enabled.contains(.youtubeMusic))

        model.crateStreamingSourceDidAppear(service: .youtubeMusic)
        XCTAssertEqual(model.crateStreamingLayout.mode, .leftOnly, "single pane is the default in the crate")
        XCTAssertEqual(model.crateStreamingLayout.visibleSides, [.left])
        XCTAssertTrue(model.defaults.bool(forKey: StudioViewModel.cratePaneMigrationKey))
        XCTAssertEqual(model.crateStreamingLayout.left.service, .youtubeMusic)

        // The user picks two panes; the one-time migration never touches it again, and it is persisted.
        model.crateLayoutStore.update(tab: CrateLayoutStore.sharedKey, enabled: enabled) { $0.settingMode(.split) }
        model.crateStreamingSourceDidAppear(service: .youtubeMusic)
        XCTAssertEqual(model.crateStreamingLayout.mode, .split)
        let reloaded = CrateLayoutStore(defaults: model.defaults)
        XCTAssertEqual(reloaded.layout(for: .youtubeMusic, enabled: enabled).mode, .split)
        XCTAssertEqual(model.crateSlotsToSyncLogin.count, 1, "two panes of one service: one login to sync")

        XCTAssertEqual(StudioViewModel.cratePaneCompactBreakpoint, 460)
        XCTAssertEqual(StudioViewModel.cratePaneSearchPrompt(for: .youtubeMusic), "Search songs, artists, remixes…")
        XCTAssertEqual(StudioViewModel.cratePaneSearchPrompt(for: .spotify), "Search Spotify…")
        XCTAssertEqual(StudioViewModel.cratePaneSearchURL(for: .youtubeMusic, query: "dub")?.absoluteString.contains("dub"), true)
        XCTAssertFalse(model.loadCopiedYouTubeVideo("not a link", on: .a))
        XCTAssertEqual(model.crateLoginSyncStatusMessage(), "Synced YouTube Music login to Deck A & Deck B")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }
}
