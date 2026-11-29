import XCTest
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import LyraCore

/// The tile rasterizer (E4, waveform plan §2 Shape, §4): the envelope, anti-aliasing, the three styles, seams
/// between tiles and the light rule (nothing is drawn outside the envelope).
final class WaveformTileRasterizerTests: XCTestCase {
    private typealias S = WaveformRenderTestSupport
    private let rasterizer = WaveformTileRasterizer()

    private func bitmap(_ columns: [WaveformColumn], height: Int = 100, style: WaveformStyle = .rgb,
                        tint: WaveformRGB = .deckA) -> WaveformBitmap {
        WaveformTileRasterizer.bitmap(columns: columns, height: height, style: style, tint: tint)
    }

    /// Number of rows with any coverage in column `x`.
    private func coveredRows(_ b: WaveformBitmap, x: Int) -> Int {
        (0..<b.height).filter { b.pixel(x: x, y: $0).a > 0 }.count
    }

    func testDimensionsAndSilenceIsTransparent() {
        let b = bitmap([.silent, .silent, .silent], height: 40)
        XCTAssertEqual(b.width, 3)
        XCTAssertEqual(b.height, 40)
        XCTAssertEqual(b.pixels.count, 3 * 40 * 4)
        XCTAssertTrue(b.pixels.allSatisfy { $0 == 0 })
        XCTAssertEqual(bitmap([], height: 40).width, 0)
    }

    func testEnvelopeIsSymmetricAndFilledEdgeToEdge() {
        let columns = (0..<8).map { _ in S.column(low: 0.4, mid: 0.1, high: 0.03) }
        let b = bitmap(columns, height: 101)
        for x in 0..<8 {
            for y in 0..<50 {
                let top = b.pixel(x: x, y: y), bottom = b.pixel(x: x, y: 100 - y)
                XCTAssertEqual(top.a, bottom.a)
                XCTAssertEqual(top.r, bottom.r)
            }
            // Filled: every row between the outer edges has coverage, so there are no holes in the body.
            let rows = (0..<b.height).filter { b.pixel(x: x, y: $0).a > 0 }
            XCTAssertEqual(rows.last! - rows.first! + 1, rows.count)
        }
        // One column per pixel, adjacent columns touch: no gap columns when the audio is continuous.
        for x in 0..<8 { XCTAssertGreaterThan(b.pixel(x: x, y: 50).a, 0) }
    }

    func testLouderColumnsAreTaller() {
        let quiet = S.column(low: 0.05, mid: 0.02, high: 0.01)
        let loud = S.column(low: 0.5, mid: 0.2, high: 0.1)
        let b = bitmap([quiet, loud], height: 120)
        XCTAssertGreaterThan(coveredRows(b, x: 1), coveredRows(b, x: 0))
    }

    func testEdgesAreAntiAliased() {
        // A fractional envelope height leaves partial-coverage rows (alpha strictly between 0 and the body's).
        var sawPartial = false
        for level in stride(from: 0.2 as Float, through: 0.6, by: 0.037) {
            let b = bitmap([S.column(low: level, mid: level / 4, high: level / 8)], height: 90)
            let alphas = (0..<90).map { b.pixel(x: 0, y: $0).a }
            let maxAlpha = alphas.max() ?? 0
            if alphas.contains(where: { $0 > 0 && $0 < maxAlpha / 2 }) { sawPartial = true }
        }
        XCTAssertTrue(sawPartial)
    }

    func testPeakIsAnOuterLighterShellAroundTheRMSBody() {
        let b = bitmap([S.column(low: 0.45, mid: 0.05, high: 0.01)], height: 200)
        let centre = b.pixel(x: 0, y: 100)
        // Walk up from the centre to the first row that is less opaque than the body: that is the outer shell.
        var outerRow: Int?
        for y in stride(from: 100, through: 0, by: -1) where b.pixel(x: 0, y: y).a > 0 {
            if b.pixel(x: 0, y: y).a < centre.a - 20 { outerRow = y; break }
        }
        let shell = b.pixel(x: 0, y: outerRow ?? 0)
        XCTAssertNotNil(outerRow)
        XCTAssertLessThan(shell.a, centre.a)
        // Lighter: un-premultiplied, the shell's green+blue are higher than the body's (it is mixed toward white).
        func straight(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8)) -> Float { Float(Int(p.g) + Int(p.b)) / Float(p.a) }
        XCTAssertGreaterThan(straight(shell), straight(centre))
    }

    func testNothingIsDrawnBeyondTheEnvelope_NoGlowNoShadow() {
        // The light rule: no halo around a column and no wash across the lane. Rows beyond the peak envelope
        // (plus the one anti-aliased row) are fully transparent, and a silent neighbour stays untouched.
        let loud = S.column(low: 0.5, mid: 0.2, high: 0.1)
        let height = 160
        let b = bitmap([.silent, loud, .silent], height: height)
        let peakHalf = WaveformColorMath.envelopeHeight(loud.peak) * Float(height) / 2 * WaveformTileRasterizer.fillFraction
        let limit = Int(peakHalf.rounded(.up)) + 1
        for y in 0..<height {
            let distance = abs(Float(y) + 0.5 - Float(height) / 2)
            if distance > Float(limit) { XCTAssertEqual(b.pixel(x: 1, y: y).a, 0, "row \(y) lit outside the envelope") }
            XCTAssertEqual(b.pixel(x: 0, y: y).a, 0)
            XCTAssertEqual(b.pixel(x: 2, y: y).a, 0)
        }
    }

    func testFullScaleStaysInsideTheTile() {
        let full = WaveformColumn(lowPeak: 255, lowRMS: 255, midPeak: 255, midRMS: 255, highPeak: 255, highRMS: 255, peak: 255, rms: 255)
        let b = bitmap(Array(repeating: full, count: 4), height: 64)
        for x in 0..<4 {
            XCTAssertGreaterThan(b.pixel(x: x, y: 32).a, 250)
            // A little air at the very top and bottom rows.
            XCTAssertLessThan(b.pixel(x: x, y: 0).a, 255)
            XCTAssertLessThan(b.pixel(x: x, y: 63).a, 255)
        }
    }

    func testRGBStyleShowsFrequencyColour() {
        let kick = S.column(low: 0.5, mid: 0.04, high: 0.01)
        let pad = S.column(low: 0.01, mid: 0.12, high: 0.005)
        let hat = S.column(low: 0.003, mid: 0.01, high: 0.10)
        let b = bitmap([kick, pad, hat], height: 80)
        func hue(_ x: Int) -> (r: Int, g: Int, b: Int) {
            let p = b.pixel(x: x, y: 40)
            return (Int(p.r), Int(p.g), Int(p.b))
        }
        XCTAssertGreaterThan(hue(0).r, hue(0).g)
        XCTAssertGreaterThan(hue(0).r, hue(0).b)
        XCTAssertGreaterThan(hue(1).g, hue(1).r)
        XCTAssertGreaterThan(hue(1).g, hue(1).b)
        XCTAssertGreaterThan(hue(2).b, hue(2).r)
        XCTAssertGreaterThan(hue(2).b, hue(2).g)
    }

    func testSimpleStyleIsOneColourPerDeck() {
        let columns = [S.column(low: 0.5, mid: 0.1, high: 0.05), S.column(low: 0.01, mid: 0.1, high: 0.02)]
        let a = bitmap(columns, style: .simple, tint: .deckA)
        let bDeck = bitmap(columns, style: .simple, tint: .deckB)
        for x in 0..<2 {
            let pa = a.pixel(x: x, y: 50), pb = bDeck.pixel(x: x, y: 50)
            XCTAssertGreaterThan(pa.b, pa.r)    // deck A is blue
            XCTAssertGreaterThan(pb.r, pb.b)    // deck B is orange
        }
    }

    func testThreeBandStacksTheBandsInTheirOwnColours() {
        // Bass tallest, then mids, then highs: the centre shows the shortest (highs), outward the mids, then bass.
        let c = S.column(low: 0.6, mid: 0.10, high: 0.05)
        let b = bitmap([c], height: 200, style: .threeBand)
        let centre = b.pixel(x: 0, y: 100)
        XCTAssertGreaterThan(centre.b, centre.r / 2)   // highs on top at the centre
        var sawRed = false, sawGreen = false
        for y in 0..<100 {
            let p = b.pixel(x: 0, y: y)
            guard p.a > 100 else { continue }
            if p.r > p.g && p.r > p.b { sawRed = true }
            if p.g > p.r && p.g > p.b { sawGreen = true }
        }
        XCTAssertTrue(sawRed)
        XCTAssertTrue(sawGreen)
    }

    func testTilesJoinWithoutASeam() {
        let data = S.syntheticSong(seconds: 20)
        let spp = 1.0 / 150 / 2.5       // finer than one column: exercises the nearest-column read
        let wide = rasterizer.bitmap(for: WaveformTileRequest(tileIndex: 0, secondsPerPixel: spp, widthPixels: 1024,
                                                              heightPixels: 90, style: .rgb, tint: .deckA), data: data)
        let t0 = rasterizer.bitmap(for: WaveformTileRequest(tileIndex: 0, secondsPerPixel: spp, widthPixels: 512,
                                                            heightPixels: 90, style: .rgb, tint: .deckA), data: data)
        let t1 = rasterizer.bitmap(for: WaveformTileRequest(tileIndex: 1, secondsPerPixel: spp, widthPixels: 512,
                                                            heightPixels: 90, style: .rgb, tint: .deckA), data: data)
        XCTAssertEqual(t0.width, 512)
        for x in 0..<512 {
            for y in stride(from: 0, to: 90, by: 3) {
                XCTAssertEqual(t0.pixel(x: x, y: y).a, wide.pixel(x: x, y: y).a)
                XCTAssertEqual(t1.pixel(x: x, y: y).a, wide.pixel(x: 512 + x, y: y).a)
            }
        }
    }

    func testTileReadsTheMatchingMipLevelForTheZoom() {
        // Zoomed far out (many columns per pixel) the tile still renders the song's shape: the kicks show as
        // taller columns than the gaps between them.
        let data = S.syntheticSong(seconds: 120)
        let spp = 120.0 / 512
        let b = rasterizer.bitmap(for: WaveformTileRequest(tileIndex: 0, secondsPerPixel: spp, widthPixels: 512,
                                                           heightPixels: 100, style: .rgb, tint: .deckA), data: data)
        XCTAssertEqual(b.width, 512)
        let heights = (0..<512).map { coveredRows(b, x: $0) }
        XCTAssertGreaterThan(heights.max() ?? 0, 0)
        XCTAssertTrue(heights.allSatisfy { $0 > 0 }, "a continuous song leaves no empty columns")
    }

    func testTileBeyondTheEndIsTransparent() {
        let data = S.syntheticSong(seconds: 5)
        let b = rasterizer.bitmap(for: WaveformTileRequest(tileIndex: 40, secondsPerPixel: 0.01, widthPixels: 512,
                                                           heightPixels: 50, style: .rgb, tint: .deckA), data: data)
        XCTAssertTrue(b.pixels.allSatisfy { $0 == 0 })
    }

    func testABadScaleNeverTrapsInThePlaceholderMaths() {
        let data = S.syntheticSong(seconds: 5)
        for scale in [0.0, -0.01, .nan, .infinity, 1e-300] {
            for index in [-2, 0, 1] {
                var request = WaveformTileRequest(tileIndex: index, secondsPerPixel: 0.01, widthPixels: 64,
                                                  heightPixels: 20, style: .rgb, tint: .deckA)
                request.secondsPerPixel = scale   // set past the initialiser's own check
                let b = rasterizer.bitmap(for: request, data: data, display: .standard)
                XCTAssertTrue(b.width == 64 || b.width == 0, "scale \(scale), tile \(index): \(b.width)")
            }
        }
    }

    #if canImport(CoreGraphics)
    // The CGImage wrap is Mac-only; the platform-neutral bitmap path is covered by the tests above.
    func testRenderProducesACGImageOfTheRequestedSize() {
        let data = S.syntheticSong(seconds: 10)
        let request = WaveformTileRequest(tileIndex: 1, secondsPerPixel: 0.01, widthPixels: 512, heightPixels: 120,
                                          style: .threeBand, tint: .deckA)
        let image = rasterizer.render(request, data: data)
        XCTAssertEqual(image?.width, 512)
        XCTAssertEqual(image?.height, 120)
        XCTAssertEqual(image?.alphaInfo, .premultipliedLast)
    }

    func testOverviewImageFitsTheRequestedSizeAndIsNilWithoutData() {
        let data = S.syntheticSong(seconds: 60)
        let image = WaveformTileRasterizer.overviewImage(data: data, pixelsWide: 700, pixelsHigh: 48, style: .rgb, tint: .deckA)
        XCTAssertEqual(image?.width, 700)
        XCTAssertEqual(image?.height, 48)
        XCTAssertNil(WaveformTileRasterizer.overviewImage(data: .empty, pixelsWide: 700, pixelsHigh: 48, style: .rgb, tint: .deckA))
        XCTAssertNil(WaveformTileRasterizer.overviewImage(data: data, pixelsWide: 0, pixelsHigh: 48, style: .rgb, tint: .deckA))
    }
    #endif

    /// Writes review pictures when `LYRA_WAVEFORM_PNG_DIR` is set (a no-op otherwise).
    func testDumpReviewPictures() {
        let data = S.syntheticSong(seconds: 40, jitter: 0.3)
        for style in WaveformStyle.allCases {
            for (name, bars, h) in [("8bars", 8.0, 320), ("2bars", 2.0, 320)] {
                let visible = bars * 4 * 60 / 128
                let spp = visible / 1600
                let t = rasterizer.bitmap(for: WaveformTileRequest(tileIndex: bars > 4 ? 0 : 3, secondsPerPixel: spp, widthPixels: 1600,
                                                                   heightPixels: h, style: style, tint: .deckB), data: data)
                S.dump(t, named: "lane-\(style.rawValue)-\(name)")
            }
            #if canImport(CoreGraphics)
            if let image = WaveformTileRasterizer.overviewImage(data: data, pixelsWide: 1600, pixelsHigh: 96, style: style, tint: .deckA),
               let ctxData = image.dataProvider?.data as Data? {
                S.dump(WaveformBitmap(width: image.width, height: image.height, pixels: [UInt8](ctxData)), named: "overview-\(style.rawValue)")
            }
            #endif
        }
    }
}
