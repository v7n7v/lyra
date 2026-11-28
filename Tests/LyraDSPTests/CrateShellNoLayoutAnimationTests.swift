import Foundation
import XCTest

// U5 fix: the crate's heights and the Up next fold change layout (the stage, the NSTableView song table), so they
// must never be laid out frame by frame. The collapsed <-> open swap keeps its own insert / remove transitions (render
// server layers). LyraApp is not importable from tests, so the view sources are checked as text.

final class CrateShellNoLayoutAnimationTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testCrateHeightAndUpNextFoldPathsDoNotUseWithAnimation() throws {
        for path in ["Sources/LyraApp/Views/Crate/UpNextColumn.swift",
                     "Sources/LyraApp/Views/Crate/CrateShellParts.swift",
                     "Sources/LyraApp/Views/Crate/CrateSearchHeader.swift"] {
            XCTAssertFalse(try source(path).contains("withAnimation("), "\(path) animates layout")
        }
    }

    func testShortcutsOnlyAnimateTheLiteSheet() throws {
        let src = try source("Sources/LyraApp/Views/ConsoleShortcutButtons.swift")
        // The only remaining withAnimation calls are the Lite drawer / full sheet ones.
        let animated = src.components(separatedBy: "\n").filter { $0.contains("withAnimation(") }
        XCTAssertEqual(animated.count, 2, "Lite drawer toggle and Lite sheet close only: \(animated)")
        XCTAssertTrue(src.contains("withCrateRegionSwap { viewModel.openCrateSearch() }"))
        XCTAssertTrue(src.contains("withCrateRegionSwap { viewModel.collapseCrate() }"))
    }

    /// The collapsed <-> open paths keep the fold's insert / remove transitions: they must not set `disablesAnimations`.
    func testRegionSwapKeepsTransitionsAndHeightCutDisablesThem() throws {
        let src = try source("Sources/LyraApp/State/StudioViewModel+CrateShell.swift")
        let swap = try XCTUnwrap(src.range(of: "func withCrateRegionSwap"))
        let swapBody = String(src[swap.lowerBound...].prefix(260))
        XCTAssertTrue(swapBody.contains("transaction.animation = nil"))
        XCTAssertFalse(swapBody.contains("disablesAnimations"))
        let cut = try XCTUnwrap(src.range(of: "func withoutCrateAnimation"))
        XCTAssertTrue(String(src[cut.lowerBound...].prefix(200)).contains("transaction.disablesAnimations = true"))
        // Browse <-> Full still cuts; to / from the strip uses the swap.
        XCTAssertTrue(src.contains("withoutCrateAnimation { crateBrowseState = state }"))
        XCTAssertTrue(src.contains("withCrateRegionSwap { crateBrowseState = state }"))
        // The Up next fold stays a cut.
        XCTAssertTrue(try source("Sources/LyraApp/Views/Crate/UpNextColumn.swift").contains("withoutCrateAnimation { shell.upNextFolded"))
        // The in-crate collapse / open paths do not cut the fold's transition.
        for path in ["Sources/LyraApp/Views/ConsoleShortcutButtons.swift", "Sources/LyraApp/Views/Crate/CrateShellParts.swift",
                     "Sources/LyraApp/Views/Crate/CrateSearchHeader.swift"] {
            let text = try source(path)
            XCTAssertFalse(text.contains("disablesAnimations"), path)
            XCTAssertFalse(text.contains("withoutCrateAnimation"), "\(path) cuts the fold")
        }
    }

    /// Only the region swap animates: the stage and the region frame carry a nil animation.
    func testMainConsoleAnimatesOnlyTheSwap() throws {
        let src = try source("Sources/LyraApp/Views/MainConsoleView.swift")
        let marker = ".animation(.easeInOut(duration: 0.22), value: layout.showsDecks)"
        let anim = try XCTUnwrap(src.range(of: marker))
        let after = String(src[anim.upperBound...].prefix(240))
        XCTAssertTrue(after.contains(".frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)"))
        XCTAssertTrue(after.contains(".transaction { $0.animation = nil }"))
        let stage = try XCTUnwrap(src.range(of: "WaveformStageHost("))
        XCTAssertTrue(String(src[stage.lowerBound...].prefix(500)).contains(".transaction { $0.animation = nil }"))
    }

    func testEscIsClaimedByTheCrateNameField() throws {
        XCTAssertTrue(try source("Sources/LyraApp/Views/ConsoleShortcutButtons.swift").contains("CrateSearchFocus.isNaming"))
    }
}
