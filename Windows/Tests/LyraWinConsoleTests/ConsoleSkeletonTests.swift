import XCTest
import LyraWinUI
import LyraWinAppModel
@testable import LyraWinConsole

final class ConsoleSkeletonTests: XCTestCase {
    @MainActor func testConsoleBuildsItsRegions() async {
        let model = StudioViewModel(environment: .isolated(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        let console = ConsoleRootView(model: model)
        XCTAssertFalse(console.deckA === console.deckB)
    }
}
