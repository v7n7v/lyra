import XCTest
@testable import LyraWinUI

final class GeometryTests: XCTestCase {
    @MainActor func testRectBasics() async {
        let r = Rect(10, 20, 100, 50)
        XCTAssertEqual(r.maxX, 110)
        XCTAssertEqual(r.midY, 45)
        XCTAssertTrue(r.contains(Point(10, 20)))
        XCTAssertFalse(r.contains(Point(110, 20)))        // max edge is exclusive
        XCTAssertEqual(r.inset(Insets(top: 5, left: 10, bottom: 5, right: 10)), Rect(20, 25, 80, 40))
        XCTAssertEqual(r.intersection(Rect(50, 0, 100, 40)), Rect(50, 20, 60, 20))
        XCTAssertTrue(r.intersection(Rect(200, 200, 5, 5)).isEmpty)
        XCTAssertEqual(r.union(Rect(0, 0, 5, 5)), Rect(0, 0, 110, 70))
        XCTAssertEqual(r.centered(Size(20, 10)), Rect(50, 40, 20, 10))
    }

    @MainActor func testSlices() async {
        let r = Rect(0, 0, 100, 40)
        let (l, rest) = r.sliceLeft(30)
        XCTAssertEqual(l, Rect(0, 0, 30, 40))
        XCTAssertEqual(rest, Rect(30, 0, 70, 40))
        let (b, top) = r.sliceBottom(10)
        XCTAssertEqual(b, Rect(0, 30, 100, 10))
        XCTAssertEqual(top, Rect(0, 0, 100, 30))
        XCTAssertEqual(r.sliceLeft(500).0.width, 100)      // clamped
    }

    @MainActor func testColor() async {
        let c = Color(hex: 0x3B9CFF)
        XCTAssertEqual(c.rgbHex, 0x3B9CFF)
        XCTAssertEqual(c.withAlpha(0.5).a, 0.5)
        XCTAssertEqual(Color.black.mixed(with: .white, 0.5).r, 0.5, accuracy: 1e-9)
    }
}

final class HitTestTests: XCTestCase {
    @MainActor func testDeepestViewWins() async {
        let window = TestEnv.headlessWindow(400, 300)
        let outer = View(frame: Rect(50, 50, 200, 200))
        let inner = View(frame: Rect(20, 20, 100, 100))
        window.rootView.addSubview(outer)
        outer.addSubview(inner)
        XCTAssertTrue(window.rootView.hitTest(Point(100, 100)) === inner)       // inside inner (70..170)
        XCTAssertTrue(window.rootView.hitTest(Point(60, 60)) === outer)         // outer only
        XCTAssertTrue(window.rootView.hitTest(Point(10, 10)) === window.rootView)
        XCTAssertNil(window.rootView.hitTest(Point(500, 500)))
    }

    @MainActor func testLaterSiblingsAreOnTop() async {
        let window = TestEnv.headlessWindow(200, 200)
        let a = View(frame: Rect(0, 0, 100, 100)), b = View(frame: Rect(50, 50, 100, 100))
        window.rootView.addSubview(a); window.rootView.addSubview(b)
        XCTAssertTrue(window.rootView.hitTest(Point(75, 75)) === b)
        XCTAssertTrue(window.rootView.hitTest(Point(25, 25)) === a)
    }

    @MainActor func testHiddenAndTransparentViewsAreSkipped() async {
        let window = TestEnv.headlessWindow(200, 200)
        let below = View(frame: Rect(0, 0, 100, 100))
        let above = View(frame: Rect(0, 0, 100, 100))
        window.rootView.addSubview(below); window.rootView.addSubview(above)
        above.isHitTestable = false
        XCTAssertTrue(window.rootView.hitTest(Point(10, 10)) === below)
        below.isHidden = true
        XCTAssertTrue(window.rootView.hitTest(Point(10, 10)) === window.rootView)
    }

    @MainActor func testChildOutsideParentBoundsIsClipped() async {
        let window = TestEnv.headlessWindow(300, 300)
        let parent = View(frame: Rect(0, 0, 100, 100))
        let child = View(frame: Rect(80, 80, 100, 100))      // sticks out past the parent
        window.rootView.addSubview(parent); parent.addSubview(child)
        XCTAssertTrue(window.rootView.hitTest(Point(90, 90)) === child)
        XCTAssertFalse(window.rootView.hitTest(Point(150, 150)) === child)
    }

    @MainActor func testCoordinateConversion() async {
        let window = TestEnv.headlessWindow(400, 300)
        let a = View(frame: Rect(10, 20, 200, 200)), b = View(frame: Rect(30, 40, 50, 50))
        window.rootView.addSubview(a); a.addSubview(b)
        XCTAssertEqual(b.convertToWindow(Point(5, 5)), Point(45, 65))
        XCTAssertEqual(b.convertFromWindow(Point(45, 65)), Point(5, 5))
        XCTAssertEqual(b.convert(Point(0, 0), to: a), Point(30, 40))
    }

    @MainActor func testMouseCaptureAndHover() async {
        let window = TestEnv.headlessWindow(300, 200)
        final class Probe: View {
            var log: [String] = []
            override func mouseDown(_ e: MouseEvent) { log.append("down \(Int(e.location.x)),\(Int(e.location.y))") }
            override func mouseDragged(_ e: MouseEvent) { log.append("drag \(Int(e.location.x)),\(Int(e.location.y))") }
            override func mouseUp(_ e: MouseEvent) { log.append("up") }
            override func mouseEntered() { log.append("enter") }
            override func mouseExited() { log.append("exit") }
        }
        let p = Probe(frame: Rect(100, 50, 100, 100))
        window.rootView.addSubview(p)
        window.dispatchMouseMove(at: Point(120, 70))
        window.dispatchMouseDown(at: Point(120, 70))
        window.dispatchMouseMove(at: Point(290, 190))          // far outside: still delivered to the captured view
        window.dispatchMouseUp(at: Point(290, 190))
        XCTAssertEqual(p.log, ["enter", "down 20,20", "drag 190,140", "up", "exit"])
    }

    @MainActor func testFirstResponderAndTabCycling() async {
        let window = TestEnv.headlessWindow(300, 100)
        let a = Keycap(frame: Rect(0, 0, 80, 50), legend: "A"), b = Keycap(frame: Rect(100, 0, 80, 50), legend: "B")
        window.rootView.addSubview(a); window.rootView.addSubview(b)
        window.dispatchMouseDown(at: Point(10, 10)); window.dispatchMouseUp(at: Point(10, 10))
        XCTAssertTrue(window.firstResponder === a)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.tab))
        XCTAssertTrue(window.firstResponder === b)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.tab))
        XCTAssertTrue(window.firstResponder === a)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.tab, modifiers: .shift))
        XCTAssertTrue(window.firstResponder === b)
        b.removeFromSuperview()
        XCTAssertNil(window.firstResponder)
    }

    @MainActor func testScrollBubblesToHandlingAncestor() async {
        let window = TestEnv.headlessWindow(300, 300)
        final class Scroller: View {
            var got = 0.0
            override func scrollWheel(_ e: ScrollEvent) -> Bool { got += e.dy; return true }
        }
        let s = Scroller(frame: Rect(0, 0, 300, 300)), leaf = View(frame: Rect(10, 10, 50, 50))
        window.rootView.addSubview(s); s.addSubview(leaf)
        window.dispatchScroll(at: Point(20, 20), dx: 0, dy: -2)
        XCTAssertEqual(s.got, -2)
    }
}

final class LayoutTests: XCTestCase {
    @MainActor func testStackFlexAndFixed() async {
        let frames = StackView.computeFrames(axis: .horizontal, bounds: Rect(0, 0, 300, 40), insets: Insets(10), spacing: 10,
                                             crossAlignment: .fill,
                                             items: [(length: 50, flex: 0, cross: 20), (length: 0, flex: 1, cross: 20), (length: 0, flex: 2, cross: 20)])
        // inner width 280 - fixed 50 - spacing 20 = 210 leftover, split 1:2
        XCTAssertEqual(frames[0], Rect(10, 10, 50, 20))
        XCTAssertEqual(frames[1], Rect(70, 10, 70, 20))
        XCTAssertEqual(frames[2], Rect(150, 10, 140, 20))
    }

    @MainActor func testStackCrossAlignment() async {
        let f = StackView.computeFrames(axis: .vertical, bounds: Rect(0, 0, 100, 100), insets: .zero, spacing: 0, crossAlignment: .center,
                                        items: [(length: 30, flex: 0, cross: 40)])
        XCTAssertEqual(f[0], Rect(30, 0, 40, 30))
    }

    @MainActor func testStackViewLaysOutChildren() async {
        let window = TestEnv.headlessWindow(200, 100)
        let stack = StackView(axis: .vertical, spacing: 4, frame: Rect(0, 0, 200, 100))
        let a = View(), b = View()
        a.intrinsicSize = Size(0, 20); b.flex = 1
        stack.addSubview(a); stack.addSubview(b)
        window.rootView.addSubview(stack)
        window.rootView.layoutIfNeeded()
        XCTAssertEqual(a.frame, Rect(0, 0, 200, 20))
        XCTAssertEqual(b.frame, Rect(0, 24, 200, 76))
        stack.frame = Rect(0, 0, 200, 200)             // resizing triggers a new layout
        window.rootView.layoutIfNeeded()
        XCTAssertEqual(b.frame.height, 176)
    }

    @MainActor func testHiddenChildrenTakeNoSpace() async {
        let window = TestEnv.headlessWindow(100, 100)
        let stack = StackView(axis: .horizontal, spacing: 10, frame: Rect(0, 0, 100, 20))
        let a = View(), b = View(), c = View()
        a.intrinsicSize = Size(20, 0); b.intrinsicSize = Size(20, 0); c.intrinsicSize = Size(20, 0)
        b.isHidden = true
        [a, b, c].forEach { stack.addSubview($0) }
        window.rootView.addSubview(stack)
        window.rootView.layoutIfNeeded()
        XCTAssertEqual(c.frame.x, 30)
    }
}

final class FillsSuperviewTests: XCTestCase {
    @MainActor func testFillingViewFollowsItsSuperviewAndOthersKeepTheirFrame() async {
        let window = TestEnv.headlessWindow(800, 600)
        let filler = View()
        filler.fillsSuperview = true
        let fixed = View(frame: Rect(10, 10, 50, 50))
        window.rootView.addSubview(filler)
        window.rootView.addSubview(fixed)
        XCTAssertEqual(filler.frame, Rect(0, 0, 800, 600), "sized when added")

        window.setHeadlessSize(Size(1920, 1080))       // maximize
        XCTAssertEqual(filler.frame, Rect(0, 0, 1920, 1080))
        window.setHeadlessSize(Size(800, 600))         // restore
        XCTAssertEqual(filler.frame, Rect(0, 0, 800, 600))
        window.setHeadlessSize(Size(640, 700))         // drag-resize
        XCTAssertEqual(filler.frame, Rect(0, 0, 640, 700))
        XCTAssertEqual(fixed.frame, Rect(10, 10, 50, 50), "views that don't opt in keep their frame")

        // Nested: a filler inside a filler follows the window too, and turning it on later snaps it to the parent.
        let inner = View(frame: Rect(5, 5, 20, 20))
        filler.addSubview(inner)
        inner.fillsSuperview = true
        XCTAssertEqual(inner.frame, Rect(0, 0, 640, 700))
        window.setHeadlessSize(Size(1000, 500))
        XCTAssertEqual(inner.frame, Rect(0, 0, 1000, 500))
    }
}
