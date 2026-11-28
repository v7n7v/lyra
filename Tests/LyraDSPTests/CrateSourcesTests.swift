import XCTest
@testable import LyraCore

/// U5: the crate shell's data: the sources sidebar, Up next (rows, the AI DJ card, "When it ends"), the one search's
/// rules (chips, streaming, merging, result line) and the collapsed strip's text.
final class CrateSourcesTests: XCTestCase {
    private func key(_ camelot: String) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        return (0..<12).map { MusicalKey(pitchClass: $0, isMinor: minor) }.first { $0.camelotNumber == number }!
    }

    private func record(_ path: String, title: String = "Song", bpm: Double? = nil, k: String? = nil,
                        energy: Double? = nil, origin: TrackOrigin? = nil) -> TrackRecord {
        TrackRecord(source: .local(path: path), origin: origin, title: title, artist: "Artist", bpm: bpm,
                    key: k.map(key), energy: energy)
    }

    private func result(_ record: TrackRecord) -> TrackSearchResult { TrackSearchResult(record: record, matchScore: 1) }

    // MARK: The light rule (source audit)

    /// The crate shell is flat: no glass, no blur, no shadow or glow on rows and panels (light stays in the LED lens).
    /// LyraApp is not importable from tests, so the shell's view files are read as text.
    func testShellViewsKeepTheLightRule() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = ["CrateShellParts", "UpNextColumn", "CrateShellView", "CrateSearchHeader", "CrateCentreColumn",
                     "CrateStreamingSource", "CrateStyle"].map { "Sources/LyraApp/Views/Crate/\($0).swift" }
            + ["Sources/LyraApp/Views/MainConsoleView.swift"]
        let banned = ["glassEffect", ".blur(", ".shadow(", "ultraThinMaterial", "thinMaterial", "regularMaterial",
                      "hardwarePanel(", "glowIntensity", "NSVisualEffectView", ".drawingGroup("]
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            // Comments may talk about the rule; only code is checked.
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for word in banned { XCTAssertFalse(code.contains(word), "\(file) must not use \(word)") }
            XCTAssertFalse(text.contains("\r"), "\(file) is LF only")
        }
    }

    /// The shell talks to the song table, the folded decks and the stage only through their frozen entry points.
    func testShellUsesTheFrozenContracts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func read(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let console = try read("Sources/LyraApp/Views/MainConsoleView.swift")
        XCTAssertTrue(console.contains("ConsoleTopBar(viewModel: viewModel, isNarrow:"))
        XCTAssertTrue(console.contains("DeckView(deck: .a, viewModel: viewModel)"))
        XCTAssertTrue(console.contains("DeckView(deck: .b, viewModel: viewModel)"))
        XCTAssertTrue(console.contains("MixerCenterView(viewModel: viewModel)"))
        XCTAssertTrue(console.contains("FoldedDecksBar(viewModel: viewModel)"))
        XCTAssertTrue(console.contains("WaveformStageHost("))
        XCTAssertTrue(console.contains("layout: Self.stageLayout("))
        let centre = try read("Sources/LyraApp/Views/Crate/CrateCentreColumn.swift")
        XCTAssertTrue(centre.contains("SongTableView(viewModel: viewModel, rows:"))
        let shortcuts = try read("Sources/LyraApp/Views/ConsoleShortcutButtons.swift")
        for key in ["space", "shiftSpace", "nudgeLeft", "nudgeRight"] {
            XCTAssertTrue(shortcuts.contains("CrateTableKeyFocus.route(.\(key))"), "the console still yields \(key) to the song table")
        }
        // The lesson anchors the crate plan names.
        let shell = try ["CrateShellParts", "UpNextColumn", "CrateShellView", "CrateSearchHeader", "CrateCentreColumn"]
            .map { try read("Sources/LyraApp/Views/Crate/\($0).swift") }.joined()
        for anchor in ["crate", "crateSearch", "queueList", "keepPlaying", "crateCollapsedStrip", "crateSources",
                       "crateUpNext", "crateWhenQueueEnds", "crateSongTable", "smartOrder"] {
            XCTAssertTrue(shell.contains(".tutorialAnchor(.\(anchor))"), "anchor \(anchor)")
        }
    }

    // MARK: Source identity

    func testSourceStorageIDsRoundTrip() {
        let id = UUID()
        let sources: [CrateSource] = [.searchEverything, .upNext, .history, .aiDJPicks, .library, .crate(id),
                                      .folder("/Users/me/Music/Warm-up"), .streaming(.youtubeMusic), .streaming(.spotify),
                                      .streaming(.appleMusic)]
        for source in sources { XCTAssertEqual(CrateSource(storageID: source.storageID), source) }
    }

    func testSourceStorageIDRejectsGarbage() {
        for bad in ["", "nope", "crate:not-a-uuid", "folder:relative/path", "folder:/a\0b", "streaming:tidal", "streaming:", "CRATE:x"] {
            XCTAssertNil(CrateSource(storageID: bad), bad)
        }
        XCTAssertNil(CrateSource(storageID: "folder:/" + String(repeating: "a", count: 5000)))
    }

    func testSourceFlags() {
        XCTAssertEqual(CrateSource.streaming(.spotify).streamingService, .spotify)
        XCTAssertNil(CrateSource.library.streamingService)
        XCTAssertFalse(CrateSource.streaming(.youtubeMusic).showsSongTable)
        XCTAssertTrue(CrateSource.searchEverything.showsSongTable)
        for source in [CrateSource.history, .crate(UUID()), .upNext, .aiDJPicks] { XCTAssertTrue(source.keepsOwnOrder) }
        for source in [CrateSource.searchEverything, .library, .folder("/x")] { XCTAssertFalse(source.keepsOwnOrder) }
    }

    // MARK: Sidebar

    func testSidebarHasThreeGroupsInOrder() {
        let sections = CrateSidebarBuilder.sections(crates: [], folders: [], counts: CrateSourceCounts(),
                                                    enabledServices: [.youtubeMusic])
        XCTAssertEqual(sections.map(\.kind), [.find, .myMusic, .streaming])
        XCTAssertEqual(sections.map(\.title), ["Find", "My music", "Streaming"])
        XCTAssertEqual(sections[0].rows.map(\.source), [.searchEverything, .upNext, .history, .aiDJPicks])
        XCTAssertEqual(sections[1].rows.map(\.source), [.library])
        XCTAssertEqual(sections[2].rows.map(\.source), [.streaming(.youtubeMusic)])
    }

    func testSidebarListsCratesAndFoldersAfterTheLibraryWithCounts() {
        let warm = Crate(name: "Warm-up", tracks: [CrateTrackRef(source: .local(path: "/a.mp3"), title: "A", artist: "")])
        let peak = Crate(name: "Peak time")
        var counts = CrateSourceCounts(everything: 500, upNext: 6, history: 100, aiDJPicks: 2, library: 412)
        counts.crates[peak.id] = 44
        counts.folders["/Users/me/Music/Ethiopian"] = 96
        let sections = CrateSidebarBuilder.sections(crates: [warm, peak], folders: ["/Users/me/Music/Ethiopian"],
                                                    counts: counts, enabledServices: [.youtubeMusic])
        let mine = sections[1].rows
        XCTAssertEqual(mine.map(\.title), ["Library", "Warm-up", "Peak time", "Ethiopian"])
        XCTAssertEqual(mine.map(\.count), [412, 1, 44, 96])
        XCTAssertEqual(sections[0].rows.map(\.count), [nil, 6, 100, 2])
        XCTAssertNil(sections[2].rows[0].count, "a streaming site has no song count")
    }

    func testSidebarShowsEnabledServicesInTheirUsualOrder() {
        let sections = CrateSidebarBuilder.sections(crates: [], folders: [], counts: CrateSourceCounts(),
                                                    enabledServices: [.appleMusic, .spotify])
        let titles = sections[2].rows.map(\.title)
        XCTAssertEqual(titles.first, StreamingService.youtubeMusic.displayName, "YouTube Music is always there")
        XCTAssertTrue(titles.contains(StreamingService.spotify.displayName))
        XCTAssertTrue(titles.contains(StreamingService.appleMusic.displayName))
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    func testSidebarCapsFoldersAndRowIDsAreUnique() {
        let folders = (0..<20).map { "/Music/f\($0)" }
        let sections = CrateSidebarBuilder.sections(crates: [Crate(name: "Same"), Crate(name: "Same")], folders: folders,
                                                    counts: CrateSourceCounts(), enabledServices: [.youtubeMusic])
        let ids = sections.flatMap(\.rows).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "two crates with the same name are still two rows")
        XCTAssertEqual(sections[1].rows.count, 1 + 2 + CrateSidebarBuilder.maxFolders)
    }

    func testSelectionFallsBackWhenItsSourceIsGone() {
        let keep = Crate(name: "Keep")
        func resolved(_ s: CrateSource, enabled: [StreamingService] = [.youtubeMusic]) -> CrateSource {
            CrateSidebarBuilder.resolved(s, crates: [keep], folders: ["/Music/a"], enabledServices: enabled)
        }
        XCTAssertEqual(resolved(.crate(keep.id)), .crate(keep.id))
        XCTAssertEqual(resolved(.crate(UUID())), .searchEverything)
        XCTAssertEqual(resolved(.folder("/Music/a")), .folder("/Music/a"))
        XCTAssertEqual(resolved(.folder("/Music/gone")), .searchEverything)
        XCTAssertEqual(resolved(.streaming(.spotify)), .searchEverything)
        XCTAssertEqual(resolved(.streaming(.spotify), enabled: [.spotify]), .streaming(.spotify))
        XCTAssertEqual(resolved(.streaming(.youtubeMusic)), .streaming(.youtubeMusic))
        XCTAssertEqual(resolved(.history), .history)
    }

    func testCountsLookUpBySource() {
        let id = UUID()
        let counts = CrateSourceCounts(everything: 9, upNext: 1, history: 2, aiDJPicks: 3, library: 4,
                                       crates: [id: 5], folders: ["/f": 6])
        XCTAssertEqual([CrateSource.searchEverything, .upNext, .history, .aiDJPicks, .library, .crate(id), .folder("/f")]
            .map { counts.count(for: $0) }, [9, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(counts.count(for: .crate(UUID())), 0)
        XCTAssertNil(counts.count(for: .streaming(.spotify)))
    }

    func testFolderGroupingFindsBigFoldersAndCountsSubfolders() {
        var paths: [String] = []
        for i in 0..<5 { paths.append("/Music/Ethiopian/s\(i).mp3") }
        for i in 0..<3 { paths.append("/Music/Ethiopian/Live/l\(i).mp3") }
        for i in 0..<2 { paths.append("/Music/Few/f\(i).mp3") }
        paths.append("relative/x.mp3")
        let folders = CrateFolderGrouping.folders(paths: paths)
        XCTAssertEqual(folders.map(\.path), ["/Music/Ethiopian", "/Music/Ethiopian/Live"])
        XCTAssertEqual(folders.map(\.count), [8, 3], "the parent counts its subfolders, like the folder source does")
        XCTAssertTrue(CrateFolderGrouping.folders(paths: []).isEmpty)
        XCTAssertEqual(CrateFolderGrouping.folders(paths: paths, minimumSongs: 1, limit: 1).count, 1)
        XCTAssertEqual(CrateSidebarBuilder.folderTitle("/Music/Warm-up"), "Warm-up")
    }

    // MARK: Up next rows

    func testRowsSkipPlayedSongsAndNumberTheRest() {
        let a = QueueItem(source: .local(path: "/a.mp3"), title: "A", artist: "x")
        let b = QueueItem(source: .local(path: "/b.mp3"), title: "", artist: "y", pinned: true)
        let c = QueueItem(source: .local(path: "/c.mp3"), title: "C", artist: "z")
        let rows = UpNextBuilder.rows(items: [a, b, c], playedIDs: [a.id], autoAddedIDs: [c.id],
                                      deckTrackIDs: [.b: "/b.mp3"], reference: nil, record: { _ in nil })
        XCTAssertEqual(rows.map(\.position), [1, 2])
        XCTAssertEqual(rows.map(\.title), ["Unknown Track", "C"])
        XCTAssertEqual(rows[0].isPinned, true)
        XCTAssertEqual(rows[0].onDeck, .b)
        XCTAssertEqual(rows[1].isAutoAdded, true)
        XCTAssertEqual(rows.map(\.fitLight), [.unknown, .unknown], "no reference: no lights")
        XCTAssertEqual(rows[0].bpmText, "–")
    }

    func testRowsScoreTheFitLightsAgainstThePlayingSong() {
        let near = QueueItem(source: .local(path: "/near.mp3"), title: "Near", artist: "")
        let far = QueueItem(source: .local(path: "/far.mp3"), title: "Far", artist: "")
        let records = ["/near.mp3": record("/near.mp3", bpm: 128.5, k: "8A"), "/far.mp3": record("/far.mp3", bpm: 150, k: "3B")]
        let reference = MixFitTrack(bpm: 128, key: key("8A"))
        let rows = UpNextBuilder.rows(items: [near, far], playedIDs: [], autoAddedIDs: [], deckTrackIDs: [:],
                                      reference: reference, record: { records[$0] })
        XCTAssertEqual(rows[0].tempoLight, .green)
        XCTAssertEqual(rows[0].keyLight, .fits)
        XCTAssertEqual(rows[0].fitLight, .fits)
        XCTAssertEqual(rows[0].bpmText, "128.5")
        XCTAssertEqual(rows[0].keyText, "8A")
        XCTAssertEqual(rows[0].detailText, "128.5 · 8A")
        XCTAssertEqual(rows[1].tempoLight, .grey)
        XCTAssertEqual(rows[1].fitLight, .clashes)
    }

    func testFitLightFallsBackToTheTempoWhenTheKeyIsUnknown() {
        var row = UpNextRow(id: UUID(), position: 1, title: "T", artist: "", source: .local(path: "/t.mp3"))
        row.tempoLight = .amber
        XCTAssertEqual(row.fitLight, .lifts)
        row.tempoLight = .green
        XCTAssertEqual(row.fitLight, .fits)
        row.keyLight = .clashes
        XCTAssertEqual(row.fitLight, .clashes, "the key wins when it is known")
        XCTAssertEqual(row.detailText, "")
    }

    func testRowsAreCapped() {
        let items = (0..<(UpNextBuilder.maxRows + 50)).map { QueueItem(source: .local(path: "/\($0).mp3"), title: "T\($0)", artist: "") }
        let rows = UpNextBuilder.rows(items: items, playedIDs: [], autoAddedIDs: [], deckTrackIDs: [:], reference: nil, record: { _ in nil })
        XCTAssertEqual(rows.count, UpNextBuilder.maxRows)
    }

    func testSummaryCountsSongsAndMinutes() {
        func item(_ seconds: Double?) -> QueueItem { QueueItem(source: .local(path: "/x.mp3"), title: "", artist: "", durationSeconds: seconds) }
        XCTAssertEqual(UpNextBuilder.summary(upcoming: []), "Empty")
        XCTAssertEqual(UpNextBuilder.summary(upcoming: [item(nil), item(nil)]), "2")
        XCTAssertEqual(UpNextBuilder.summary(upcoming: [item(1860)]), "1 · 31 min")
        XCTAssertEqual(UpNextBuilder.summary(upcoming: [item(1860), item(nil)]), "2 · 31 min+")
        XCTAssertEqual(UpNextBuilder.durationText(4320), "1 h 12 min")
        XCTAssertEqual(UpNextBuilder.durationText(3600), "1 h")
        XCTAssertEqual(UpNextBuilder.durationText(20), "1 min")
    }

    func testDropPositionMapsToTheQueueIndex() {
        let a = QueueItem(source: .local(path: "/a"), title: "A", artist: "")
        let b = QueueItem(source: .local(path: "/b"), title: "B", artist: "")
        let c = QueueItem(source: .local(path: "/c"), title: "C", artist: "")
        // `a` is played, so waiting rows are b (visible 0) and c (visible 1).
        XCTAssertEqual(UpNextBuilder.queueIndex(forVisibleIndex: 0, items: [a, b, c], playedIDs: [a.id]), 1)
        XCTAssertEqual(UpNextBuilder.queueIndex(forVisibleIndex: 1, items: [a, b, c], playedIDs: [a.id]), 2)
        XCTAssertNil(UpNextBuilder.queueIndex(forVisibleIndex: 2, items: [a, b, c], playedIDs: [a.id]))
        XCTAssertNil(UpNextBuilder.queueIndex(forVisibleIndex: nil, items: [a, b, c], playedIDs: []))
        XCTAssertNil(UpNextBuilder.queueIndex(forVisibleIndex: -1, items: [a, b, c], playedIDs: []))
    }

    // MARK: AI DJ card

    private func status(_ on: Bool, _ led: AIDJKeyStatus.LED = .green, detail: String = "") -> AIDJKeyStatus {
        AIDJKeyStatus(isOn: on, led: led, detail: detail)
    }

    func testCardOffSaysHowToTurnItOn() {
        let card = AIDJCardModel.make(status: .off, phase: .off, planSummary: nil, nextTitle: "X")
        XCTAssertEqual(card, .off)
        XCTAssertEqual(card.light, .off)
        XCTAssertFalse(card.isOn)
        XCTAssertNil(card.countdown)
    }

    func testCardShowsTheCountdownAndThePlannedTransition() {
        let card = AIDJCardModel.make(status: status(true), phase: .playing(secondsToMix: 85),
                                      planSummary: "32-beat echo out · drop on beat 5", nextTitle: "Blue Nile Tizita")
        XCTAssertEqual(card.headline, "AI DJ · mix in 1:25")
        XCTAssertEqual(card.countdown, "mix in 1:25")
        XCTAssertEqual(card.detail, "Echo out into Blue Nile Tizita")
        XCTAssertEqual(card.light, .green)
        XCTAssertTrue(card.isOn)
    }

    func testCardFallsBackToTheNextSongOrTheStatusLine() {
        let noPlan = AIDJCardModel.make(status: status(true, detail: "Ethiopian · mix in 0:10"), phase: .playing(secondsToMix: 10),
                                        planSummary: nil, nextTitle: "Song")
        XCTAssertEqual(noPlan.detail, "Next: Song")
        let nothing = AIDJCardModel.make(status: status(true, detail: "Starting"), phase: .playing(secondsToMix: nil),
                                         planSummary: nil, nextTitle: nil)
        XCTAssertEqual(nothing.headline, "AI DJ")
        XCTAssertNil(nothing.countdown)
        XCTAssertEqual(nothing.detail, "Starting")
        let onlyPlan = AIDJCardModel.make(status: status(true), phase: .playing(secondsToMix: 5), planSummary: "Quick cut", nextTitle: nil)
        XCTAssertEqual(onlyPlan.detail, "Quick cut")
    }

    func testCardPhases() {
        let armed = AIDJCardModel.make(status: status(true), phase: .armed(secondsToStart: 7), planSummary: nil, nextTitle: "N")
        XCTAssertEqual(armed.headline, "AI DJ · mixing in 0:07")
        let mixing = AIDJCardModel.make(status: status(true), phase: .transitioning(beat: 4, lengthBeats: 32), planSummary: nil, nextTitle: "N")
        XCTAssertEqual(mixing.headline, "AI DJ · mixing")
        let loading = AIDJCardModel.make(status: status(true, .amber), phase: .preparing(nextTitle: "N"), planSummary: nil, nextTitle: "N")
        XCTAssertEqual(loading.headline, "AI DJ · loading next")
        XCTAssertEqual(loading.light, .amber)
        let waiting = AIDJCardModel.make(status: status(true, .amber), phase: .waitingForTracks, planSummary: nil, nextTitle: nil)
        XCTAssertTrue(waiting.detail.hasPrefix("Waiting for songs"))
        let recovering = AIDJCardModel.make(status: status(true, .green), phase: .recovering(reason: "Deck B stalled"),
                                            planSummary: nil, nextTitle: nil)
        XCTAssertEqual(recovering.light, .amber)
        XCTAssertEqual(recovering.detail, "Deck B stalled")
    }

    func testCardFailureShowsTheStatusAndNoCountdown() {
        let card = AIDJCardModel.make(status: status(true, .red, detail: "No songs found"), phase: .playing(secondsToMix: 30),
                                      planSummary: "Echo out", nextTitle: "X")
        XCTAssertEqual(card.light, .red)
        XCTAssertEqual(card.detail, "No songs found")
        XCTAssertNil(card.countdown)
    }

    func testCardCleansAndCapsUntrustedText() {
        let evil = "Line one\nLine\ttwo " + String(repeating: "x", count: 200) + "\u{202E}"
        let card = AIDJCardModel.make(status: status(true), phase: .playing(secondsToMix: 5), planSummary: "Echo out", nextTitle: evil)
        XCTAssertFalse(card.detail.contains("\n"))
        XCTAssertFalse(card.detail.contains("\t"))
        XCTAssertFalse(card.detail.contains("\u{202E}"))
        XCTAssertLessThanOrEqual(card.detail.count, "Echo out into ".count + 40)
    }

    func testClockFormatting() {
        XCTAssertEqual(AIDJCardModel.clock(85), "1:25")
        XCTAssertEqual(AIDJCardModel.clock(0), "0:00")
        XCTAssertEqual(AIDJCardModel.clock(-3), "0:00")
        XCTAssertEqual(AIDJCardModel.clock(.nan), "0:00")
        XCTAssertEqual(AIDJCardModel.clock(1_000_000), "99:59")
    }

    // MARK: When it ends

    func testWhenItEndsLine() {
        XCTAssertEqual(WhenItEndsLine.text(.keepGoing, genre: "Ethiopian"), "When it ends: keep going · Ethiopian")
        XCTAssertEqual(WhenItEndsLine.text(.keepGoing, genre: nil), "When it ends: keep going · similar songs")
        XCTAssertEqual(WhenItEndsLine.text(.keepGoing, genre: "  \n "), "When it ends: keep going · similar songs")
        XCTAssertEqual(WhenItEndsLine.text(.stop, genre: "Ethiopian"), "When it ends: stop")
        XCTAssertEqual(WhenItEndsLine.toggled(.keepGoing), .stop)
        XCTAssertEqual(WhenItEndsLine.toggled(.stop), .keepGoing)
        XCTAssertFalse(WhenItEndsLine.help(.keepGoing).isEmpty)
        XCTAssertLessThanOrEqual(WhenItEndsLine.text(.keepGoing, genre: String(repeating: "g", count: 500)).count, 60)
    }

    // MARK: Filter chips

    func testChipsFollowTheFilters() {
        var filters = TrackFilters()
        XCTAssertTrue(CrateFilterRules.chips(for: filters).isEmpty)
        filters.fitsDeck = .a
        filters.bpmRange = 123.1...132.9
        filters.genre = "Ethiopian"
        filters.energyRange = CrateEnergyBand.high.range
        filters.origins = [.youTubeMusic]
        let chips = CrateFilterRules.chips(for: filters)
        XCTAssertEqual(chips.map(\.kind), [.fitsDeck, .bpm, .genre, .energy, .source])
        XCTAssertEqual(chips.map(\.label), ["Fits deck A", "123–133 BPM", "Ethiopian", "High energy", "YouTube Music"])
    }

    func testRemovingAChipClearsOnlyThatFilter() {
        var filters = TrackFilters(fitsDeck: .b, bpmRange: 120...130, genre: "Pop", energyRange: 0...0.3, origins: [.library])
        for kind in [CrateFilterChip.Kind.fitsDeck, .bpm, .genre, .energy, .source] {
            filters = CrateFilterRules.removing(kind, from: filters)
        }
        XCTAssertTrue(filters.isEmpty)
        let partly = CrateFilterRules.removing(.bpm, from: TrackFilters(fitsDeck: .a, bpmRange: 120...130))
        XCTAssertEqual(partly.fitsDeck, .a)
        XCTAssertNil(partly.bpmRange)
    }

    func testLabels() {
        XCTAssertEqual(CrateFilterRules.bpmLabel(124...132), "124–132 BPM")
        XCTAssertEqual(CrateFilterRules.energyLabel(0.1...0.2), "Energy 0.1–0.2")
        XCTAssertEqual(CrateFilterRules.energyLabel(CrateEnergyBand.low.range), "Low energy")
        XCTAssertEqual(CrateFilterRules.sourceLabel([]), "Any source")
        XCTAssertEqual(CrateFilterRules.sourceLabel([.library, .history]), "2 sources")
        XCTAssertEqual(CrateFilterRules.sourceLabel([.spotify]), "Spotify")
        XCTAssertEqual(Set(CrateEnergyBand.allCases.compactMap { CrateEnergyBand.band(for: $0.range) }).count, 3)
    }

    func testFitsTargetPrefersThePlayingDeck() {
        XCTAssertEqual(CrateFilterRules.fitsTarget(onAir: .b, loaded: [.a, .b]), .b)
        XCTAssertEqual(CrateFilterRules.fitsTarget(onAir: nil, loaded: [.b]), .b)
        XCTAssertEqual(CrateFilterRules.fitsTarget(onAir: nil, loaded: []), .a)
        XCTAssertEqual(CrateFilterRules.fitsTarget(onAir: nil, loaded: [.a, .b]), .a)
    }

    func testDefaultBPMChipIsFourPercentAroundThePlayingTempo() throws {
        let window = try XCTUnwrap(CrateFilterRules.bpmWindow(around: 128))
        XCTAssertEqual(window.lowerBound, 128 * 0.96, accuracy: 0.001)
        XCTAssertEqual(window.upperBound, 128 * 1.04, accuracy: 0.001)
        XCTAssertNil(CrateFilterRules.bpmWindow(around: nil))
        XCTAssertNil(CrateFilterRules.bpmWindow(around: 0))
    }

    // MARK: The one search

    func testStreamingIsAskedOnlyFromSearchEverythingWithEnoughText() {
        let none = TrackFilters()
        XCTAssertTrue(CrateSearchRules.asksStreaming(text: "tizita", source: .searchEverything, filters: none))
        XCTAssertFalse(CrateSearchRules.asksStreaming(text: "ti", source: .searchEverything, filters: none))
        XCTAssertFalse(CrateSearchRules.asksStreaming(text: "   ti  ", source: .searchEverything, filters: none))
        XCTAssertFalse(CrateSearchRules.asksStreaming(text: "tizita", source: .library, filters: none))
        XCTAssertFalse(CrateSearchRules.asksStreaming(text: "tizita", source: .crate(UUID()), filters: none))
        XCTAssertFalse(CrateSearchRules.asksStreaming(text: "", source: .searchEverything, filters: none))
    }

    func testStreamingIsSkippedWhenAFilterNeedsAnalysis() {
        func asks(_ filters: TrackFilters) -> Bool { CrateSearchRules.asksStreaming(text: "tizita", source: .searchEverything, filters: filters) }
        XCTAssertFalse(asks(TrackFilters(fitsDeck: .a)))
        XCTAssertFalse(asks(TrackFilters(bpmRange: 120...130)))
        XCTAssertFalse(asks(TrackFilters(genre: "Pop")))
        XCTAssertFalse(asks(TrackFilters(energyRange: 0...0.3)))
        XCTAssertFalse(asks(TrackFilters(origins: [.library])))
        XCTAssertTrue(asks(TrackFilters(origins: [.library, .youTubeMusic])))
        XCTAssertTrue(asks(TrackFilters(genre: "")))
    }

    func testMergeAppendsStreamingResultsAfterTheLocalOnesWithoutRepeats() {
        let local = [result(record("/a.mp3", title: "A")), result(record("/b.mp3", title: "B"))]
        let yt = TrackRecord(source: .youtube(videoID: "abcdefghijk"), title: "From YT", artist: "")
        let again = result(record("/b.mp3", title: "B again"))
        let merged = CrateSearchRules.merged(local: local, streaming: [result(yt), again])
        XCTAssertEqual(merged.map(\.id), ["/a.mp3", "/b.mp3", "abcdefghijk"])
        XCTAssertEqual(merged.last?.record.origin, .youTubeMusic)
        XCTAssertEqual(CrateSearchRules.merged(local: local, streaming: []).map(\.id), ["/a.mp3", "/b.mp3"])
        XCTAssertEqual(CrateSearchRules.merged(local: local, streaming: [result(yt)], limit: 2).count, 2)
    }

    func testResultLine() {
        XCTAssertEqual(CrateSearchRules.resultLine(count: 38, streaming: .idle, asksStreaming: false), "38 results")
        XCTAssertEqual(CrateSearchRules.resultLine(count: 1, streaming: .idle, asksStreaming: false), "1 result")
        XCTAssertEqual(CrateSearchRules.resultLine(count: 0, streaming: .idle, asksStreaming: false), "No results")
        XCTAssertEqual(CrateSearchRules.resultLine(count: 3, streaming: .searching, asksStreaming: true),
                       "3 results · searching YouTube Music…")
        XCTAssertEqual(CrateSearchRules.resultLine(count: 3, streaming: .unavailable, asksStreaming: true),
                       "3 results · YouTube Music results unavailable")
        XCTAssertEqual(CrateSearchRules.resultLine(count: 3, streaming: .ready(count: 2), asksStreaming: true), "3 results")
        XCTAssertEqual(CrateSearchRules.resultLine(count: 3, streaming: .unavailable, asksStreaming: false), "3 results",
                       "a stale streaming status is not shown when streaming is not asked")
    }

    func testEffectiveSortKeepsASourcesOwnOrderUntilTheUserSorts() {
        let best = TrackSort(key: .bestFit, ascending: true)
        XCTAssertEqual(CrateSearchRules.effectiveSort(best, userChose: false, source: .history).key, .position)
        XCTAssertEqual(CrateSearchRules.effectiveSort(best, userChose: false, source: .crate(UUID())).key, .position)
        XCTAssertEqual(CrateSearchRules.effectiveSort(best, userChose: false, source: .library).key, .bestFit)
        XCTAssertEqual(CrateSearchRules.effectiveSort(best, userChose: false, source: .searchEverything).key, .bestFit)
        let bpm = TrackSort(key: .bpm, ascending: false)
        XCTAssertEqual(CrateSearchRules.effectiveSort(bpm, userChose: true, source: .history), bpm)
    }

    func testQueryIsCappedAndCarriesTheTextAndFilters() {
        let filters = TrackFilters(genre: "Pop")
        let query = CrateSearchRules.query(text: String(repeating: "a", count: 500), filters: filters, sort: TrackSort())
        XCTAssertEqual(query.text.count, TrackSearchQuery.maxTextLength)
        XCTAssertEqual(query.limit, CrateSearchRules.maxRows)
        XCTAssertEqual(query.filters, filters)
    }

    func testTheIndexAnswersTheShellsQuery() {
        // The shell asks the real index: text, a tempo window and best-fit order, as the views do.
        var index = TrackIndex()
        index.upsert([record("/tizita.mp3", title: "Tizita Nights", bpm: 128, k: "8A"),
                      record("/tizita2.mp3", title: "Tizita Slow", bpm: 90, k: "8A"),
                      record("/other.mp3", title: "Other", bpm: 128, k: "8A")])
        let reference = MixFitTrack(bpm: 128, key: key("8A"))
        let filters = TrackFilters(bpmRange: CrateFilterRules.bpmWindow(around: 128))
        let found = index.search(CrateSearchRules.query(text: "tizita", filters: filters, sort: TrackSort()), reference: reference)
        XCTAssertEqual(found.map(\.id), ["/tizita.mp3"])
        XCTAssertEqual(found.first?.fit?.tempoLight, .green)
    }

    // MARK: Played tonight

    func testPlayedTonight() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(CratePlayedRules.isPlayedTonight(lastPlayedAt: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(CratePlayedRules.isPlayedTonight(lastPlayedAt: now, now: now))
        XCTAssertFalse(CratePlayedRules.isPlayedTonight(lastPlayedAt: now.addingTimeInterval(-9 * 3600), now: now))
        XCTAssertFalse(CratePlayedRules.isPlayedTonight(lastPlayedAt: now.addingTimeInterval(3600), now: now), "a future date is not tonight")
        XCTAssertFalse(CratePlayedRules.isPlayedTonight(lastPlayedAt: nil, now: now))
        XCTAssertFalse(CratePlayedRules.dimsPlayed(in: .history))
        XCTAssertFalse(CratePlayedRules.dimsPlayed(in: .upNext))
        XCTAssertTrue(CratePlayedRules.dimsPlayed(in: .library))
        XCTAssertTrue(CratePlayedRules.dimsPlayed(in: .searchEverything))
    }

    // MARK: The collapsed strip

    func testStripCounts() {
        XCTAssertEqual(CrateStripText.counts(songs: 412, queued: 6), "412 songs · 6 queued")
        XCTAssertEqual(CrateStripText.counts(songs: 1, queued: 0), "1 song")
        XCTAssertEqual(CrateStripText.counts(songs: 0, queued: 0), "0 songs")
    }

    func testStripImportLineIsQuietAndOnlyWhileAnalysing() {
        XCTAssertNil(CrateStripText.importLine(.idle))
        XCTAssertNil(CrateStripText.importLine(ImportAnalysisProgress(done: 5, total: 5)))
        XCTAssertEqual(CrateStripText.importLine(ImportAnalysisProgress(done: 11, total: 340, currentTitle: "Tizita")),
                       "Analysing 12 of 340 · Tizita")
        XCTAssertEqual(CrateStripText.importLine(ImportAnalysisProgress(done: 0, total: 3)), "Analysing 1 of 3")
        XCTAssertEqual(CrateStripText.importLine(ImportAnalysisProgress(done: 4, total: 9, isPaused: true)),
                       "Analysis paused while a deck loads · 4 of 9")
    }

    func testStripNextSongText() {
        let withNumbers = UpNextRow(id: UUID(), position: 1, title: "Blue Nile Tizita", artist: "", bpmText: "129.0", keyText: "8B",
                                    source: .local(path: "/x"))
        XCTAssertEqual(CrateStripText.next(withNumbers), "Blue Nile Tizita · 129.0 · 8B")
        let bare = UpNextRow(id: UUID(), position: 1, title: "Plain", artist: "", source: .local(path: "/x"))
        XCTAssertEqual(CrateStripText.next(bare), "Plain")
        XCTAssertNil(CrateStripText.next(nil))
    }
}
