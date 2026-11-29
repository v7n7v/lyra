import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// The crate shell's three heights, the console layout rules, the launch state and the keyboard shortcuts: the
/// post-overhaul view-model behaviour (Mac: StudioViewModel+CrateShell.swift, MainConsoleView, ConsoleShortcutButtons).
final class OverhaulCrateShellTests: XCTestCase {

    // MARK: Heights

    func testTheThreeHeightsAreStoredInTheTwoLegacyFlags() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.heightsScenario(box)
    }

    @MainActor
    private static func heightsScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        // The stored defaults of the Mac: the library flag is on (Browse) until the console applies its launch state.
        XCTAssertTrue(model.isLibraryExpanded)
        XCTAssertFalse(model.showFullLibrarySheet)
        XCTAssertEqual(model.crateBrowseState, .browse)

        model.crateBrowseState = .collapsed
        XCTAssertFalse(model.isLibraryExpanded)
        XCTAssertFalse(model.showFullLibrarySheet)

        model.crateBrowseState = .full
        XCTAssertTrue(model.showFullLibrarySheet, "Full is the sheet flag")
        XCTAssertEqual(model.crateBrowseState, .full)

        model.crateBrowseState = .browse
        XCTAssertTrue(model.isLibraryExpanded)
        XCTAssertFalse(model.showFullLibrarySheet, "Browse clears Full")

        model.collapseCrate()
        XCTAssertEqual(model.crateBrowseState, .collapsed)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheConsoleShowsFullOnAShortWindowButNeverRewritesTheRequest() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.layoutScenario(box)
    }

    @MainActor
    private static func layoutScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.crateBrowseState = .browse

        let tall = model.advancedConsoleLayout(width: 1500, height: 1000)
        XCTAssertEqual(tall.state, .browse)
        XCTAssertEqual(tall.stage, .standard)
        XCTAssertTrue(tall.showsFoldedDecks)
        XCTAssertFalse(tall.isForcedFull)

        let short = model.advancedConsoleLayout(width: 1500, height: 850)
        XCTAssertEqual(short.state, .full, "Browse becomes Full below \(CrateBrowseRules.fullBelowHeight) pt")
        XCTAssertEqual(short.requested, .browse)
        XCTAssertTrue(short.isForcedFull)
        XCTAssertEqual(short.stage, .overviewsOnly)
        XCTAssertEqual(model.crateBrowseState, .browse, "the request is never rewritten, so a taller window brings Browse back")

        // Collapsed: the stage depends on the height; a short window gets the compact stage, never no stage.
        model.crateBrowseState = .collapsed
        XCTAssertEqual(model.advancedConsoleLayout(width: 1500, height: 800).stage, .compact)
        XCTAssertEqual(model.advancedConsoleLayout(width: 1500, height: 1000).stage, .standard)
        XCTAssertEqual(model.advancedConsoleLayout(width: 1500, height: 1100).stage, .expanded)
        XCTAssertTrue(model.advancedConsoleLayout(width: 1500, height: 1000).showsDecks)

        // Narrow windows fold Up next into its rail.
        XCTAssertEqual(model.advancedConsoleLayout(width: 1100, height: 1000).upNext, .rail)
        XCTAssertEqual(model.advancedConsoleLayout(width: 1400, height: 1000).upNext, .column)

        // Compact is the user's own choice and the only thing that hides the waveforms.
        model.setCompactLayout(true, byUser: true)
        XCTAssertTrue(model.userChoseCompact)
        XCTAssertEqual(model.advancedConsoleLayout(width: 1500, height: 1000).stage, .hidden)
        XCTAssertEqual(StudioViewModel.waveformStageLayout(for: .hidden), .standard)
        XCTAssertEqual(StudioViewModel.waveformStageLayout(for: .compact), .compact)
        XCTAssertEqual(StudioViewModel.waveformStageLayout(for: .overviewsOnly), .overviewsOnly)
        XCTAssertEqual(StudioViewModel.waveformStageLayout(for: .expanded), .expanded)

        // The Lite console has no stage; Browse and Full are both its open crate.
        model.crateBrowseState = .browse
        XCTAssertFalse(model.liteConsoleLayout().showsDecks)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testLaunchStateCollapsesBrowseOncePerLaunch() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.launchScenario(box)
    }

    @MainActor
    private static func launchScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(model.crateBrowseState, .browse)
        model.applyConsoleLaunchState()
        XCTAssertEqual(model.crateBrowseState, .collapsed, "the console starts with the crate collapsed")
        // The user opens it; a second console appearing (a mode switch) must not collapse it again.
        model.crateBrowseState = .browse
        model.applyConsoleLaunchState()
        XCTAssertEqual(model.crateBrowseState, .browse)

        // A requested Full is the user's (a menu command); the launch state leaves it alone.
        let second = StudioViewModel(environment: .isolated(directory: box.directory.appendingPathComponent("two", isDirectory: true)))
        second.crateBrowseState = .full
        second.applyConsoleLaunchState()
        XCTAssertEqual(second.crateBrowseState, .full)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testSettingTheHeightIsACleanCutAndRemembersTheShellsFullRequest() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.setHeightScenario(box)
    }

    @MainActor
    private static func setHeightScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let shell = model.crateShell
        model.crateBrowseState = .collapsed
        model.setCrateHeight(.full)
        XCTAssertEqual(model.crateBrowseState, .full)
        XCTAssertTrue(shell.fullRequestedFromShell, "the crate's own Full button is told apart from the menu command")

        // The console's observer clears it (it was the shell's own request), without moving the source.
        shell.select(.history)
        model.fullLibrarySheetDidChange(true)
        XCTAssertFalse(shell.fullRequestedFromShell)
        XCTAssertEqual(shell.source, .history)

        // The "Sign-In Studio" menu command writes the flag from outside: the crate shows the site it names.
        model.crateBrowseState = .browse
        model.selectedLibraryTab = .streaming(.youtubeMusic)
        shell.select(.history)
        model.showFullLibrarySheet = true
        model.fullLibrarySheetDidChange(true)
        XCTAssertEqual(shell.source, .streaming(.youtubeMusic))

        // "Hide Library" only clears the browse flag: in Full that has to collapse the crate too.
        model.libraryExpandedDidChange(false)
        XCTAssertEqual(model.crateBrowseState, .collapsed)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Sources

    func testSelectingASourceOpensTheCrateAndMirrorsTheLegacyTab() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.sourceScenario(box)
    }

    @MainActor
    private static func sourceScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let shell = model.crateShell
        XCTAssertEqual(shell.source, .searchEverything)
        model.crateBrowseState = .collapsed

        model.selectCrateSource(.history)
        XCTAssertEqual(shell.source, .history)
        XCTAssertEqual(model.selectedLibraryTab, .history, "history, library and Up next still write the old tab")
        XCTAssertEqual(model.crateBrowseState, .browse, "choosing a source opens a collapsed crate")

        model.selectCrateSource(.upNext)
        XCTAssertEqual(model.selectedLibraryTab, .queue)
        model.selectCrateSource(.library)
        XCTAssertEqual(model.selectedLibraryTab, .localFiles)
        model.selectCrateSource(.streaming(.youtubeMusic))
        XCTAssertEqual(model.selectedLibraryTab, .streaming(.youtubeMusic))

        // Sources without an old tab leave it alone.
        model.selectCrateSource(.aiDJPicks)
        XCTAssertEqual(model.selectedLibraryTab, .streaming(.youtubeMusic))
        XCTAssertEqual(shell.source, .aiDJPicks)

        // A write to the old tab from outside moves the shell (the menu's Show Queue, a lesson).
        model.libraryTabDidChange(.queue)
        XCTAssertEqual(shell.source, .upNext)
        model.libraryTabDidChange(.history)
        XCTAssertEqual(shell.source, .history)

        // Choosing a source starts from that source's own order again.
        shell.userSorted(TrackSort())
        XCTAssertTrue(shell.sortIsUserChosen)
        model.selectCrateSource(.library)
        XCTAssertFalse(shell.sortIsUserChosen)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testOpeningSearchPutsTheCursorInTheFieldOnSearchEverything() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.searchScenario(box)
    }

    @MainActor
    private static func searchScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let shell = model.crateShell
        model.crateBrowseState = .collapsed
        model.selectCrateSource(.streaming(.youtubeMusic))
        model.crateBrowseState = .collapsed
        XCTAssertFalse(shell.searchFocusRequested)

        model.openCrateSearch()
        XCTAssertEqual(model.crateBrowseState, .browse)
        XCTAssertEqual(shell.source, .searchEverything, "a streaming source is left for the one search")
        XCTAssertTrue(shell.searchFocusRequested)

        // Already open (and on a list source): it only asks for the cursor.
        shell.searchFocusRequested = false
        model.selectCrateSource(.history)
        model.openCrateSearch()
        XCTAssertEqual(shell.source, .history)
        XCTAssertTrue(shell.searchFocusRequested)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testASongLoadedFromTheCrateLandsOnTheDeckThatIsNotPlaying() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.loadTargetScenario(box)
    }

    @MainActor
    private static func loadTargetScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(model.crateLoadTarget(), .a, "both empty: A")
        model.modifyDeck(.a) { $0.isPlaying = true }
        XCTAssertEqual(model.crateLoadTarget(), .b, "never the live deck")
        model.modifyDeck(.a) { $0.isPlaying = false }
        model.modifyDeck(.b) { $0.isPlaying = true }
        XCTAssertEqual(model.crateLoadTarget(), .a)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Shortcuts

    func testConsoleShortcutsFollowTheMacsGatingAndYieldToTheSongTable() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.shortcutScenario(box)
    }

    @MainActor
    private final class TableOwner: CrateTableKeyOwner {
        var keys: [CrateTableConsoleKey] = []
        func handleConsoleKey(_ key: CrateTableConsoleKey) { keys.append(key) }
    }

    @MainActor
    private static func shortcutScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let advanced = ConsoleShortcutContext(blocksTransportInFull: false)
        let lite = ConsoleShortcutContext(blocksTransportInFull: true)

        // The first-launch choice owns the keyboard until the user picks a mode.
        if model.needsInterfaceModeChoice {
            for shortcut in ConsoleShortcut.allCases {
                XCTAssertFalse(model.isConsoleShortcutAvailable(shortcut, blocksTransportInFull: false), "\(shortcut)")
            }
            XCTAssertFalse(model.performConsoleShortcut(.settings, context: advanced))
            model.chooseInterfaceModeAtFirstLaunch(.advanced)
        }
        XCTAssertFalse(model.needsInterfaceModeChoice)

        // ⌘K / ⌘F exist only in the Advanced console.
        XCTAssertTrue(model.isConsoleShortcutAvailable(.openSearchK, blocksTransportInFull: false))
        XCTAssertFalse(model.isConsoleShortcutAvailable(.openSearchK, blocksTransportInFull: true))
        XCTAssertFalse(model.isConsoleShortcutAvailable(.openSearchF, blocksTransportInFull: true))
        // Lite's full crate sheet hides the decks: the transport keys stay off while it is open.
        model.showFullLibrarySheet = true
        XCTAssertFalse(model.isConsoleShortcutAvailable(.playPauseA, blocksTransportInFull: true))
        XCTAssertTrue(model.isConsoleShortcutAvailable(.playPauseA, blocksTransportInFull: false), "Advanced keeps its decks")
        model.showFullLibrarySheet = false

        // ⌘L: Advanced toggles collapsed / Browse from any height; Lite toggles the browse flag.
        model.crateBrowseState = .collapsed
        XCTAssertTrue(model.performConsoleShortcut(.toggleLibrary, context: advanced))
        XCTAssertEqual(model.crateBrowseState, .browse)
        XCTAssertTrue(model.performConsoleShortcut(.toggleLibrary, context: advanced))
        XCTAssertEqual(model.crateBrowseState, .collapsed)
        model.isLibraryExpanded = false
        XCTAssertTrue(model.performConsoleShortcut(.toggleLibrary, context: lite))
        XCTAssertTrue(model.isLibraryExpanded)

        // ⌘K opens the crate with the cursor in the search field.
        model.crateBrowseState = .collapsed
        XCTAssertTrue(model.performConsoleShortcut(.openSearchK, context: advanced))
        XCTAssertEqual(model.crateBrowseState, .browse)
        XCTAssertTrue(model.crateShell.searchFocusRequested)

        // ⌘, toggles Settings.
        XCTAssertFalse(model.showSettings)
        model.performConsoleShortcut(.settings, context: advanced)
        XCTAssertTrue(model.showSettings)
        model.performConsoleShortcut(.settings, context: advanced)
        XCTAssertFalse(model.showSettings)

        // Esc, in order: a name field being typed, the search text, then the crate itself.
        CrateSearchFocus.isNaming = true
        var cancelled = 0
        CrateSearchFocus.cancelNamingHandler = { cancelled += 1 }
        defer { CrateSearchFocus.isNaming = false; CrateSearchFocus.isFocused = false; CrateSearchFocus.cancelNamingHandler = nil }
        model.performConsoleShortcut(.escape, context: advanced)
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(model.crateBrowseState, .browse, "Esc cancelled the name, not the crate")
        CrateSearchFocus.isNaming = false

        CrateSearchFocus.isFocused = true
        model.crateShell.searchText = "dub"
        model.performConsoleShortcut(.escape, context: advanced)
        XCTAssertEqual(model.crateShell.searchText, "")
        XCTAssertEqual(model.crateBrowseState, .browse, "the first Esc only cleared the search")
        CrateSearchFocus.isFocused = false

        // A streaming page that has the keyboard keeps its own Esc.
        model.performConsoleShortcut(.escape, context: ConsoleShortcutContext(blocksTransportInFull: false, isWebViewFocused: true))
        XCTAssertEqual(model.crateBrowseState, .browse)
        model.performConsoleShortcut(.escape, context: advanced)
        XCTAssertEqual(model.crateBrowseState, .collapsed)

        // Lite: Esc closes the full crate sheet.
        model.showFullLibrarySheet = true
        model.performConsoleShortcut(.escape, context: lite)
        XCTAssertFalse(model.showFullLibrarySheet)

        // Esc leaves the first-launch tour offer before anything else ("Not now" is remembered).
        model.tourOffer.presentIfNeeded()
        XCTAssertTrue(model.tourOffer.isVisible)
        model.crateBrowseState = .browse
        model.performConsoleShortcut(.escape, context: advanced)
        XCTAssertFalse(model.tourOffer.isVisible)
        XCTAssertEqual(model.crateBrowseState, .browse, "that Esc was spent on the offer")
        XCTAssertTrue(model.defaults.bool(forKey: TutorialTourOffer.offeredKey))
        model.tourOffer.presentIfNeeded()
        XCTAssertFalse(model.tourOffer.isVisible, "offered at most once")

        // Space, Shift+Space, [ and ] belong to the song table while it has the keyboard.
        let table = TableOwner()
        CrateTableKeyFocus.owner = table
        defer { CrateTableKeyFocus.owner = nil }
        let crossfader = model.masterParams.crossfader
        XCTAssertTrue(model.performConsoleShortcut(.playPauseA, context: advanced))
        XCTAssertTrue(model.performConsoleShortcut(.playPauseB, context: advanced))
        XCTAssertTrue(model.performConsoleShortcut(.nudgeLeft, context: advanced))
        XCTAssertTrue(model.performConsoleShortcut(.nudgeRight, context: advanced))
        XCTAssertEqual(table.keys, [.space, .shiftSpace, .nudgeLeft, .nudgeRight])
        XCTAssertEqual(model.masterParams.crossfader, crossfader, "the table took the nudge keys")
        XCTAssertFalse(model.deckA.isPlaying)

        // Typing in a text field leaves the keys to the field.
        CrateTableKeyFocus.owner = nil
        model.performConsoleShortcut(.nudgeLeft, context: ConsoleShortcutContext(blocksTransportInFull: false, isTypingInTextInput: true))
        XCTAssertEqual(model.masterParams.crossfader, crossfader)
        model.performConsoleShortcut(.nudgeLeft, context: advanced)
        XCTAssertEqual(model.masterParams.crossfader, crossfader - 0.08, accuracy: 1e-9, "[ nudges the crossfader by 0.08")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }
}
