import Foundation
import XCTest

// U5 fix: the crate's heights and the Up next fold change layout (the stage, the NSTableView song table), so they
// must never run inside an animated transaction. LyraApp is not importable from tests, so the view sources are
// checked as text.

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
        XCTAssertTrue(src.contains("withoutCrateAnimation { viewModel.openCrateSearch() }"))
        XCTAssertTrue(src.contains("withoutCrateAnimation { viewModel.collapseCrate() }"))
    }

    func testHelperDisablesAnimations() throws {
        let src = try source("Sources/LyraApp/State/StudioViewModel+CrateShell.swift")
        XCTAssertTrue(src.contains("func withoutCrateAnimation"))
        XCTAssertTrue(src.contains("transaction.disablesAnimations = true"))
    }
}
