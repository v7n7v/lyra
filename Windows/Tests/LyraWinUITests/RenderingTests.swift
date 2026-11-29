import XCTest
@testable import LyraWinUI

final class CachedLayerTests: XCTestCase {
    @MainActor func testCacheStateLogic() async {
        var s = CacheState()
        XCTAssertTrue(s.needsRender(epoch: 1, scale: 1, size: Size(10, 10), bitmapValid: true))      // starts dirty
        s.didRender(epoch: 1, scale: 1, size: Size(10, 10))
        XCTAssertFalse(s.needsRender(epoch: 1, scale: 1, size: Size(10, 10), bitmapValid: true))
        XCTAssertTrue(s.needsRender(epoch: 2, scale: 1, size: Size(10, 10), bitmapValid: true))      // device recreated
        XCTAssertTrue(s.needsRender(epoch: 1, scale: 1.25, size: Size(10, 10), bitmapValid: true))   // DPI changed
        XCTAssertTrue(s.needsRender(epoch: 1, scale: 1, size: Size(10, 12), bitmapValid: true))      // resized
        XCTAssertTrue(s.needsRender(epoch: 1, scale: 1, size: Size(10, 10), bitmapValid: false))     // bitmap lost
        s.invalidate()
        XCTAssertTrue(s.needsRender(epoch: 1, scale: 1, size: Size(10, 10), bitmapValid: true))
        XCTAssertEqual(s.renderCount, 1)
    }

    @MainActor func testRendersOnceUntilInvalidated() async {
        let g = TestEnv.graphics
        var draws = 0
        let layer = CachedLayer(size: Size(40, 40)) { c, size in
            draws += 1
            c.fillRect(Rect(0, 0, size.width, size.height), Color(1, 0, 0))
        }
        XCTAssertTrue(layer.prepare(graphics: g, scale: 1))
        for _ in 0..<50 { XCTAssertFalse(layer.prepare(graphics: g, scale: 1)) }   // steady state: no GPU work
        XCTAssertEqual(draws, 1)
        layer.invalidate()
        XCTAssertTrue(layer.prepare(graphics: g, scale: 1))
        XCTAssertEqual(draws, 2)
        layer.size = Size(60, 40)                                                    // resize invalidates
        XCTAssertTrue(layer.prepare(graphics: g, scale: 1))
        layer.size = Size(60, 40)                                                    // same size: no-op
        XCTAssertFalse(layer.prepare(graphics: g, scale: 1))
        XCTAssertTrue(layer.prepare(graphics: g, scale: 1.5))                        // scale change re-renders
        XCTAssertEqual(layer.bitmapForTesting?.pixelSize.width, 90)
        XCTAssertEqual(draws, 4)
    }

    @MainActor func testRendersTheContentIntoTheBitmap() async {
        let g = TestEnv.graphics
        let layer = CachedLayer(size: Size(20, 20)) { c, _ in c.fillRect(Rect(0, 0, 10, 20), Color(0, 1, 0)) }
        layer.prepare(graphics: g, scale: 1)
        let px = PixelBuffer(width: 20, height: 20, data: layer.bitmapForTesting!.readPixels()!)
        XCTAssertEqual(px.at(5, 10).g, 255)
        XCTAssertEqual(px.at(5, 10).r, 0)
        XCTAssertEqual(px.at(15, 10).a, 0)           // transparent where nothing was drawn
    }

    @MainActor func testDeviceLossRecreatesLayers() async {
        let g = TestEnv.graphics
        var draws = 0
        let layer = CachedLayer(size: Size(30, 30)) { c, _ in draws += 1; c.fillRect(Rect(0, 0, 30, 30), Color(0, 0, 1)) }
        layer.prepare(graphics: g, scale: 1)
        let epoch = g.epoch
        XCTAssertTrue(g.simulateDeviceLoss())
        XCTAssertEqual(g.epoch, epoch + 1)
        XCTAssertFalse(layer.bitmapForTesting?.isValid ?? true)           // old bitmap died with the device
        XCTAssertTrue(layer.prepare(graphics: g, scale: 1))                // and is rebuilt on the next prepare
        XCTAssertEqual(draws, 2)
        let px = PixelBuffer(width: 30, height: 30, data: layer.bitmapForTesting!.readPixels()!)
        XCTAssertEqual(px.at(10, 10).b, 255)
        XCTAssertFalse(layer.prepare(graphics: g, scale: 1))
    }

    @MainActor func testGradientsAndTextSurviveDeviceLoss() async {
        let g = TestEnv.graphics
        let grad = Gradient(Color(1, 0, 0), Color(0, 0, 1))
        let bmp = GPUBitmap(graphics: g, size: Size(50, 10), scale: 1)!
        bmp.render { c in c.fillRect(Rect(0, 0, 50, 10), .linear(grad, from: Point(0, 0), to: Point(50, 0))) }
        g.simulateDeviceLoss()
        let bmp2 = GPUBitmap(graphics: g, size: Size(50, 10), scale: 1)!
        bmp2.render { c in
            c.fillRect(Rect(0, 0, 50, 10), .linear(grad, from: Point(0, 0), to: Point(50, 0)))
            c.text("Hi", at: Point(0, 0), style: Theme.text(12), color: .white)
        }
        let px = PixelBuffer(width: 50, height: 10, data: bmp2.readPixels()!)
        XCTAssertGreaterThan(px.at(45, 8).b, 200)                           // gradient reached blue at the right edge
    }
}

final class StaticSnapshotTests: XCTestCase {
    final class Counter: View {
        var draws = 0
        override func draw(_ canvas: Canvas) { draws += 1 }
    }

    @MainActor func testStaticViewsRenderOnlyWhenInvalidatedAndDynamicOnesNeverInvalidate() async {
        let window = TestEnv.headlessWindow(200, 100)
        let staticView = Counter(frame: Rect(0, 0, 50, 50))
        let dynamicView = Counter(frame: Rect(60, 0, 50, 50))
        dynamicView.isDynamic = true
        window.rootView.addSubview(staticView); window.rootView.addSubview(dynamicView)
        window.renderFrame()
        let base = window.staticRenderCount
        XCTAssertEqual(base, 1)
        for _ in 0..<20 { window.renderFrame() }
        XCTAssertEqual(window.staticRenderCount, base)                       // idle: snapshot reused
        dynamicView.setNeedsDisplay()
        window.renderFrame()
        XCTAssertEqual(window.staticRenderCount, base)                       // dynamic change: no snapshot work
        staticView.setNeedsDisplay()
        window.renderFrame()
        XCTAssertEqual(window.staticRenderCount, base + 1)                   // static change: re-rendered once
        XCTAssertEqual(staticView.draws, 2)                                  // initial + one re-render
    }

    /// A retained view's change repaints only its region of the snapshot, and the result is exactly a full render.
    final class Swatch: View {
        var color = Color(1, 0, 0) { didSet { setNeedsDisplay() } }
        override func draw(_ canvas: Canvas) { canvas.fillRect(bounds, color) }
    }
    final class Backdrop: View {
        override func draw(_ canvas: Canvas) {
            let g = Gradient(Color(0.1, 0.2, 0.4), Color(0.8, 0.7, 0.1))
            canvas.fillRect(bounds, .linear(g, from: Point(0, 0), to: Point(bounds.width, bounds.height)))
        }
    }

    @MainActor func testRetainedViewsRepaintOnlyTheirRegionAndMatchAFullRender() async {
        let window = TestEnv.headlessWindow(200, 120)
        window.rootView.addSubview(Backdrop(frame: Rect(0, 0, 200, 120)))
        let swatch = Swatch(frame: Rect(20, 20, 40, 30))
        swatch.isDynamic = true
        swatch.cachesDynamicContent = true
        window.rootView.addSubview(swatch)
        let overlay = Counter(frame: Rect(50, 30, 30, 10))   // static, later in the tree, overlapping the swatch
        window.rootView.addSubview(overlay)
        window.renderFrame()
        XCTAssertEqual(window.staticRenderCount, 1)
        XCTAssertEqual(window.staticRegionRenderCount, 0)

        func assertSnapshotMatchesFullRender(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
            let snap = window.snapshotForTesting!.readPixels()!
            let full = window.pixels()!.data
            XCTAssertEqual(snap.count, full.count, file: file, line: line)
            var bad = 0
            for i in 0..<min(snap.count, full.count) where snap[i] != full[i] { bad += 1 }
            XCTAssertEqual(bad, 0, "\(what): snapshot differs from a full render in \(bad) bytes", file: file, line: line)
        }

        for _ in 0..<10 { window.renderFrame() }
        XCTAssertEqual(window.staticRegionRenderCount, 0)                    // idle: nothing repainted
        swatch.color = Color(0, 0, 1)
        window.renderFrame()
        XCTAssertEqual(window.staticRenderCount, 1)                          // not a full re-render
        XCTAssertEqual(window.staticRegionRenderCount, 1)
        assertSnapshotMatchesFullRender("colour change")
        window.renderFrame()
        XCTAssertEqual(window.staticRegionRenderCount, 1)                    // and only once
        swatch.setNeedsDisplay()                                             // a redundant invalidation still repaints (no key)
        window.renderFrame()
        XCTAssertEqual(window.staticRegionRenderCount, 2)

        swatch.frame = Rect(100, 60, 40, 30)                                 // moved: old place repainted too
        window.renderFrame()
        XCTAssertEqual(window.staticRenderCount, 1)
        assertSnapshotMatchesFullRender("moved")
        swatch.isHidden = true
        window.renderFrame()
        assertSnapshotMatchesFullRender("hidden")
        swatch.isHidden = false
        window.renderFrame()
        assertSnapshotMatchesFullRender("shown again")
        XCTAssertEqual(window.staticRenderCount, 1)
    }

    @MainActor func testSnapshotSurvivesDeviceLoss() async {
        let window = TestEnv.headlessWindow(100, 100)
        window.rootView.addSubview(Counter(frame: Rect(0, 0, 10, 10)))
        window.renderFrame()
        let n = window.staticRenderCount
        TestEnv.graphics.simulateDeviceLoss()
        window.renderFrame()
        XCTAssertEqual(window.staticRenderCount, n + 1)
    }
}

final class OffscreenRenderTests: XCTestCase {
    @MainActor private func render(_ keycap: Keycap) -> (PixelBuffer, Window) {
        let window = TestEnv.headlessWindow(keycap.frame.width, keycap.frame.height)
        keycap.frame = Rect(0, 0, window.size.width, window.size.height)
        window.rootView.addSubview(keycap)
        return (window.pixels()!, window)
    }

    /// First row (scanning down the column at x) whose pixel is at least `threshold` bright.
    private func faceTop(_ px: PixelBuffer, x: Int, threshold: Int = 0x26) -> Int {
        for y in 0..<px.height where px.at(x, y).maxChannel >= threshold { return y }
        return -1
    }

    @MainActor func testKeycapFaceWellAndStates() async {
        var tops: [Keycap.VisualState: Int] = [:]
        for state in [Keycap.VisualState.rest, .latched, .pressed] {
            let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "AI DJ", mode: .latching, showsLED: false)
            if state == .latched { k.isOn = true }
            if state == .pressed { k.isHeldDown = true }
            XCTAssertEqual(k.visualState, state)
            let (px, _) = render(k)
            XCTAssertEqual(px.width, 136)
            XCTAssertEqual(px.at(68, 34).a, 255)                                       // fully opaque face
            XCTAssertGreaterThan(px.at(30, 30).luma, 0x2A)                             // face is lighter than...
            XCTAssertLessThan(px.at(2, 2).luma, 0x20)                                  // ...the dark well corner
            tops[state] = faceTop(px, x: 40)
            // Top-left chamfer: the face's very corner is cut, so the corner pixel is well material, not face.
            let face = k.faceRect(for: state)
            XCTAssertLessThan(px.at(Int(face.minX) + 1, Int(face.minY) + 1).luma, 0x30)
        }
        // Latched sits 4 DIPs lower than at rest; pressed is flush (6 lower than rest).
        XCTAssertEqual(tops[.latched]! - tops[.rest]!, 4, accuracy: 1)
        XCTAssertEqual(tops[.pressed]! - tops[.rest]!, 6, accuracy: 1)
        XCTAssertLessThan(tops[.rest]!, tops[.latched]!)
        XCTAssertLessThan(tops[.latched]!, tops[.pressed]!)
    }

    @MainActor func testKeyWallVisibleBelowRestingCapButNotWhenPressed() async {
        // Below the face of a resting key there is wall (a lighter step than the well floor); pressed has none.
        let rest = Keycap(frame: Rect(0, 0, 136, 68), legend: "X", mode: .latching, showsLED: false)
        let (pr, _) = render(rest)
        let face = rest.faceRect(for: .rest)
        let wallY = Int(face.maxY) + 2
        let wallLuma = pr.at(Int(face.midX), wallY).luma
        let wellLuma = pr.at(Int(face.midX), 67 - 1).luma
        XCTAssertNotEqual(wallLuma, wellLuma)
        let pressed = Keycap(frame: Rect(0, 0, 136, 68), legend: "X", mode: .latching, showsLED: false)
        pressed.isHeldDown = true
        let (pp, _) = render(pressed)
        let pf = pressed.faceRect(for: .pressed)
        XCTAssertEqual(pp.at(Int(pf.midX), Int(pf.maxY) + 1).luma, pp.at(Int(pf.midX), Int(pf.maxY) + 2).luma, accuracy: 6)
    }

    @MainActor func testEmbossedLegendIsPresent() async {
        let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "MIX", mode: .momentary, showsLED: false)
        let (px, _) = render(k)
        let face = k.faceRect(for: .rest)
        var bright = 0
        for y in Int(face.midY) - 8...Int(face.midY) + 8 {
            for x in Int(face.midX) - 25...Int(face.midX) + 25 where px.at(x, y).luma > 0xA0 { bright += 1 }
        }
        XCTAssertGreaterThan(bright, 30)                                               // legend glyph pixels
    }

    @MainActor func testLEDLightStaysInsideTheLED() async {
        let k = Keycap(frame: Rect(0, 0, 136, 68), legend: "AI DJ", mode: .latching, ledColor: Theme.ledGreen)
        k.isOn = true
        let (px, _) = render(k)
        let face = k.faceRect(for: .latched)
        let bar = Rect(face.midX - 12, face.maxY - 11, 24, 3.5)
        let inside = px.at(Int(bar.midX), Int(bar.midY))
        XCTAssertGreaterThan(Int(inside.g), Int(inside.r) + 50)                         // clearly green inside the lens
        XCTAssertGreaterThan(Int(inside.g), 0x90)
        // No glow, halo or bloom: just outside the LED the face has no green tint at all.
        for (dx, dy) in [(14.0, 0.0), (-14.0, 0.0), (0.0, -6.0), (0.0, 7.0), (18.0, 3.0)] {
            let p = px.at(Int(bar.midX + dx), Int(bar.midY + dy))
            XCTAssertLessThan(abs(Int(p.g) - Int(p.r)), 14, "tint at offset \(dx),\(dy)")
        }
    }

    @MainActor func testFlatControlsAreFlat() async {
        // A flat button has no gradient: interior pixels are all identical.
        let window = TestEnv.headlessWindow(120, 40)
        let b = Button("OK", frame: Rect(0, 0, 120, 40))
        window.rootView.addSubview(b)
        let px = window.pixels()!
        XCTAssertEqual(px.at(8, 8).luma, px.at(110, 32).luma, accuracy: 1)
        XCTAssertEqual(px.at(8, 8).luma, px.at(8, 32).luma, accuracy: 1)
    }

    @MainActor func testFaderCapMovesWithValue() async {
        let window = TestEnv.headlessWindow(120, 270)
        let f = Fader(frame: Rect(10, 10, 84, 250), orientation: .vertical, value: 0.0)
        window.rootView.addSubview(f)
        let lo = f.capRect
        var px = window.pixels()!
        let centreX = Int(f.frame.x + f.bounds.midX)
        let capProbeLo = px.at(centreX - 14, Int(f.frame.y + lo.midY) - 10)             // grey cap body
        XCTAssertGreaterThan(capProbeLo.luma, 0x30)
        f.value = 1
        px = window.pixels()!
        let hi = f.capRect
        XCTAssertLessThan(hi.midY, lo.midY)
        XCTAssertGreaterThan(px.at(centreX - 14, Int(f.frame.y + hi.midY) - 10).luma, 0x30)
        XCTAssertLessThan(px.at(centreX - 14, Int(f.frame.y + lo.midY) - 10).luma, 0x20)   // old spot is empty slot area again
    }

    @MainActor func testDPIScaleRendersAtNativeResolution() async {
        let window = TestEnv.headlessWindow(100, 50, scale: 1.5)
        window.rootView.addSubview(Panel(frame: Rect(0, 0, 100, 50), fill: Color(1, 0, 0), border: nil, cornerRadius: 0))
        let bmp = window.renderToBitmap()!
        XCTAssertEqual(bmp.pixelSize.width, 150)
        XCTAssertEqual(bmp.pixelSize.height, 75)
        let px = PixelBuffer(width: 150, height: 75, data: bmp.readPixels()!)
        XCTAssertEqual(px.at(149, 74).r, 255)
    }
}
