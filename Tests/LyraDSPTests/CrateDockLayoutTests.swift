import XCTest
@testable import LyraCore

/// The docked crate (owner feedback, 2026-11-28): a collapsed console with room under the full decks and the mixer
/// shows the whole crate shell there instead of a 40 pt strip over empty space. "Hide list" keeps the strip (stored).
/// Heights are the console's own (the window's content); the region under the stage is the height minus 96 pt and the
/// stage block; the decks and mixer row is 596 pt.
final class CrateDockLayoutTests: XCTestCase {
    private func layout(_ height: Double, setActive: Bool = false, hidden: Bool = false,
                        requested: CrateBrowseState = .collapsed, compact: Bool = false) -> CrateShellLayout {
        CrateShellLayout.make(requested: requested, width: 1600, height: height, isCompactMode: compact,
                              listHidden: hidden, aiDJSetActive: setActive)
    }

    // MARK: The heights

    func testShortWindowsKeepTheStrip() {
        for setActive in [false, true] {
            let at840 = layout(840, setActive: setActive)
            XCTAssertEqual(at840.stage, .compact)
            XCTAssertEqual(at840.presentation, .strip, "840: the compact stage takes the room")
            XCTAssertFalse(at840.dockFits)
            XCTAssertEqual(at840.dockHeight, 0)

            let at1000 = layout(1000, setActive: setActive)
            XCTAssertEqual(at1000.stage, .standard)
            XCTAssertEqual(at1000.presentation, .strip, "1000: about 150 pt under the decks, too little")
            XCTAssertFalse(at1000.dockFits)
            XCTAssertTrue(at1000.showsDecks)
        }
    }

    func testAt1200TheCrateDocksUnderTheDecks() {
        let plain = layout(1200)
        XCTAssertEqual(plain.stage, .expanded)
        XCTAssertEqual(plain.presentation, .docked)
        XCTAssertTrue(plain.showsDockedCrate)
        XCTAssertTrue(plain.showsDecks, "the full decks stay above the docked crate")
        XCTAssertFalse(plain.showsFoldedDecks)
        XCTAssertEqual(plain.dockHeight, 1200 - 96 - 254 - 596 - 10, accuracy: 0.001)

        // The live strip's 42 pt still leave the docked crate its minimum.
        let live = layout(1200, setActive: true)
        XCTAssertEqual(live.presentation, .docked)
        XCTAssertEqual(live.dockHeight, plain.dockHeight - 42, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(live.dockHeight, CrateShellLayout.dockMinHeight)
    }

    func testAt1490TheDockedCrateFillsTheOldEmptySpace() {
        let plain = layout(1490)
        XCTAssertEqual(plain.presentation, .docked)
        XCTAssertEqual(plain.dockHeight, 534, accuracy: 0.001)
        XCTAssertEqual(plain.visibleRows(windowHeight: 1490), 10)

        let live = layout(1490, setActive: true)
        XCTAssertEqual(live.presentation, .docked)
        XCTAssertEqual(live.dockHeight, 492, accuracy: 0.001)
    }

    func testTheDockAppearsFromItsMinimumRoom() {
        // Collapsed with the expanded stage: docked from 96 + 254 + 596 + 10 + 200 = 1156 pt (1198 with a set).
        XCTAssertEqual(layout(1155).presentation, .strip)
        XCTAssertEqual(layout(1156).presentation, .docked)
        XCTAssertEqual(layout(1197, setActive: true).presentation, .strip)
        XCTAssertEqual(layout(1198, setActive: true).presentation, .docked)
    }

    func testTheUsersCompactModeGivesTheStageRoomToTheDock() {
        // No stage: the region is 1000 - 96 = 904, so 298 pt under the decks.
        let compact = layout(1000, compact: true)
        XCTAssertEqual(compact.stage, .hidden)
        XCTAssertEqual(compact.presentation, .docked)
        XCTAssertEqual(compact.dockHeight, 298, accuracy: 0.001)
    }

    // MARK: Hide list

    func testHidingTheListKeepsTheStripButRemembersTheRoom() {
        for height in [1200.0, 1490] {
            let hidden = layout(height, hidden: true)
            XCTAssertEqual(hidden.presentation, .strip, "hidden at \(height)")
            XCTAssertTrue(hidden.dockFits, "Show list can dock it at \(height)")
            XCTAssertEqual(hidden.dockHeight, 0)
            XCTAssertEqual(hidden.visibleRows(windowHeight: height), 0)
            XCTAssertTrue(hidden.showsDecks)
        }
        XCTAssertFalse(layout(1000, hidden: true).dockFits, "Show list opens Browse on a short window")
    }

    func testBrowseAndFullAreUnchanged() {
        for hidden in [false, true] {
            let browse = layout(1490, hidden: hidden, requested: .browse)
            XCTAssertEqual(browse.presentation, .browse)
            XCTAssertFalse(browse.showsDecks)
            XCTAssertTrue(browse.showsFoldedDecks)
            XCTAssertFalse(browse.dockFits)
            XCTAssertEqual(layout(1490, hidden: hidden, requested: .full).presentation, .full)
            XCTAssertEqual(layout(840, hidden: hidden, requested: .browse).presentation, .full, "forced Full")
        }
    }

    // MARK: The plan

    func testDockPlanUsesTheMeasuredHeights() {
        let plan = CrateShellLayout.dockPlan(regionHeight: 900, deckRowHeight: 596, setActive: false, listHidden: false)
        XCTAssertTrue(plan.fits)
        XCTAssertTrue(plan.isDocked)
        XCTAssertEqual(plan.crateHeight, 294)
        // Taller decks (measured) leave too little.
        XCTAssertFalse(CrateShellLayout.dockPlan(regionHeight: 900, deckRowHeight: 700, setActive: false,
                                                 listHidden: false).fits)
        // The measured region overrides the estimate.
        XCTAssertEqual(CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1000, regionHeight: 900,
                                             deckRowHeight: 596).presentation, .docked)
        XCTAssertEqual(CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1490, regionHeight: 1100,
                                             deckRowHeight: 900).presentation, .strip)
    }

    func testDockPlanNeverGoesNegativeOrBreaksOnBadInput() {
        let plan = CrateShellLayout.dockPlan(regionHeight: .nan, deckRowHeight: 596, setActive: true, listHidden: false)
        XCTAssertFalse(plan.fits)
        XCTAssertFalse(plan.isDocked)
        XCTAssertEqual(plan.crateHeight, 0)
        XCTAssertEqual(CrateShellLayout.dockPlan(regionHeight: 100, deckRowHeight: 596, setActive: false,
                                                 listHidden: false).crateHeight, 0)
    }

    func testTheEstimateMatchesTheMeasuredConsole() {
        // Measured: the region is the console height minus 96 pt, minus the stage and its 10 pt gap.
        XCTAssertEqual(CrateShellLayout.estimatedRegionHeight(windowHeight: 1200, stage: .expanded), 1200 - 96 - 254)
        XCTAssertEqual(CrateShellLayout.estimatedRegionHeight(windowHeight: 1000, stage: .standard), 1000 - 96 - 150)
        XCTAssertEqual(CrateShellLayout.estimatedRegionHeight(windowHeight: 1000, stage: .hidden), 904)
    }

    // MARK: The stored flag

    func testCrateListHiddenIsStoredAndDefaultsToShown() throws {
        XCTAssertFalse(StudioSettings().crateListHidden)
        let old = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"autoPlayOnLoad": true}"#.utf8))
        XCTAssertFalse(old.crateListHidden, "older files show the list")
        var settings = StudioSettings()
        settings.crateListHidden = true
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(back.crateListHidden)
    }
}

/// The one console's views keep its layout rules (LyraApp is not importable from tests, so the sources are read as text).
final class OneConsoleViewSourceTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// The song list is always there: under the decks, or bigger with the decks folded. No state of the window hides it.
    func testTheSongListIsAlwaysOnScreen() throws {
        let console = try source("Sources/LyraApp/Views/MainConsoleView.swift")
        let list = try XCTUnwrap(console.range(of: "SongListPanel(viewModel: viewModel, layout: layout"))
        let ifs = console[..<list.lowerBound].components(separatedBy: "if layout.isListBig {").count - 1
        XCTAssertEqual(ifs, 1, "only the deck row depends on the bigger list")
        XCTAssertTrue(console.contains("FoldedDecksBar(viewModel: viewModel)"))
        XCTAssertFalse(console.contains("crateListHidden"))
        XCTAssertFalse(console.contains("interfaceMode"), "one console, not two")
    }

    /// The decks keep their own height and are measured once; the list and the lanes give the room.
    func testTheDecksAreMeasuredAndNeverSqueezed() throws {
        let console = try source("Sources/LyraApp/Views/MainConsoleView.swift")
        let row = try XCTUnwrap(console.range(of: "deckRow\n"))
        let after = String(console[row.lowerBound...].prefix(420))
        XCTAssertTrue(after.contains(".fixedSize(horizontal: false, vertical: true)"))
        XCTAssertEqual(console.components(separatedBy: "deckRowHeight = Double($0)").count - 1, 1, "one measurement")
        XCTAssertTrue(console.contains("OneConsoleLayout.make("), "the heights come from the tested rule")
    }

    /// The bigger list and the console under the decks are one view, so the songs and the scroll position stay.
    func testTheSameListIsUsedInBothSizes() throws {
        let views = try source("Sources/LyraApp/Views/MainConsoleView.swift")
        XCTAssertEqual(views.components(separatedBy: "SongListPanel(").count - 1, 1)
        let header = try source("Sources/LyraApp/Views/Crate/SongListHeader.swift")
        XCTAssertTrue(header.contains(".tutorialAnchor(.crateCollapsedStrip)"), "the Bigger list button keeps its anchor")
    }

    /// The mixing engine writes its reasons in its own words. Each one has a plain sentence on this console.
    func testEveryReasonOfTheMixingEngineHasAPlainSentence() throws {
        let engine = try source("Core/Sources/LyraCore/Autopilot/AutopilotController.swift")
        let pattern = try NSRegularExpression(
            pattern: #"(?:recover|failOneShot)\("([^"]+)"|recovering\(reason: "([^"]+)"|reason = "([^"]+)"|abort\w+\([^\n]*reason: "([^"]+)""#)
        let title = try NSRegularExpression(pattern: #"\\\([A-Za-z.]+\)"#)
        var reasons: Set<String> = []
        for match in pattern.matches(in: engine, range: NSRange(engine.startIndex..., in: engine)) {
            for group in 1..<match.numberOfRanges {
                guard let range = Range(match.range(at: group), in: engine) else { continue }
                let text = String(engine[range])
                reasons.insert(title.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "Ascend"))
            }
        }
        XCTAssertGreaterThan(reasons.count, 12, "the pattern no longer finds them")
        for reason in reasons {
            let isPlain = ConsoleWords.aiDJHiccup(reason) != ConsoleWords.sentence(reason)
                || ConsoleWords.mixStopped(reason) != "The mix stopped: \(reason)"
            XCTAssertTrue(isPlain, "no plain words for: \(reason)")
        }
    }
}

extension CrateDockLayoutTests {
    // Just above 920 pt with an AI DJ set, the standard stage left ~70 pt under the decks while the live strip and the
    // crate strip need 92: the strip was pushed off the window. In that band the compact stage takes over.
    func testFrom920To1000WithASetTheStripsAlwaysFitUnderTheDecks() {
        for deckRow in [CrateShellLayout.deckRowBudget, 606, 620] {
            for h in stride(from: 920.0, through: 1000, by: 1) {
                for setActive in [false, true] {
                    let l = CrateShellLayout.make(requested: .collapsed, width: 1600, height: h, aiDJSetActive: setActive,
                                                  deckRowHeight: deckRow)
                    let needed = CrateShellLayout.stripBlockHeight(setActive: setActive)
                    switch l.stage {
                    case .standard:
                        let room = CrateShellLayout.estimatedRegionHeight(windowHeight: h, stage: .standard) - deckRow
                        XCTAssertGreaterThanOrEqual(room, needed, "\(h) pt, decks \(deckRow), set \(setActive)")
                    case .compact:
                        // The compact stage sizes itself to what is left: decks, live strip and crate strip all fit.
                        let region = CrateShellLayout.estimatedRegionHeight(windowHeight: h, stage: .compact)
                        let plan = CrateShellLayout.compactPlan(regionHeight: region, deckRowHeight: deckRow,
                                                                dockHeight: CrateBrowseRules.collapsedHeight,
                                                                stripHeight: setActive ? AIDJStripModel.slimStripHeight : nil)
                        XCTAssertLessThanOrEqual(plan.decksY + deckRow, (plan.stripY ?? plan.dockY) + 1e-6, "\(h) pt")
                        XCTAssertLessThanOrEqual(plan.dockY + CrateBrowseRules.collapsedHeight, region + 1e-6)
                    default:
                        XCTFail("unexpected stage \(l.stage) at \(h)")
                    }
                }
            }
        }
        // The band itself: with a set and the budgeted decks the standard stage needs 842 + 92 = 934 pt.
        XCTAssertEqual(layout(925, setActive: true).stage, .compact)
        XCTAssertEqual(layout(933, setActive: true).stage, .compact)
        XCTAssertEqual(layout(934, setActive: true).stage, .standard)
        XCTAssertEqual(layout(925).stage, .standard, "without a set the crate strip alone fits")
        // Taller decks (measured) widen the band.
        XCTAssertEqual(CrateShellLayout.make(requested: .collapsed, width: 1600, height: 950, aiDJSetActive: true,
                                             deckRowHeight: 620).stage, .compact)
    }

    func testTheExpandedStageStepsDownToStandardBeforeCompact() {
        // Very tall decks: the expanded lanes would leave no room, the standard ones do.
        let l = CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1060, aiDJSetActive: true, deckRowHeight: 700)
        XCTAssertEqual(l.stage, .standard)
        XCTAssertEqual(layout(1060, setActive: true).stage, .expanded)
    }

    // ⌘K with the list hidden on a window where the crate docks: the list is shown again and Search everything is
    // picked in the same turn, before the docked crate has appeared. Picking must not open Browse.
    func testPickingASourceDocksFromTheLayoutDataNotFromTheViewAppearing() {
        XCTAssertFalse(CrateShellLayout.pickingASourceOpensBrowse(requested: .collapsed, dockFits: true, listHidden: false))
        XCTAssertTrue(CrateShellLayout.pickingASourceOpensBrowse(requested: .collapsed, dockFits: true, listHidden: true),
                      "the strip (list hidden): a source opens Browse")
        XCTAssertTrue(CrateShellLayout.pickingASourceOpensBrowse(requested: .collapsed, dockFits: false, listHidden: false))
        XCTAssertFalse(CrateShellLayout.pickingASourceOpensBrowse(requested: .browse, dockFits: false, listHidden: false))
        XCTAssertFalse(CrateShellLayout.pickingASourceOpensBrowse(requested: .full, dockFits: true, listHidden: true))
    }

    func testAShortDockedCrateFoldsUpNextIntoTheRail() {
        let short = CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1200)
        XCTAssertEqual(short.presentation, .docked)
        XCTAssertEqual(short.upNext, .rail, "about 244 pt: the Up next column would not fit")
        let tall = CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1490)
        XCTAssertEqual(tall.upNext, .column)
        XCTAssertGreaterThan(short.centreWidth(windowWidth: 1600), tall.centreWidth(windowWidth: 1600))
        // Browse at the same height keeps its column.
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1600, height: 1200).upNext, .column)
    }
}
