import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// The console follows the window: maximize, restore and a drag-resize all change the root view's size (the native
/// LW_EV_RESIZE path sets `rootView.frame` exactly like `setHeadlessSize`), and the console, set up as the app does it
/// (`fillsSuperview`), must cover the new size and lay its contents out across it.
final class ConsoleResizeTests: XCTestCase {
    @MainActor func testConsoleRefitsThroughMaximizeRestoreAndDragResize() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.updateSettings { $0.interfaceModeChosen = true; $0.interfaceMode = .advanced }
        let window = Window(headlessGraphics: ConsoleTestEnv.graphics, size: Size(1440, 900))
        let console = ConsoleRootView(model: model)
        console.fillsSuperview = true          // as in main.swift
        window.rootView.addSubview(console)
        console.attach(to: window)
        window.rootView.layoutIfNeeded()
        XCTAssertEqual(console.frame, Rect(0, 0, 1440, 900), "covers the window from the start")

        // Launch size → maximized → restored → dragged down to the window's minimum → dragged wider and shorter.
        // (The window enforces `ConsoleLayoutPlan.minimumSize`, so no real resize goes below it.)
        let minimum = ConsoleLayoutPlan.minimumSize
        for size in [Size(2560, 1400), Size(1440, 900), minimum, Size(1900, minimum.height)] {
            window.setHeadlessSize(size)
            window.rootView.layoutIfNeeded()
            XCTAssertEqual(console.frame, Rect(0, 0, size.width, size.height), "console refit to \(size)")
            // The contents reflow too: the visible top-level parts reach across the new width, not the old one.
            let visible = console.subviews.filter { !$0.isHidden && !$0.frame.isEmpty }
            let right = visible.map(\.frame.maxX).max() ?? 0
            XCTAssertGreaterThan(right, size.width * 0.9, "content spans the width at \(size)")
            XCTAssertLessThanOrEqual(right, size.width + 0.5, "nothing laid out past the right edge at \(size)")
        }
    }
}
