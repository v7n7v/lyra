import XCTest
@testable import LyraCore

/// U5: the crate's three heights (crate plan §3, §10): when Browse turns into Full, what the console draws at each
/// height, and the Up next / sidebar widths.
final class CrateBrowseRulesTests: XCTestCase {
    // MARK: The frozen numbers

    func testFrozenConstants() {
        XCTAssertEqual(CrateBrowseRules.fullBelowHeight, 900)
        XCTAssertEqual(CrateBrowseRules.minimumRows, 8)
        XCTAssertEqual(CrateBrowseRules.collapsedHeight, 40)
        XCTAssertEqual(CrateBrowseRules.foldedBarHeight, 40, "FoldedDecksBar.height")
    }

    // MARK: effectiveState

    func testCollapsedAndFullAreKeptAsRequested() {
        for height in [600.0, 840, 1000, 1400] {
            XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .collapsed, windowHeight: height), .collapsed)
            XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .full, windowHeight: height), .full)
        }
    }

    func testBrowseBecomesFullBelow900() {
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: 840), .full)
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: 899.5), .full)
    }

    func testBrowseStaysBrowseFrom900() {
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: 900), .browse)
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: 1000), .browse)
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: 1600), .browse)
    }

    func testBrowseShowsAtLeastEightRowsAt900AndAbove() {
        for height in stride(from: 900.0, through: 1400, by: 25) {
            XCTAssertGreaterThanOrEqual(CrateBrowseRules.rowsAvailable(windowHeight: height, stage: .standard),
                                        CrateBrowseRules.minimumRows, "height \(height)")
        }
    }

    func testNonFiniteHeightIsFull() {
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: .nan), .full)
        XCTAssertEqual(CrateBrowseRules.rowsAvailable(windowHeight: .nan, stage: .standard), 0)
        XCTAssertEqual(CrateBrowseRules.rowsAvailable(windowHeight: 100, stage: .standard), 0)
    }

    func testRowsGrowWithHeightAndShrinkWithTheStage() {
        let small = CrateBrowseRules.rowsAvailable(windowHeight: 1000, stage: .standard)
        let large = CrateBrowseRules.rowsAvailable(windowHeight: 1200, stage: .standard)
        XCTAssertGreaterThan(large, small)
        XCTAssertGreaterThan(CrateBrowseRules.rowsAvailable(windowHeight: 840, stage: .overviewsOnly),
                             CrateBrowseRules.rowsAvailable(windowHeight: 840, stage: .standard))
        XCTAssertGreaterThan(CrateBrowseRules.rowsAvailable(windowHeight: 1000, stage: .hidden),
                             CrateBrowseRules.rowsAvailable(windowHeight: 1000, stage: .standard))
    }

    func testFullAt840StillShowsEightRowsWithBothLanes() {
        // 1320 x 840: the lanes shrink to overviews (both decks) and the table still has room for 8 rows.
        let layout = CrateShellLayout.make(requested: .browse, width: 1320, height: 840)
        XCTAssertEqual(layout.state, .full)
        XCTAssertEqual(layout.stage, .overviewsOnly)
        XCTAssertGreaterThanOrEqual(layout.visibleRows(windowHeight: 840), CrateBrowseRules.minimumRows)
    }

    // MARK: The console layout

    func testCollapsedAt1600x1000DrawsTheDecksAndTheTallLanes() {
        let layout = CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1000)
        XCTAssertEqual(layout.state, .collapsed)
        XCTAssertTrue(layout.showsDecks)
        XCTAssertFalse(layout.showsFoldedDecks)
        XCTAssertEqual(layout.stage, .standard)
        XCTAssertEqual(layout.visibleRows(windowHeight: 1000), 0)
    }

    func testCollapsedDrawsTheExpandedLanesOnTallWindows() {
        XCTAssertEqual(CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1080).stage, .expanded)
        XCTAssertEqual(CrateShellLayout.make(requested: .collapsed, width: 1600, height: 1059).stage, .standard)
    }

    func testCollapsedStageChoiceIsPinnedAcrossTheHeights() {
        // The waveforms stay visible: short windows draw the compact stage, 920 the standard one, 1060 the tall one.
        let expected: [(Double, CrateStageChoice)] = [(840, .compact), (880, .compact), (919, .compact),
                                                      (920, .standard), (1059, .standard), (1060, .expanded)]
        for (height, stage) in expected {
            let layout = CrateShellLayout.make(requested: .collapsed, width: 1320, height: height)
            XCTAssertEqual(layout.stage, stage, "collapsed at \(height) pt")
            XCTAssertTrue(layout.showsDecks, "the decks are drawn at \(height) pt")
        }
    }

    func testTheUsersCompactModeStillHidesTheStage() {
        for height in [840.0, 880, 919, 920, 1000, 1060] {
            XCTAssertEqual(CrateShellLayout.make(requested: .collapsed, width: 1320, height: height,
                                                 isCompactMode: true).stage, .hidden, "Compact at \(height) pt")
        }
    }

    func testTheCompactStageIsOnlyForTheCollapsedConsole() {
        // Open, a short window keeps Full's overviews on top (the compact stage never sits above the crate).
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1320, height: 880).stage, .overviewsOnly)
        XCTAssertEqual(CrateShellLayout.make(requested: .full, width: 1320, height: 880).stage, .overviewsOnly)
    }

    // MARK: The compact stage's room (measured 1320 x H: the region is H - 96, the decks and mixer row 596 pt, the
    // crate strip's dock 54 pt)

    private func compactPlan(windowHeight: Double, setActive: Bool) -> CrateShellLayout.CompactPlan {
        CrateShellLayout.compactPlan(regionHeight: windowHeight - 96, deckRowHeight: 596, dockHeight: 54,
                                     stripHeight: setActive ? AIDJStripModel.slimStripHeight : nil)
    }

    func testCompactStageAt840() {
        let plan = compactPlan(windowHeight: 840, setActive: false)
        XCTAssertEqual(plan.stageRoom, 74)
        XCTAssertEqual(plan.stageHeight, 73, "two 35 pt lanes, no overviews")
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: plan.stageRoom)?.laneHeight, 35)
        XCTAssertEqual(plan.decksY, 83)
        XCTAssertEqual(plan.dockY, 690)
        XCTAssertNil(plan.stripY)

        // A set is active: the live strip keeps its room above the crate strip, the lanes get thinner but stay.
        let live = compactPlan(windowHeight: 840, setActive: true)
        XCTAssertEqual(live.stageRoom, 36)
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: live.stageRoom)?.laneHeight, 16)
        XCTAssertEqual(live.stripY, 648)
        XCTAssertGreaterThanOrEqual(live.dockY - (live.stripY ?? 0), 40, "at least 40 pt for the live strip")
    }

    func testCompactStageAt880AndAt919() {
        let at880 = compactPlan(windowHeight: 880, setActive: false)
        let metrics880 = WaveformStageMath.compactMetrics(height: at880.stageRoom)
        XCTAssertEqual(at880.stageHeight, 114)
        XCTAssertEqual(metrics880?.laneHeight, 43)
        XCTAssertEqual(metrics880?.overviewHeight, 8, "thin overviews come back")
        XCTAssertEqual(compactPlan(windowHeight: 880, setActive: true).stageHeight, 75)

        // Just below 920 the compact stage is the standard stage, so crossing 920 moves nothing.
        let standard = WaveformStageMath.metrics(for: .standard)
        let at919 = compactPlan(windowHeight: 919, setActive: false)
        XCTAssertEqual(at919.stageHeight, standard.totalHeight)
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: at919.stageRoom), standard)
        XCTAssertEqual(at919.decksY, standard.totalHeight + CrateShellLayout.compactStageGap)
    }

    func testCompactStageNeverPushesTheDecksOrTheStrips() {
        for height in stride(from: 840.0, through: 919, by: 1) {
            for setActive in [false, true] {
                let plan = compactPlan(windowHeight: height, setActive: setActive)
                XCTAssertGreaterThan(plan.stageHeight, 0, "the lanes are drawn at \(height) pt, set \(setActive)")
                XCTAssertLessThanOrEqual(plan.stageHeight, plan.stageRoom)
                XCTAssertLessThanOrEqual(plan.stageHeight, WaveformStageMath.metrics(for: .standard).totalHeight)
                XCTAssertEqual(plan.dockY, height - 96 - 54, "the crate strip stays at the bottom")
                let decksBottom = plan.decksY + 596
                let below = plan.stripY.map { $0 - CrateShellLayout.compactStripTopGap }
                    ?? plan.dockY - CrateShellLayout.compactDockGap
                XCTAssertLessThanOrEqual(decksBottom, below + 0.001, "the decks keep their height at \(height) pt")
            }
        }
    }

    func testCompactStageGivesWayWhenThereIsNoRoom() {
        let plan = CrateShellLayout.compactPlan(regionHeight: 680, deckRowHeight: 596, dockHeight: 54, stripHeight: nil)
        XCTAssertEqual(plan.stageHeight, 0, "10 pt of room: no lanes, and the decks start at the top")
        XCTAssertEqual(plan.decksY, 0)
        XCTAssertEqual(plan.dockY, 626)
    }

    // The compact stage with a measured deck row (not the 596 pt budget): the same window flips between the compact and
    // the standard stage with the decks' real height, and the compact plan keeps the decks' own height.
    func testTheCompactDecisionFollowsTheMeasuredDeckRow() {
        func stage(_ height: Double, deckRow: Double?, setActive: Bool = true) -> CrateStageChoice {
            CrateShellLayout.make(requested: .collapsed, width: 1600, height: height, aiDJSetActive: setActive,
                                  deckRowHeight: deckRow).stage
        }
        // 925 pt with a set: the budgeted decks (596) need 934 pt for the standard stage, so it is compact...
        XCTAssertEqual(stage(925, deckRow: nil), .compact)
        XCTAssertEqual(stage(925, deckRow: CrateShellLayout.deckRowBudget), .compact)
        // ...shorter decks, as measured, leave room for the standard stage (the budget says compact)...
        XCTAssertEqual(stage(925, deckRow: 560), .standard)
        // ...and taller measured decks keep it compact further up (the strips must fit under the decks).
        XCTAssertEqual(stage(950, deckRow: 620), .compact)
        XCTAssertEqual(stage(950, deckRow: 596), .standard)
        // Below 920 it is compact whatever the measurement, and the console keeps the strip (no docked crate).
        for deckRow in [nil, 540, 596, 700] as [Double?] {
            let l = CrateShellLayout.make(requested: .collapsed, width: 1600, height: 880, deckRowHeight: deckRow)
            XCTAssertEqual(l.stage, .compact)
            XCTAssertEqual(l.presentation, .strip)
            XCTAssertFalse(l.dockFits)
        }
        // The compact plan places the stage in what the measured decks leave: 40 pt shorter decks, 40 pt more room.
        let region = 880.0 - 96
        let budgeted = CrateShellLayout.compactPlan(regionHeight: region, deckRowHeight: 596, dockHeight: 54, stripHeight: nil)
        let measured = CrateShellLayout.compactPlan(regionHeight: region, deckRowHeight: 556, dockHeight: 54, stripHeight: nil)
        XCTAssertEqual(measured.stageRoom, budgeted.stageRoom + 40)
        XCTAssertEqual(measured.dockY, budgeted.dockY, "the crate strip stays at the bottom")
        XCTAssertLessThanOrEqual(measured.decksY + 556, measured.dockY - CrateShellLayout.compactDockGap + 0.001)
    }

    func testBrowseAt1600x1000FoldsTheDecksAndKeepsTheLanesOnTop() {
        let layout = CrateShellLayout.make(requested: .browse, width: 1600, height: 1000)
        XCTAssertEqual(layout.state, .browse)
        XCTAssertFalse(layout.isForcedFull)
        XCTAssertFalse(layout.showsDecks)
        XCTAssertTrue(layout.showsFoldedDecks)
        XCTAssertEqual(layout.stage, .standard)
        XCTAssertGreaterThanOrEqual(layout.visibleRows(windowHeight: 1000), CrateBrowseRules.minimumRows)
    }

    func testBrowseInCompactModeStillShowsTheLanes() {
        let layout = CrateShellLayout.make(requested: .browse, width: 1600, height: 1000, isCompactMode: true)
        XCTAssertEqual(layout.stage, .standard, "the waveforms stay on top while browsing")
    }

    func testForcedFullIsReportedAndLiftsWithHeight() {
        XCTAssertTrue(CrateShellLayout.make(requested: .browse, width: 1320, height: 840).isForcedFull)
        XCTAssertFalse(CrateShellLayout.make(requested: .full, width: 1320, height: 840).isForcedFull)
        XCTAssertFalse(CrateShellLayout.make(requested: .browse, width: 1320, height: 1000).isForcedFull)
    }

    func testFullAlwaysDrawsOverviewsAndTheFoldedBar() {
        for height in [700.0, 840, 1000, 1300] {
            let layout = CrateShellLayout.make(requested: .full, width: 1600, height: height)
            XCTAssertEqual(layout.stage, .overviewsOnly)
            XCTAssertTrue(layout.showsFoldedDecks)
            XCTAssertFalse(layout.showsDecks)
        }
    }

    // MARK: Widths

    func testUpNextFoldsIntoARailOnNarrowWindows() {
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1320, height: 1000).upNext, .column)
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1600, height: 1000).upNext, .column)
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1100, height: 1000).upNext, .rail)
    }

    func testSidebarNarrowsBelowTheBreakpoint() {
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1320, height: 1000).sidebarWidth, CrateBrowseRules.sidebarWidth)
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 1200, height: 1000).sidebarWidth,
                       CrateBrowseRules.compactSidebarWidth)
    }

    func testTheCentreColumnKeepsRoomForTheTableAt1320() {
        let layout = CrateShellLayout.make(requested: .browse, width: 1320, height: 1000)
        let width = layout.centreWidth(windowWidth: 1320)
        XCTAssertGreaterThanOrEqual(width, 640, "the song table needs about 640 pt for all its columns")
        let columns = CrateShellLayout.tableColumns(centreWidth: width)
        XCTAssertTrue(columns.waveform)
        XCTAssertTrue(columns.energy)
    }

    func testTheCentreColumnGrowsWithTheWindow() {
        let narrow = CrateShellLayout.make(requested: .browse, width: 1320, height: 1000)
        let wide = CrateShellLayout.make(requested: .browse, width: 1600, height: 1000)
        XCTAssertEqual(wide.centreWidth(windowWidth: 1600) - narrow.centreWidth(windowWidth: 1320), 280, accuracy: 0.01)
        // A rail takes less than the column, so the centre is wider next to it.
        let rail = CrateShellLayout.make(requested: .browse, width: 1100, height: 1000)
        XCTAssertEqual(rail.upNext, .rail)
        XCTAssertGreaterThan(rail.centreWidth(windowWidth: 1100), 0)
        XCTAssertEqual(CrateShellLayout.make(requested: .browse, width: 100, height: 1000).centreWidth(windowWidth: 100), 0)
    }

    func testOptionalTableColumnsDropOutOnNarrowCentres() {
        XCTAssertTrue(CrateShellLayout.tableColumns(centreWidth: 700).energy)
        XCTAssertFalse(CrateShellLayout.tableColumns(centreWidth: 600).energy)
        XCTAssertTrue(CrateShellLayout.tableColumns(centreWidth: 600).waveform)
        XCTAssertFalse(CrateShellLayout.tableColumns(centreWidth: 500).waveform)
        XCTAssertFalse(CrateShellLayout.tableColumns(centreWidth: 0).waveform)
    }

    func testStageBudgetsAreOrdered() {
        XCTAssertEqual(CrateBrowseRules.stageHeight(.hidden), 0)
        XCTAssertLessThanOrEqual(CrateBrowseRules.stageHeight(.compact), CrateBrowseRules.stageHeight(.standard))
        XCTAssertLessThan(CrateBrowseRules.stageHeight(.overviewsOnly), CrateBrowseRules.stageHeight(.standard))
        XCTAssertLessThan(CrateBrowseRules.stageHeight(.standard), CrateBrowseRules.stageHeight(.expanded))
    }
}
