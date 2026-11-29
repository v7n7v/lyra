import XCTest
import Dispatch
import CLyraWinUI
#if os(Windows)
import WinSDK
#endif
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

    /// Autopilot and the AI DJ schedule Foundation `Timer`s on RunLoop.main (mode .common). The Win32 loop has to
    /// service that run loop, and sleep no longer than the next timer, so they fire on time without busy-waiting.
    func testRunLoopMainTimersFireOnTimeWhileAWindowIsUp() throws {
        nonisolated(unsafe) var made: Window?
        MainActor.assumeIsolated {
            made = Window(graphics: Application.shared.graphics, title: "Timer test", size: Size(320, 200))
            made?.show()
        }
        guard made != nil else { throw XCTSkip("no desktop available to create a window") }
        nonisolated(unsafe) var fires: [Double] = []
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in fires.append(monotonicSeconds()) }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let start = monotonicSeconds()
        let cpu0 = processCPUSeconds()
        var pumps = 0
        // A long pump timeout: only the timer bound can wake the loop on time.
        while monotonicSeconds() - start < 1.05 { Application.shared.pump(timeoutMilliseconds: 2000); pumps += 1 }
        let cpu = processCPUSeconds() - cpu0
        XCTAssertGreaterThanOrEqual(fires.count, 9, "a 10 Hz main-run-loop timer fired \(fires.count) times in a second")
        XCTAssertLessThanOrEqual(fires.count, 11)
        let gaps = zip(fires.dropFirst(), fires).map { $0 - $1 }
        XCTAssertLessThan(gaps.max() ?? 0, 0.2, "no timer was held back by a long wait")
        XCTAssertLessThan(pumps, 200, "the loop slept between timers instead of spinning (\(pumps) iterations)")
        XCTAssertLessThan(cpu, 0.5, "and used little CPU while waiting")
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
    @MainActor func testOLEDropTargetDeliversFilesAndText() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "Drop test", size: Size(320, 200)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        window.show()
        window.enableDrop()
        XCTAssertTrue(window.isDropEnabled)
        var got: [(Point, DropPayload)] = []
        var overs: [Point?] = []
        window.onDrop = { p, payload in got.append((p, payload)) }
        window.onDragOver = { overs.append($0) }
        XCTAssertTrue(window.simulateDrop(.files(["C:\\Music\\one.mp3", "C:\\Music\\two song.wav"]), at: Point(100, 60)))
        XCTAssertTrue(window.simulateDrop(.text("lyra-track:abc"), at: Point(10, 20)))
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got[0].1, .files(["C:\\Music\\one.mp3", "C:\\Music\\two song.wav"]))
        XCTAssertEqual(got[0].0.x, 100, accuracy: 1)
        XCTAssertEqual(got[0].0.y, 60, accuracy: 1)
        XCTAssertEqual(got[1].1, .text("lyra-track:abc"))
        XCTAssertFalse(overs.isEmpty, "a hover was reported before the drop")
        XCTAssertNil(overs.last ?? nil, "the highlight is cleared by the drop")
    }

    /// Logoff / shutdown: the window never vetoes the query, and WM_ENDSESSION reaches the host synchronously (it saves and
    /// shuts the model down inside that message, before Windows ends the process).
    @MainActor func testEndSessionIsDeliveredSynchronouslyAndNeverVetoed() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "End session test", size: Size(320, 200)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        window.show()
        var ended = 0
        window.onEndSession = { ended += 1 }
        let raw = try XCTUnwrap(window.nativeHandle)
        let hwnd = raw.assumingMemoryBound(to: HWND__.self)
        XCTAssertEqual(SendMessageW(hwnd, UINT(WM_QUERYENDSESSION), 0, 0), 1, "a logoff is never vetoed")
        XCTAssertEqual(ended, 0, "the query alone is not the end")
        _ = SendMessageW(hwnd, UINT(WM_ENDSESSION), 0, 0)     // the session end was cancelled by someone else
        XCTAssertEqual(ended, 0)
        _ = SendMessageW(hwnd, UINT(WM_ENDSESSION), 1, 0)     // it is ending: handled before SendMessage returns
        XCTAssertEqual(ended, 1)
    }

    @MainActor func testMinimumSizeIsEnforcedByTheWindow() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "Min size test", size: Size(900, 700)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        window.setMinimumSize(Size(640, 480))
        window.show()
        // Ask for something smaller than the minimum; the window manager clamps through WM_GETMINMAXINFO.
        let raw = try XCTUnwrap(window.nativeHandle)
        let hwnd = raw.assumingMemoryBound(to: HWND__.self)
        XCTAssertTrue(SetWindowPos(hwnd, nil, 0, 0, 200, 150, UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)))
        for _ in 0..<10 { Application.shared.pump(timeoutMilliseconds: 10) }
        XCTAssertGreaterThanOrEqual(window.size.width, 640 - 1)
        XCTAssertGreaterThanOrEqual(window.size.height, 480 - 1)
    }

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

    /// A press that moves focus into the native EDIT popup never sees its release (the popup sits over the field and
    /// gets it). Mouse routing must be clean afterwards: hover keeps working and the next drag on a fader gets capture.
    @MainActor func testMouseRoutingIsCleanAfterClickingATextField() async throws {
        guard let window = Window(graphics: Application.shared.graphics, title: "Text field mouse test", size: Size(340, 300)) else {
            throw XCTSkip("no desktop available to create a window")
        }
        final class HoverProbe: View {
            var entered = 0
            override func mouseEntered() { entered += 1 }
        }
        let field = TextField(frame: Rect(10, 10, 200, 32), placeholder: "Search")
        let probe = HoverProbe(frame: Rect(10, 60, 100, 30))
        let fader = Fader(frame: Rect(230, 10, 84, 250), orientation: .vertical, value: 0.5, defaultValue: 0.75)
        window.rootView.addSubview(field)
        window.rootView.addSubview(probe)
        window.rootView.addSubview(fader)
        window.show()
        for _ in 0..<5 { Application.shared.pump(timeoutMilliseconds: 10) }
        let raw = try XCTUnwrap(window.nativeHandle)
        let hwnd = raw.assumingMemoryBound(to: HWND__.self)
        func lparam(_ p: Point) -> LPARAM { LPARAM((Int((p.y * window.scale).rounded()) << 16) | (Int((p.x * window.scale).rounded()) & 0xFFFF)) }
        func send(_ m: Int32, _ p: Point, _ w: WPARAM = 0) { _ = SendMessageW(hwnd, UINT(m), w, lparam(p)) }
        func settle() { for _ in 0..<3 { Application.shared.pump(timeoutMilliseconds: 5) } }

        // Press in the field; its release goes to the EDIT popup, so it is deliberately not sent here.
        send(WM_LBUTTONDOWN, Point(60, 26), WPARAM(MK_LBUTTON))
        settle()
        guard field.isFirstResponder, GetFocus() != hwnd else { throw XCTSkip("native EDIT could not take focus on this desktop") }
        XCTAssertFalse(window.hasMouseTarget, "the field's press is forgotten once focus moved into the EDIT")

        // Hover still works.
        send(WM_MOUSEMOVE, Point(40, 70))
        XCTAssertEqual(probe.entered, 1, "hover is not stuck on the field")

        // The next press-and-drag on a fader gets the pointer and moves it.
        let cap = fader.capRect
        let grab = Point(fader.frame.x + cap.midX, fader.frame.y + cap.midY)
        let before = fader.value
        send(WM_LBUTTONDOWN, grab, WPARAM(MK_LBUTTON))
        XCTAssertEqual(GetCapture(), hwnd, "the drag holds mouse capture")
        send(WM_MOUSEMOVE, Point(grab.x, grab.y - 40), WPARAM(MK_LBUTTON))
        send(WM_MOUSEMOVE, Point(grab.x, grab.y - 80), WPARAM(MK_LBUTTON))
        send(WM_LBUTTONUP, Point(grab.x, grab.y - 80))
        XCTAssertGreaterThan(fader.value, before + 0.1, "the fader followed the drag")
        XCTAssertFalse(window.hasMouseTarget)
        XCTAssertNotEqual(GetCapture(), hwnd, "capture is released with the button")
        XCTAssertFalse(field.isFirstResponder, "pressing the fader took keyboard focus back from the field")
    }
}
