import Foundation
import XCTest

// The list's height and the Up next fold change layout (the waveforms, the NSTableView song table), so they must never be
// laid out frame by frame. LyraApp is not importable from tests, so the view sources are checked as text.

final class CrateShellNoLayoutAnimationTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testTheListAndTheUpNextFoldAreNeverAnimated() throws {
        for path in ["Sources/LyraApp/Views/MainConsoleView.swift",
                     "Sources/LyraApp/Views/ConsoleShortcutButtons.swift",
                     "Sources/LyraApp/Views/Crate/SongListPanel.swift",
                     "Sources/LyraApp/Views/Crate/SongListHeader.swift",
                     "Sources/LyraApp/Views/Crate/CrateCentreColumn.swift",
                     "Sources/LyraApp/Views/Crate/UpNextColumn.swift",
                     "Sources/LyraApp/State/StudioViewModel+CrateShell.swift"] {
            XCTAssertFalse(try source(path).contains("withAnimation("), "\(path) animates layout")
        }
    }

    /// The bigger list and the Up next fold go through the one helper that switches animations off.
    func testLayoutChangesAreCuts() throws {
        let src = try source("Sources/LyraApp/State/StudioViewModel+CrateShell.swift")
        let cut = try XCTUnwrap(src.range(of: "func withoutCrateAnimation"))
        XCTAssertTrue(String(src[cut.lowerBound...].prefix(200)).contains("transaction.disablesAnimations = true"))
        XCTAssertTrue(src.contains("withoutCrateAnimation { isListBig = big }"))
        XCTAssertTrue(try source("Sources/LyraApp/Views/Crate/UpNextColumn.swift").contains("withoutCrateAnimation { shell.upNextFolded"))
        XCTAssertTrue(try source("Sources/LyraApp/Views/MainConsoleView.swift").contains(".transaction(value: layout) { $0.animation = nil }"))
    }

    func testEscIsClaimedByTheCrateNameField() throws {
        XCTAssertTrue(try source("Sources/LyraApp/Views/ConsoleShortcutButtons.swift").contains("CrateSearchFocus.isNaming"))
    }
}
