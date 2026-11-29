import XCTest
@testable import LyraWinUI

final class FaderMathTests: XCTestCase {
    @MainActor func testNormalizeAndBack() async {
        XCTAssertEqual(FaderMath.normalized(5, min: 0, max: 10), 0.5)
        XCTAssertEqual(FaderMath.normalized(-3, min: 0, max: 10), 0)              // clamped
        XCTAssertEqual(FaderMath.normalized(99, min: 0, max: 10), 1)
        XCTAssertEqual(FaderMath.value(fromNormalized: 0.25, min: -12, max: 12), -6, accuracy: 1e-12)
        XCTAssertEqual(FaderMath.normalized(1, min: 1, max: 1), 0)                // degenerate range
    }

    @MainActor func testCapCentreVerticalAndHorizontal() async {
        // 200 long track, 30 long cap: cap centre travels 15...185. Vertical: max at the top.
        XCTAssertEqual(FaderMath.capCentre(normalized: 1, trackStart: 0, trackLength: 200, capLength: 30, inverted: false), 15)
        XCTAssertEqual(FaderMath.capCentre(normalized: 0, trackStart: 0, trackLength: 200, capLength: 30, inverted: false), 185)
        XCTAssertEqual(FaderMath.capCentre(normalized: 0, trackStart: 0, trackLength: 200, capLength: 30, inverted: true), 15)
        XCTAssertEqual(FaderMath.capCentre(normalized: 0.5, trackStart: 10, trackLength: 200, capLength: 30, inverted: true), 110)
        for n in stride(from: 0.0, through: 1.0, by: 0.125) {
            let pos = FaderMath.capCentre(normalized: n, trackStart: 4, trackLength: 180, capLength: 26, inverted: false)
            XCTAssertEqual(FaderMath.normalized(forCapCentre: pos, trackStart: 4, trackLength: 180, capLength: 26, inverted: false), n, accuracy: 1e-12)
        }
        // Positions beyond the ends clamp.
        XCTAssertEqual(FaderMath.normalized(forCapCentre: -50, trackStart: 0, trackLength: 200, capLength: 30, inverted: false), 1)
        XCTAssertEqual(FaderMath.normalized(forCapCentre: 999, trackStart: 0, trackLength: 200, capLength: 30, inverted: false), 0)
    }

    @MainActor func testQuantizeAndFine() async {
        XCTAssertEqual(FaderMath.quantize(0.37, step: 0.25, min: 0), 0.25)
        XCTAssertEqual(FaderMath.quantize(0.38, step: 0.25, min: 0), 0.5)
        XCTAssertEqual(FaderMath.quantize(0.37, step: 0, min: 0), 0.37)
        XCTAssertEqual(FaderMath.fineDelta(50, travel: 100, fine: false), 0.5)
        XCTAssertEqual(FaderMath.fineDelta(50, travel: 100, fine: true), 0.05, accuracy: 1e-12)
    }
}

final class FaderBehaviourTests: XCTestCase {
    @MainActor private func makeFader(_ window: Window, value: Double = 0.5) -> Fader {
        let f = Fader(frame: Rect(20, 20, 84, 250), orientation: .vertical, value: value, defaultValue: 0.75)
        window.rootView.addSubview(f)
        return f
    }

    @MainActor func testDragCapFollowsPointerWithGrabOffset() async {
        let window = TestEnv.headlessWindow(200, 300)
        let f = makeFader(window)
        var changes: [Double] = []
        f.onChange = { changes.append($0) }
        let cap = f.capRect
        let grab = Point(f.frame.x + cap.midX, f.frame.y + cap.midY + 6)     // 6 below the cap centre
        window.dispatchMouseDown(at: grab)
        window.dispatchMouseMove(at: Point(grab.x, grab.y - 50))             // up 50: value increases
        let travel = 250.0 - Fader.capLong
        XCTAssertEqual(f.value, 0.5 + 50 / travel, accuracy: 1e-9)
        window.dispatchMouseUp(at: Point(grab.x, grab.y - 50))
        XCTAssertFalse(changes.isEmpty)
        // Dragging past the end clamps.
        window.dispatchMouseDown(at: Point(f.frame.x + f.capRect.midX, f.frame.y + f.capRect.midY))
        window.dispatchMouseMove(at: Point(grab.x, -500))
        XCTAssertEqual(f.value, 1)
        window.dispatchMouseUp(at: Point(grab.x, -500))
    }

    @MainActor func testShiftDragIsTenTimesFiner() async {
        let window = TestEnv.headlessWindow(200, 300)
        let f = makeFader(window)
        let cap = f.capRect
        let p = Point(f.frame.x + cap.midX, f.frame.y + cap.midY)
        window.dispatchMouseDown(at: p)
        window.dispatchMouseMove(at: Point(p.x, p.y - 22), modifiers: .shift)
        let travel = 250.0 - Fader.capLong
        XCTAssertEqual(f.value, 0.5 + 0.1 * 22 / travel, accuracy: 1e-9)
        window.dispatchMouseUp(at: Point(p.x, p.y - 22))
    }

    @MainActor func testDoubleClickResetsToDefault() async {
        let window = TestEnv.headlessWindow(200, 300)
        let f = makeFader(window, value: 0.1)
        var last = -1.0
        f.onChange = { last = $0 }
        let p = Point(f.frame.x + 42, f.frame.y + 100)
        window.dispatchMouseDown(at: p, clicks: 2)
        XCTAssertEqual(f.value, 0.75)
        XCTAssertEqual(last, 0.75)
        window.dispatchMouseUp(at: p)
    }

    @MainActor func testClickOnTrackJumps() async {
        let window = TestEnv.headlessWindow(200, 300)
        let f = makeFader(window, value: 0.0)
        let target = FaderMath.capCentre(normalized: 0.8, trackStart: 0, trackLength: 250, capLength: Fader.capLong, inverted: false)
        window.dispatchMouseDown(at: Point(f.frame.x + f.bounds.midX + 30, f.frame.y + target))
        XCTAssertEqual(f.value, 0.8, accuracy: 1e-9)
        window.dispatchMouseUp(at: Point(f.frame.x + 70, f.frame.y + target))
    }

    @MainActor func testHorizontalFaderMinimumOnTheLeft() async {
        let window = TestEnv.headlessWindow(400, 120)
        let f = Fader(frame: Rect(20, 10, 340, 84), orientation: .horizontal, value: 0, defaultValue: 0.5)
        window.rootView.addSubview(f)
        XCTAssertLessThan(f.capRect.midX, f.bounds.midX)
        f.value = 1
        XCTAssertGreaterThan(f.capRect.midX, f.bounds.midX)
        f.value = 0.5
        XCTAssertEqual(f.capRect.midX, f.bounds.midX, accuracy: 1e-9)
    }

    @MainActor func testWheelAndKeys() async {
        let window = TestEnv.headlessWindow(200, 300)
        let f = makeFader(window, value: 0.5)
        window.dispatchScroll(at: Point(60, 100), dx: 0, dy: 1)
        XCTAssertGreaterThan(f.value, 0.5)
        f.makeFirstResponder()
        let before = f.value
        window.dispatchKeyDown(KeyEvent(keyCode: Key.down))
        XCTAssertLessThan(f.value, before)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.home))
        XCTAssertEqual(f.value, 0)
    }
}

final class KnobTests: XCTestCase {
    @MainActor func testAngles() async {
        XCTAssertEqual(KnobMath.angle(forNormalized: 0), Double.pi * 0.75, accuracy: 1e-12)
        XCTAssertEqual(KnobMath.angle(forNormalized: 1), Double.pi * 2.25, accuracy: 1e-12)
        XCTAssertEqual(KnobMath.angle(forNormalized: 0.5), Double.pi * 1.5, accuracy: 1e-12)   // straight up
    }

    @MainActor func testDragMath() async {
        XCTAssertEqual(KnobMath.normalized(after: 90, from: 0.25, pixelsForFullRange: 180, fine: false), 0.75, accuracy: 1e-12)
        XCTAssertEqual(KnobMath.normalized(after: 90, from: 0.25, pixelsForFullRange: 180, fine: true), 0.30, accuracy: 1e-12)
        XCTAssertEqual(KnobMath.normalized(after: 1000, from: 0.25, pixelsForFullRange: 180, fine: false), 1)
        XCTAssertEqual(KnobMath.normalized(after: -1000, from: 0.25, pixelsForFullRange: 180, fine: false), 0)
    }

    @MainActor func testBipolarDetent() async {
        XCTAssertEqual(KnobMath.detent(0.51), 0.5)
        XCTAssertEqual(KnobMath.detent(0.49), 0.5)
        XCTAssertEqual(KnobMath.detent(0.53), 0.53)
        XCTAssertEqual(KnobMath.detent(0.2), 0.2)
    }

    @MainActor func testBipolarKnobSticksAtCentreWhileDraggingThrough() async {
        let window = TestEnv.headlessWindow(200, 200)
        let k = Knob(frame: Rect(20, 20, 64, 64), value: 0.3, bipolar: true)
        window.rootView.addSubview(k)
        var seen: [Double] = []
        k.onChange = { seen.append($0) }
        let start = Point(50, 80)
        window.dispatchMouseDown(at: start)
        // Drag up in 1px steps across the centre: 0.3 -> 0.7 needs 72px at 180px/range.
        for i in 1...72 { window.dispatchMouseMove(at: Point(start.x, start.y - Double(i))) }
        window.dispatchMouseUp(at: Point(start.x, start.y - 72))
        XCTAssertTrue(seen.contains(0.5))                          // landed exactly on the detent
        XCTAssertEqual(seen.filter { $0 == 0.5 }.count, 1)         // and reported it once while sticking
        XCTAssertEqual(k.value, 0.7, accuracy: 1e-9)
    }

    @MainActor func testDoubleClickResetsToCentreForBipolar() async {
        let window = TestEnv.headlessWindow(200, 200)
        let k = Knob(frame: Rect(20, 20, 64, 64), value: 0.9, bipolar: true)
        window.rootView.addSubview(k)
        window.dispatchMouseDown(at: Point(50, 50), clicks: 2)
        XCTAssertEqual(k.value, 0.5)
        window.dispatchMouseUp(at: Point(50, 50))
    }

    @MainActor func testShiftFineDoesNotJumpWhenToggled() async {
        let window = TestEnv.headlessWindow(200, 200)
        let k = Knob(frame: Rect(20, 20, 64, 64), value: 0.2)
        window.rootView.addSubview(k)
        window.dispatchMouseDown(at: Point(50, 80))
        window.dispatchMouseMove(at: Point(50, 50))               // 30px up = +0.1667
        let a = k.value
        window.dispatchMouseMove(at: Point(50, 50), modifiers: .shift)   // no movement: no change
        XCTAssertEqual(k.value, a, accuracy: 1e-12)
        window.dispatchMouseMove(at: Point(50, 40), modifiers: .shift)   // 10px fine = +0.00556
        XCTAssertEqual(k.value, a + 10.0 / 180.0 * 0.1, accuracy: 1e-9)
        window.dispatchMouseUp(at: Point(50, 40))
    }
}

final class MeterTests: XCTestCase {
    @MainActor func testPeakHoldHoldsThenFalls() async {
        var p = PeakHold(holdSeconds: 1.0, fallPerSecond: 0.5)
        p.update(level: 0.8, dt: 0.016)
        XCTAssertEqual(p.peak, 0.8)
        p.update(level: 0.2, dt: 0.5)                     // still holding
        XCTAssertEqual(p.peak, 0.8)
        p.update(level: 0.2, dt: 0.6)                     // hold expires this step (0.5+0.6 > 1)
        XCTAssertEqual(p.peak, 0.8)
        p.update(level: 0.2, dt: 0.4)                     // now falling: 0.5/s * 0.4 = 0.2
        XCTAssertEqual(p.peak, 0.6, accuracy: 1e-12)
        p.update(level: 0.7, dt: 0.016)                   // new peak resets the hold
        XCTAssertEqual(p.peak, 0.7)
        XCTAssertEqual(p.holdRemaining, 1.0)
        for _ in 0..<100 { p.update(level: 0.1, dt: 0.1) }
        XCTAssertEqual(p.peak, 0.1, accuracy: 1e-12)      // never falls below the live level
    }

    @MainActor func testLitSegments() async {
        XCTAssertEqual(LevelMeter.litSegments(level: 0, count: 20), 0)
        XCTAssertEqual(LevelMeter.litSegments(level: 0.5, count: 20), 10)
        XCTAssertEqual(LevelMeter.litSegments(level: 1, count: 20), 20)
        XCTAssertEqual(LevelMeter.litSegments(level: 7, count: 20), 20)
        XCTAssertEqual(LevelMeter.litSegments(level: -1, count: 20), 0)
    }
}

final class ListMathTests: XCTestCase {
    @MainActor func testVisibleRange() async {
        XCTAssertEqual(ListMath.visibleRange(offset: 0, viewport: 100, rowHeight: 30, count: 1000), 0..<4)
        XCTAssertEqual(ListMath.visibleRange(offset: 45, viewport: 100, rowHeight: 30, count: 1000), 1..<5)
        XCTAssertEqual(ListMath.visibleRange(offset: 0, viewport: 100, rowHeight: 30, count: 2), 0..<2)
        XCTAssertEqual(ListMath.visibleRange(offset: 0, viewport: 100, rowHeight: 30, count: 0), 0..<0)
        XCTAssertEqual(ListMath.visibleRange(offset: 29_999_000, viewport: 90, rowHeight: 30, count: 1_000_000).count, 4)
    }

    @MainActor func testThumbAndReveal() async {
        XCTAssertNil(ListMath.thumb(offset: 0, count: 3, rowHeight: 30, viewport: 100, trackLength: 100))
        let t = ListMath.thumb(offset: 0, count: 1000, rowHeight: 30, viewport: 300, trackLength: 300)!
        XCTAssertEqual(t.start, 0)
        XCTAssertEqual(t.length, 24, accuracy: 1e-9)                      // proportional length 3 is raised to the minimum thumb
        let end = ListMath.thumb(offset: 1000 * 30 - 300, count: 1000, rowHeight: 30, viewport: 300, trackLength: 300)!
        XCTAssertEqual(end.start + end.length, 300, accuracy: 1e-9)
        XCTAssertEqual(ListMath.offset(toReveal: 10, current: 0, viewport: 100, rowHeight: 30), 230)
        XCTAssertEqual(ListMath.offset(toReveal: 0, current: 90, viewport: 100, rowHeight: 30), 0)
        XCTAssertEqual(ListMath.offset(toReveal: 3, current: 60, viewport: 100, rowHeight: 30), 60)
    }

    @MainActor func testVirtualisedListOnlyDrawsVisibleRows() async {
        let window = TestEnv.headlessWindow(300, 300)
        let list = ScrollList(frame: Rect(0, 0, 300, 300), rowCount: 1_000_000, rowHeight: 30)
        var drawn = 0
        list.drawRow = { _, _, _, _, _ in drawn += 1 }
        window.rootView.addSubview(list)
        _ = window.pixels()
        XCTAssertEqual(drawn, 10)
        list.setScrollOffset(30 * 500_000 + 12)
        drawn = 0
        _ = window.pixels()
        XCTAssertLessThanOrEqual(drawn, 11)
        XCTAssertEqual(list.lastDrawnRows.lowerBound, 500_000)
    }

    @MainActor func testListSelectionAndKeyboard() async {
        let window = TestEnv.headlessWindow(300, 300)
        let list = ScrollList(frame: Rect(0, 0, 300, 300), rowCount: 100, rowHeight: 30)
        window.rootView.addSubview(list)
        var selected: [Int] = []
        list.onSelect = { selected.append($0) }
        window.dispatchMouseDown(at: Point(50, 95)); window.dispatchMouseUp(at: Point(50, 95))
        XCTAssertEqual(list.selectedIndex, 3)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.down))
        XCTAssertEqual(list.selectedIndex, 4)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.end))
        XCTAssertEqual(list.selectedIndex, 99)
        XCTAssertEqual(list.scrollOffset, list.maxOffset, accuracy: 1e-9)      // scrolled to reveal
        XCTAssertEqual(selected, [3, 4, 99])
    }
}

final class KeycapBehaviourTests: XCTestCase {
    @MainActor func testMomentaryPressRelease() async {
        let window = TestEnv.headlessWindow(200, 100)
        let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "Drop", mode: .momentary)
        window.rootView.addSubview(k)
        var log: [String] = []
        k.onPress = { log.append("press") }
        k.onRelease = { log.append("release") }
        window.dispatchMouseDown(at: Point(50, 30))
        XCTAssertEqual(k.visualState, .pressed)
        window.dispatchMouseUp(at: Point(50, 30))
        XCTAssertEqual(k.visualState, .rest)
        XCTAssertEqual(log, ["press", "release"])
    }

    @MainActor func testLatchingToggles() async {
        let window = TestEnv.headlessWindow(200, 100)
        let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "AI DJ", mode: .latching)
        window.rootView.addSubview(k)
        var states: [Bool] = []
        k.onChange = { states.append($0) }
        for _ in 0..<2 { window.dispatchMouseDown(at: Point(50, 30)); window.dispatchMouseUp(at: Point(50, 30)) }
        XCTAssertEqual(states, [true, false])
        window.dispatchMouseDown(at: Point(50, 30)); window.dispatchMouseUp(at: Point(50, 30))
        XCTAssertEqual(k.visualState, .latched)
    }

    @MainActor func testReleasingOutsideDoesNotLatch() async {
        let window = TestEnv.headlessWindow(300, 200)
        let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "X", mode: .latching)
        window.rootView.addSubview(k)
        window.dispatchMouseDown(at: Point(50, 30))
        window.dispatchMouseMove(at: Point(250, 180))
        XCTAssertEqual(k.visualState, .rest)                      // pointer left: key pops back up
        window.dispatchMouseUp(at: Point(250, 180))
        XCTAssertFalse(k.isOn)
    }

    @MainActor func testKeyboardSpace() async {
        let window = TestEnv.headlessWindow(200, 100)
        let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "X", mode: .latching)
        window.rootView.addSubview(k)
        k.makeFirstResponder()
        window.dispatchKeyDown(KeyEvent(keyCode: Key.space))
        window.dispatchKeyUp(KeyEvent(keyCode: Key.space))
        XCTAssertTrue(k.isOn)
    }
}
