import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// The 220 ms mode cross-fade, run over a test clock (headless windows otherwise finish animations at once). A swap that
/// lands inside a running fade must win: the earlier fade's end may not hide what the later plan shows.
final class ConsoleFadeTests: XCTestCase {
    private final class Clock { var now = 0.0 }

    @MainActor private func scene(_ box: ConsoleSandbox) -> (StudioViewModel, ConsoleRootView, Window, Clock) {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.updateSettings { $0.interfaceModeChosen = true; $0.interfaceMode = .advanced }
        model.crateBrowseState = .collapsed
        let window = Window(headlessGraphics: ConsoleTestEnv.graphics, size: Size(1440, 900))
        let clock = Clock()
        window.animationClock = { clock.now }
        let console = ConsoleRootView(model: model)
        window.rootView.addSubview(console)
        console.frame = window.rootView.bounds
        console.attach(to: window)
        window.rootView.layoutIfNeeded()
        return (model, console, window, clock)
    }

    @MainActor private func switchMode(_ mode: InterfaceMode, _ model: StudioViewModel, _ console: ConsoleRootView) {
        model.setInterfaceMode(mode)
        console.syncNow()
        console.layoutIfNeeded()
    }

    @MainActor private func at(_ t: Double, _ clock: Clock, _ window: Window) { clock.now = t; window.stepAnimations() }

    @MainActor func testAnUninterruptedFadeEndsWithTheNewRegionsOnly() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, console, window, clock) = scene(box)
        switchMode(.lite, model, console)
        at(0.1, clock, window)
        XCTAssertFalse(console.deckA.isHidden, "mid-fade the outgoing decks are still drawn")
        XCTAssertLessThan(console.deckA.alpha, 1)
        at(1, clock, window)
        XCTAssertTrue(console.deckA.isHidden && console.mixer.isHidden && console.deckB.isHidden)
        XCTAssertFalse(console.liteHost.isHidden)
        XCTAssertEqual(console.liteHost.alpha, 1)
    }

    @MainActor func testAdvancedLiteAdvancedInsideTheFadeLeavesTheDecksShown() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, console, window, clock) = scene(box)
        switchMode(.lite, model, console)
        at(0.1, clock, window)
        switchMode(.advanced, model, console)          // inside the first 220 ms fade
        at(0.15, clock, window)
        at(1, clock, window)                           // both fades are past their end
        for v in [console.deckA, console.mixer, console.deckB] as [View] {
            XCTAssertFalse(v.isHidden, "\(type(of: v)) must stay shown in Advanced")
            XCTAssertEqual(v.alpha, 1)
        }
        XCTAssertTrue(console.liteHost.isHidden)
        XCTAssertEqual(console.liteHost.alpha, 1)
    }

    @MainActor func testLiteAdvancedLiteInsideTheFadeLeavesTheLiteConsoleShown() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, console, window, clock) = scene(box)
        switchMode(.lite, model, console)
        at(1, clock, window)
        switchMode(.advanced, model, console)
        at(1.1, clock, window)
        switchMode(.lite, model, console)               // inside the second fade
        at(2, clock, window)
        XCTAssertFalse(console.liteHost.isHidden, "the Lite console must stay shown in Lite")
        XCTAssertEqual(console.liteHost.alpha, 1)
        XCTAssertTrue(console.deckA.isHidden && console.mixer.isHidden && console.deckB.isHidden)
    }
}
