import XCTest
import Dispatch
import CLyraWinUI
@testable import LyraWinUI

/// The Win32 loop must service DispatchQueue.main and the MainActor executor while a window is up.
final class MainQueueTests: XCTestCase {
    nonisolated(unsafe) static var ran = Set<String>()

    func testMainQueueAndMainActorTasksRunWhilePumping() {
        MainQueueTests.ran = []
        DispatchQueue.main.async { MainQueueTests.ran.insert("dispatch") }
        Task { @MainActor in MainQueueTests.ran.insert("mainactor") }
        let deadline = monotonicSeconds() + 5
        while MainQueueTests.ran.count < 2 && monotonicSeconds() < deadline {
            Application.shared.pump(timeoutMilliseconds: 10)
        }
        XCTAssertEqual(MainQueueTests.ran, ["dispatch", "mainactor"])
    }

    func testMainQueueWorkRunsWithAWindowUp() throws {
        // The test thread is the main thread; the window and the loop pumping below run on it.
        nonisolated(unsafe) var made: Window?
        MainActor.assumeIsolated {
            made = Window(graphics: Application.shared.graphics, title: "Main queue test", size: Size(320, 200))
            made?.show()
        }
        guard let window = made else {
            throw XCTSkip("no desktop available to create a window")
        }
        MainQueueTests.ran = []
        // Work enqueued from a background thread must wake the loop and run on the main thread.
        DispatchQueue.global().async {
            DispatchQueue.main.async { MainQueueTests.ran.insert("from-background-dispatch") }
            Task { @MainActor in MainQueueTests.ran.insert("from-background-task") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainQueueTests.ran.insert("asyncAfter") }
        let deadline = monotonicSeconds() + 5
        while MainQueueTests.ran.count < 3 && monotonicSeconds() < deadline {
            Application.shared.pump(timeoutMilliseconds: 20)
        }
        XCTAssertEqual(MainQueueTests.ran, ["from-background-dispatch", "from-background-task", "asyncAfter"])
        MainActor.assumeIsolated {
            XCTAssertGreaterThan(window.stats.frames, 0)      // and the window kept drawing meanwhile
        }
    }

    func testMainActorTaskThatAwaitsResumesOnMain() {
        nonisolated(unsafe) var order: [String] = []
        Task { @MainActor in
            order.append("start")
            try? await Task.sleep(nanoseconds: 20_000_000)
            order.append("resumed")
        }
        let deadline = monotonicSeconds() + 5
        while order.count < 2 && monotonicSeconds() < deadline { Application.shared.pump(timeoutMilliseconds: 10) }
        XCTAssertEqual(order, ["start", "resumed"])
    }
}

/// Native window behaviour that needs a real HWND.
final class NativeWindowTests: XCTestCase {
    @MainActor func testFramesPaceAndDeviceLossRecovery() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "Native test", size: Size(320, 200)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        let panel = Panel(frame: Rect(10, 10, 200, 100))
        window.rootView.addSubview(panel)
        window.continuousFrames = true
        var resets = 0
        window.onDeviceReset = { resets += 1 }
        window.show()
        var deadline = monotonicSeconds() + 3
        while window.stats.frames < 10 && monotonicSeconds() < deadline { Application.shared.pump(timeoutMilliseconds: 20) }
        XCTAssertGreaterThanOrEqual(window.stats.frames, 10)
        let epoch = Application.shared.graphics.epoch
        XCTAssertTrue(Application.shared.graphics.simulateDeviceLoss())
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(Application.shared.graphics.epoch, epoch + 1)
        let framesBefore = window.stats.frames
        deadline = monotonicSeconds() + 3
        while window.stats.frames < framesBefore + 10 && monotonicSeconds() < deadline { Application.shared.pump(timeoutMilliseconds: 20) }
        XCTAssertGreaterThanOrEqual(window.stats.frames, framesBefore + 10)    // still presenting after recreation
        window.continuousFrames = false
    }

    @MainActor func testIdleWindowDrawsNoFrames() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "Idle test", size: Size(200, 120)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        window.show()
        var deadline = monotonicSeconds() + 2
        while window.stats.frames < 1 && monotonicSeconds() < deadline { Application.shared.pump(timeoutMilliseconds: 20) }
        for _ in 0..<10 { Application.shared.pump(timeoutMilliseconds: 10) }      // let any pending paint settle
        let settled = window.stats.frames
        deadline = monotonicSeconds() + 0.5
        while monotonicSeconds() < deadline { Application.shared.pump(timeoutMilliseconds: 20) }
        XCTAssertEqual(window.stats.frames, settled)                                // nothing invalidated: no CPU redraw
    }

    @MainActor func testTextFieldRoundTripAndClipboard() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "Text test", size: Size(320, 120)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        let field = TextField(frame: Rect(10, 10, 200, 32), placeholder: "Search")
        window.rootView.addSubview(field)
        window.show()
        field.text = "héllo wörld ✓"
        XCTAssertEqual(field.text, "héllo wörld ✓")
        field.makeFirstResponder()
        for _ in 0..<5 { Application.shared.pump(timeoutMilliseconds: 10) }
        XCTAssertTrue(field.isFirstResponder)
        field.text = "changed"
        XCTAssertEqual(field.text, "changed")
        let probe = "lyra clipboard ✓ \(monotonicSeconds())"
        XCTAssertTrue(probe.withCString { lw_clipboard_set_text($0) } != 0)
        let got = lw_clipboard_get_text()
        XCTAssertNotNil(got)
        if let got { XCTAssertEqual(String(cString: got), probe); lw_free(got) }
    }
}
