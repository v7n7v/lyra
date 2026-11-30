import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// Renders the crate headlessly and writes PNGs (see `LYRA_SCREENSHOT_DIR`) to compare with docs/mockups/crate.png.
final class CrateScreenshotTests: XCTestCase {
    @MainActor func testBrowseStateWithTheTableUpNextAndSidebar() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        model.crateShell.searchText = "tizita"
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        crate.refresh()
        await pumpUntil(2, "rows") { crate.centre.table.rows.count >= 8 }
        // Selection and a hover show the row keycaps; the loaded song shows its ON B tag and deck edge.
        crate.centre.table.mouseMoved(MouseEvent(location: Point(300, SongTableMetrics.headerHeight + SongTableMetrics.rowHeight * 1.5)))
        XCTAssertNotNil(window.writeScreenshot("crate-browse"))
        XCTAssertGreaterThan(crate.centre.table.rows.count, 0)
    }

    @MainActor func testBrowseWithFiltersAndTheLibrarySource() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        model.selectCrateSource(.library)
        model.crateShell.filters = TrackFilters(fitsDeck: .a, bpmRange: 124...132)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        crate.refresh()
        _ = window.renderToBitmap()
        XCTAssertNotNil(window.writeScreenshot("crate-browse-filters"))
    }

    @MainActor func testFullStateCollapsedStripAndTheRail() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        var (window, crate) = CrateScenario.crateWindow(model, box: box, width: 1320, height: 840, state: .full,
                                                        frame: Rect(14, 140, 1292, 690))
        crate.windowSizeOverride = Size(1320, 840)
        crate.refresh()
        XCTAssertNotNil(window.writeScreenshot("crate-full-1320x840"))
        // Narrow window: Up next is a rail.
        (window, crate) = CrateScenario.crateWindow(model, box: box, width: 1100, height: 900, state: .browse, frame: Rect(14, 286, 1072, 604))
        crate.refresh()
        XCTAssertEqual(crate.consoleLayout.upNext, .rail)
        XCTAssertNotNil(window.writeScreenshot("crate-rail-1100"))
        // Collapsed.
        (window, crate) = CrateScenario.crateWindow(model, box: box, width: 1440, height: 120, state: .collapsed, frame: Rect(14, 40, 1412, 40))
        crate.refresh()
        XCTAssertNotNil(window.writeScreenshot("crate-collapsed"))
    }

    @MainActor func testEmptyStates() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        box.track(model)
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        model.selectCrateSource(.library)
        crate.refresh()
        XCTAssertNotNil(window.writeScreenshot("crate-empty-library"))
        XCTAssertEqual(crate.centre.table.rows.count, 0)
    }
}
