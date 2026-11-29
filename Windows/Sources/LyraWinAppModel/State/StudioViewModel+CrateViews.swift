import Foundation
import LyraCore
import LyraWinAudio

// The non-drawing half of the crate's SwiftUI views on the Mac, so the Windows UI draws from the model and owns no
// rules. One section per Mac file:
//   Views/Crate/CrateShellParts.swift   (collapsed strip data, sources sidebar actions)
//   Views/Crate/UpNextColumn.swift      (the AI DJ card, "When it ends", the queue rows and their actions)
//   Views/Crate/CrateCentreColumn.swift (sort, empty states, file drops, the crate header's Queue All)
//   Views/Crate/CrateSearchHeader.swift (the source's display name, the results menu actions, `CrateSearchFocus`)
//   Views/Crate/ServicesMenu.swift      (the legacy Library tab items)
//   Views/Crate/LibraryDrawerView.swift (the summary and queue labels)
//   Views/Lite/LiteCrateBrowse.swift    (its own empty-state wording)
// Names, wording and limits are the Mac's.

// MARK: - CrateShellParts.swift: collapsed strip

extension StudioViewModel {
    /// The track ID loaded on each deck (what "ON A / ON B" and the deck edges compare).
    public func crateDeckTrackIDs() -> [DeckID: String] {
        var ids: [DeckID: String] = [:]
        for deck in DeckID.allCases { if let id = deckState(deck).track?.id { ids[deck] = id } }
        return ids
    }

    /// The Up next rows (all of them, or the first `limit`), with the fit lights against the playing deck.
    public func crateUpNextRows(limit: Int? = nil) -> [UpNextRow] {
        if let limit {
            return UpNextBuilder.rows(
                items: queue.items, playedIDs: Set(queue.playedIDs), autoAddedIDs: queue.autoAddedIDs,
                deckTrackIDs: crateDeckTrackIDs(), reference: mixFitReference(for: nil), limit: limit,
                record: { [trackLibrary] in trackLibrary.index.record(id: $0) })
        }
        return UpNextBuilder.rows(
            items: queue.items, playedIDs: Set(queue.playedIDs), autoAddedIDs: queue.autoAddedIDs,
            deckTrackIDs: crateDeckTrackIDs(), reference: mixFitReference(for: nil),
            record: { [trackLibrary] in trackLibrary.index.record(id: $0) })
    }

    /// The next song for the collapsed strip's "Up next" line (nil: "Nothing queued").
    public func crateNextUpRow() -> UpNextRow? { crateUpNextRows(limit: 1).first }

    /// The collapsed strip's right-hand AI DJ readout: shown only while the card is on.
    public func crateCollapsedAIReadout() -> (card: AIDJCardModel, text: String)? {
        let card = crateAICard(next: nil)
        guard card.isOn else { return nil }
        return (card, card.countdown.map { "AI DJ · \($0)" } ?? "AI DJ")
    }

    /// Opens the crate from the collapsed strip (a click on the strip, its chevron or its Up next text).
    public func openCrateFromStrip(_ source: CrateSource?) {
        withCrateRegionSwap {
            if let source { selectCrateSource(source) } else { crateBrowseState = .browse }
        }
    }
}

// MARK: - CrateShellParts.swift: sources sidebar

extension StudioViewModel {
    /// The sidebar's sections for the current crates, folders, counts and enabled services.
    public func crateSidebarSections() -> [CrateSidebarSection] {
        CrateSidebarBuilder.sections(crates: trackLibrary.crates.crates, folders: crateShell.results.folders,
                                     counts: crateShell.results.counts, enabledServices: settings.enabledServices)
    }

    /// The sidebar's "New crate" row, committed. An empty name becomes "New crate"; at the limit it only says so.
    @discardableResult
    public func commitNewCrate(named draft: String) -> Crate? {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trackLibrary.crates.canCreate else {
            statusMessage = "That is the most crates Lyra keeps"
            return nil
        }
        let crate = trackLibrary.crates.create(name: name.isEmpty ? "New crate" : name)
        selectCrateSource(.crate(crate.id))
        return crate
    }

    /// A rename committed from the sidebar (an empty name keeps the old one).
    public func commitCrateRename(_ id: UUID, to draft: String) {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { trackLibrary.crates.rename(id, to: name) }
    }

    /// "Queue All Songs" on a crate.
    public func queueAllSongs(ofCrate id: UUID) {
        guard let crate = trackLibrary.crates.crate(withID: id) else { return }
        let items = crate.tracks.map {
            CrateTrackDrag(source: $0.source, title: $0.title, artist: $0.artist, durationSeconds: $0.durationSeconds,
                           artworkURL: $0.artworkURL).queueItem
        }.filter { CrateStore.isValid($0.source) }
        QueueIntake.add(items, from: crate.name, to: self)
    }

    /// "Delete Crate…" confirmed: a selected crate falls back to Library first.
    public func deleteCrate(_ id: UUID) {
        if crateShell.source == .crate(id) { selectCrateSource(.library) }
        trackLibrary.crates.delete(id)
    }

    /// "Arrange Songs" / "Done Arranging" (the crate header's button toggles the same flag).
    public func toggleArrangingCrate(_ id: UUID, selectingIt: Bool = true) {
        if selectingIt { selectCrateSource(.crate(id)) }
        crateShell.arrangingCrate = crateShell.arrangingCrate == id ? nil : id
    }

    /// A song (or songs) dropped on a crate row in the sidebar.
    public func dropOnCrateRow(_ drags: [CrateTrackDrag], crate id: UUID) {
        addToCrate(drags, crate: id)
    }
}

// MARK: - UpNextColumn.swift

extension StudioViewModel {
    /// The AI DJ card's content from what the key shows and the Autopilot's phase and plan (read, not observed: the
    /// views redraw from the key status, which publishes at most twice a second).
    public func crateAICard(next: String?) -> AIDJCardModel {
        AIDJCardModel.make(status: aiDJMerge.keyStatus, phase: autopilot.phase, planSummary: autopilot.planSummary,
                           nextTitle: next ?? autopilot.nextItem?.title)
    }

    /// The genre "When it ends" names: the set's own genre when it picks songs for you, else what the continuation
    /// heard in the last songs.
    public func crateWhenItEndsGenre() -> String? {
        let setup = aiDJSetup
        if setup.source == .pickForMe { return setup.request.genre.displayName }
        return aiDJMerge.lastGenreGuess.genre?.displayName
    }

    /// "When it ends: keep going · <genre>": one click flips it between keeping going and stopping.
    public func toggleWhenQueueEnds() {
        updateAIDJSetup { $0.whenQueueEnds = WhenItEndsLine.toggled($0.whenQueueEnds) }
    }

    /// The "When it ends" line and its hover help.
    public var crateWhenItEndsLine: (text: String, help: String, keepsGoing: Bool) {
        let behavior = aiDJSetup.whenQueueEnds
        return (WhenItEndsLine.text(behavior, genre: crateWhenItEndsGenre()), WhenItEndsLine.help(behavior),
                behavior == .keepGoing)
    }

    /// Up next header: the Smart Order key. Runs once at a time (`crateShell.isOrdering`).
    public func runUpNextSmartOrder() {
        guard !crateShell.isOrdering else { return }
        crateShell.isOrdering = true
        let chosenArc = autopilot.settings.arc
        Task { @MainActor in
            await queue.smartOrder(using: analysisService, arc: chosenArc)
            crateShell.isOrdering = false
            statusMessage = "Smart Order applied (\(QueueIntake.arcName(chosenArc)))"
            reportTutorial(.smartOrdered)
        }
    }

    /// "Clear Queue…": more than one song asks first (returns true when the caller should confirm), else clears.
    public func requestClearQueue() -> Bool {
        if queue.items.count > 1 { return true }
        queue.clear()
        return false
    }

    /// A row's Load A / Load B / the idle deck: a crate load (never the live deck for "idle").
    public func loadUpNextRow(_ row: UpNextRow, on deck: DeckID) {
        loadCrateTrack(CrateTrackDrag(source: row.source, title: row.title, artist: row.artist,
                                      durationSeconds: row.durationSeconds, artworkURL: row.artworkURL), on: deck)
    }

    /// Moves the song to the front of the waiting run (after the one on a deck, when that one is still queued).
    public func playUpNextRowNext(_ row: UpNextRow) {
        guard let item = queue.item(withID: row.id) else { return }
        playCrateTrackNext(CrateTrackDrag(source: item.source, title: item.title, artist: item.artist,
                                          durationSeconds: item.durationSeconds, artworkURL: item.artworkURL))
    }

    /// A drop on the zone under the list (or on the folded rail): queue at the end.
    public func dropOnUpNextEnd(_ drags: [CrateTrackDrag]) {
        for drag in drags { queueCrateTrack(drag, at: nil) }
    }

    /// A drop between rows: `index` counts the rows as shown (played songs hidden).
    public func dropOnUpNext(_ drags: [CrateTrackDrag], atVisibleIndex index: Int) {
        let target = UpNextBuilder.queueIndex(forVisibleIndex: index, items: queue.items, playedIDs: Set(queue.playedIDs))
        for drag in drags { queueCrateTrack(drag, at: target) }
    }

    /// Reorders within the waiting songs; played songs keep their slots. `source` and `destination` index the rows
    /// as shown (the waiting songs).
    public func moveUpNextRows(from source: IndexSet, to destination: Int) {
        let played = Set(queue.playedIDs)
        let waiting = queue.items.enumerated().filter { !played.contains($0.element.id) }.map(\.offset)
        guard !waiting.isEmpty else { return }
        let sources = IndexSet(source.compactMap { $0 < waiting.count ? waiting[$0] : nil })
        let target = destination < waiting.count ? waiting[destination] : (waiting.last ?? 0) + 1
        queue.move(fromOffsets: sources, toOffset: target)
    }

    /// Up next folded into its rail, or unfolded (a clean cut).
    public func setUpNextFolded(_ folded: Bool) {
        withoutCrateAnimation { crateShell.upNextFolded = folded }
    }

    /// The text of the drop zone under the list.
    public static func upNextDropZoneText(targeted: Bool) -> String {
        targeted ? "Release to queue it" : "Drop songs here to queue them"
    }
}

// MARK: - CrateCentreColumn.swift / CrateSearchHeader.swift / LiteCrateBrowse.swift

/// What the song table says when it has no rows.
public struct CrateEmptyStateContent: Equatable, Sendable {
    public var symbol: String
    public var title: String
    public var detail: String
    /// The state offers "Add Music".
    public var offersAdd: Bool
    /// The state offers "Clear Filters" (only when there are filters and no "Add Music").
    public var offersClearFilters: Bool
    /// The state offers "Sign in to YouTube Music" (an empty library on a PC that has not signed in yet).
    public var offersSignIn: Bool = false
}

extension StudioViewModel {
    /// The table's sort: the user's choice once made, else the source's own order or best fit.
    public var crateEffectiveSort: TrackSort {
        CrateSearchRules.effectiveSort(crateShell.sort, userChose: crateShell.sortIsUserChosen, source: crateShell.source)
    }

    /// A click on a column header.
    public func crateUserSorted(_ sort: TrackSort) { crateShell.userSorted(sort) }

    /// The empty state for the open source. `lite` picks the Lite console's wording where it differs.
    public func crateEmptyState(lite: Bool = false) -> CrateEmptyStateContent {
        let shell = crateShell
        let hasFilters = !shell.filters.isEmpty
        let searching = !shell.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        func make(_ symbol: String, _ title: String, _ detail: String, add: Bool = false, signIn: Bool = false) -> CrateEmptyStateContent {
            CrateEmptyStateContent(symbol: symbol, title: title, detail: detail, offersAdd: add,
                                   offersClearFilters: !add && hasFilters, offersSignIn: signIn && !isYouTubeSignedIn)
        }
        if searching || hasFilters {
            return make("magnifyingglass", "No songs match", lite ? "Try fewer words." : "Try fewer words, or remove a filter.")
        }
        switch shell.source {
        case .library, .searchEverything, .folder:
            return make("music.note.list", "No songs yet",
                        "Add audio files or a folder, or drop them here (MP3, WAV, FLAC, M4A, AIFF, AAC).", add: true, signIn: true)
        case .history:
            return make("clock.arrow.circlepath", "Nothing played yet", "Songs you play on Deck A or B show up here.")
        case .upNext:
            return make("list.number", "Nothing queued",
                        lite ? "Press a song's + key, or drag it onto Up next." : "Press Return on a song, or drag it onto Up next.")
        case .aiDJPicks:
            return make("wand.and.stars", "No AI DJ picks waiting", "Songs the AI DJ adds to the queue are listed here.")
        case .crate:
            return make("tray", "This crate is empty",
                        lite ? "Right-click a song and choose Add to Crate."
                             : "Drag songs onto it in the sidebar, or use Add to Crate on a song.")
        case .streaming:
            return make("music.note", "", "")
        case .sounds:
            // TODO(windows): the sound pads' pane is not ported yet (the Mac shows its bank here); Core's source is handled so the build is exhaustive.
            return make("speaker.wave.2", "Sound pads are not on Windows yet", "")
        }
    }

    /// "Clear Filters" on the empty state.
    public func clearCrateFilters() { crateShell.filters = TrackFilters() }

    /// Files dropped on the song list or chosen with "Add Music" / "Add Files or a Folder…".
    public func addDroppedFiles(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        addLocalFiles(files)
    }

    /// The open source's name (the results menu uses it for the queue's source label and a new crate's name).
    public var crateSourceName: String {
        let shell = crateShell
        switch shell.source {
        case .searchEverything: return shell.searchText.isEmpty ? "Search" : String(shell.searchText.prefix(40))
        case .upNext: return "Up next"
        case .history: return "History"
        case .aiDJPicks: return "AI DJ picks"
        case .library: return "Library"
        case .crate(let id): return trackLibrary.crates.crate(withID: id)?.name ?? "Crate"
        case .folder(let path): return CrateSidebarBuilder.folderTitle(path)
        case .streaming(let service): return service.displayName
        case .sounds: return "Sounds"
        }
    }

    /// Results menu: "Queue All N Shown".
    public func queueAllShownCrateRows() {
        let rows = crateShell.results.rows
        QueueIntake.add(rows.map { CrateTrackDrag(record: $0.result.record).queueItem }.filter { CrateStore.isValid($0.source) },
                        from: crateSourceName, to: self)
    }

    /// Results menu: "Add All Shown to Crate" (an existing crate).
    public func addAllShownCrateRows(toCrate id: UUID) {
        addToCrate(crateShell.results.rows.map { CrateTrackDrag(record: $0.result.record) }, crate: id)
    }

    /// Results menu: "Add All Shown to Crate > New Crate…" (named after the source; "New crate" for plain search).
    public func addAllShownCrateRowsToNewCrate() {
        createCrate(named: crateSourceName == "Search" ? "New crate" : crateSourceName,
                    adding: crateShell.results.rows.map { CrateTrackDrag(record: $0.result.record) })
    }

    /// The open crate's header ("name", "N songs") and whether Arrange / Queue All are enabled.
    public func crateHeader(for id: UUID) -> (name: String, countText: String, canArrange: Bool, canQueueAll: Bool) {
        let crate = trackLibrary.crates.crate(withID: id)
        let count = crate?.tracks.count ?? 0
        return (crate?.name ?? "Crate", "\(count) song\(count == 1 ? "" : "s")", count >= 2, count > 0)
    }

    /// The crate shell's height buttons: Full <-> Browse is a clean cut; the chevron collapses.
    public func toggleCrateFull(isForcedFull: Bool) {
        guard !isForcedFull else { return }
        setCrateHeight(crateBrowseState == .full ? .browse : .full)
    }

    /// "Open Crate" on the not-enough-room bar of the old drawer.
    public func openFullCrate() { showFullLibrarySheet = true }
}

/// Whether the open crate's search field has the keyboard (Esc clears a non-empty search instead of collapsing the
/// crate). Mac: statics of `CrateSearchFocus` in CrateSearchHeader.swift; the Windows search box sets them.
@MainActor
public enum CrateSearchFocus {
    public static var isFocused = false
    /// A crate name field in the sidebar (rename / new crate) is open: Esc cancels it instead of collapsing the crate.
    public static var isNaming = false
    /// Posted (the Mac: a `PassthroughSubject`) when Esc asks the open name field to cancel. The sidebar sets this.
    public static var cancelNamingHandler: (() -> Void)?
    public static func requestCancelNaming() { cancelNamingHandler?() }
}

// MARK: - ServicesMenu.swift / LibraryDrawerView.swift

/// One tab of the legacy Library bar.
public struct LibraryTabItem: Identifiable {
    public let tab: LibraryTab
    public let title: String
    public var id: String { tab.streamingService != nil ? "streaming" : tab.id }
}

extension StudioViewModel {
    /// Tabs in display order: Streaming (every service, chosen per pane), Local Files, History, Queue.
    /// The streaming services share one crate, so they no longer need a tab each.
    public func libraryTabItems(queueLabel: String) -> [LibraryTabItem] {
        let streaming = selectedLibraryTab.streamingService != nil ? selectedLibraryTab : .youtubeMusic
        return [
            LibraryTabItem(tab: streaming, title: "Streaming"),
            LibraryTabItem(tab: .localFiles, title: "Local Files"),
            LibraryTabItem(tab: .history, title: "History"),
            LibraryTabItem(tab: .queue, title: queueLabel),
        ]
    }

    /// Whether `tab` is the selected Library tab (any streaming tab counts as "Streaming").
    public func isLibraryTabSelected(_ tab: LibraryTab) -> Bool {
        if tab.streamingService != nil { return selectedLibraryTab.streamingService != nil }
        return selectedLibraryTab == tab
    }

    /// "120 Local • 14 History • 3 Queued".
    public var crateSummary: String {
        "\(localLibraryFiles.count) Local • \(history.count) History • \(queue.upcoming.count) Queued"
    }

    /// "Queue 3" (just "Queue" when nothing waits).
    public var queueTabLabel: String {
        let queued = queue.upcoming.count
        return queued > 0 ? "Queue \(queued)" : "Queue"
    }

    /// The old drawer's minimum content height (below it: "Make the window taller to browse here").
    public nonisolated static let minimumCrateHeight: Double = 240
}
