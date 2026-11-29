import XCTest
import Foundation
@testable import LyraCore

/// Tile rasterization micro-benchmark (E4, waveform plan §4 budget). The lane's main-thread cost per frame is one
/// layer position (tiles are made on a background queue), so the budget that matters is that one 512 px tile is
/// rasterized well inside a display frame (8.3 ms at 120 Hz) and a burst of tiles for a resized lane inside a few
/// frames. Debug builds (what `swift test` uses) are several times slower than release, so the limits are relaxed
/// there; run `swift test -c release -Xswiftc -enable-testing --filter WaveformTileBenchmarkTests` for the real numbers
/// (printed as "tile benchmark ...").
final class WaveformTileBenchmarkTests: XCTestCase {
    private typealias S = WaveformRenderTestSupport

    #if DEBUG
    private let tileBudgetMilliseconds = 60.0
    #else
    private let tileBudgetMilliseconds = 4.0
    #endif

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    private func measure(style: WaveformStyle, heightPixels: Int, data: WaveformData, iterations: Int = 15) -> Double {
        let rasterizer = WaveformTileRasterizer()
        let request = WaveformTileRequest(tileIndex: 4, secondsPerPixel: 0.0046, widthPixels: 512,
                                          heightPixels: heightPixels, style: style, tint: .deckA)
        _ = rasterizer.bitmap(for: request, data: data)   // warm up (lookup tables, allocator)
        var times: [Double] = []
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            let image = rasterizer.bitmap(for: request, data: data)
            let end = DispatchTime.now().uptimeNanoseconds
            XCTAssertFalse(image.pixels.isEmpty)
            times.append(Double(end - start) / 1_000_000)
        }
        return median(times)
    }

    func testOneTileRasterizesWellInsideAFrame() {
        let data = S.syntheticSong(seconds: 240)       // a 4-minute song at full resolution
        // 150 pt lane at 2x: the console's tallest lane at 1600 x 1000.
        for style in WaveformStyle.allCases {
            let ms = measure(style: style, heightPixels: 300, data: data)
            print(String(format: "tile benchmark %@ 512x300: %.3f ms (median of 15)", style.rawValue, ms))
            XCTAssertLessThan(ms, tileBudgetMilliseconds, "\(style.rawValue) tile took \(ms) ms")
        }
    }

    func testAResizedLanesWholeBurstOfTilesIsQuick() {
        // About 8 tiles cover a lane plus the prefetch margin; all of them are redone on a zoom or style change.
        let data = S.syntheticSong(seconds: 240)
        let rasterizer = WaveformTileRasterizer()
        let start = DispatchTime.now().uptimeNanoseconds
        for index in 10..<18 {
            let request = WaveformTileRequest(tileIndex: index, secondsPerPixel: 0.0046, widthPixels: 512,
                                              heightPixels: 360, style: .rgb, tint: .deckA)
            XCTAssertFalse(rasterizer.bitmap(for: request, data: data).pixels.isEmpty)
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(String(format: "tile benchmark burst of 8 tiles 512x360: %.3f ms", ms))
        XCTAssertLessThan(ms, tileBudgetMilliseconds * 8)
    }

    func testOverviewForAWholeSongIsQuick() {
        let data = S.syntheticSong(seconds: 600)       // a 10-minute mix
        let start = DispatchTime.now().uptimeNanoseconds
        let image = WaveformTileRasterizer.overviewBitmap(data: data, pixelsWide: 2400, pixelsHigh: 120, style: .rgb, tint: .deckA)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(String(format: "tile benchmark overview 2400x120 of 10 min: %.3f ms", ms))
        XCTAssertNotNil(image)
        XCTAssertLessThan(ms, tileBudgetMilliseconds * 10)
    }
}
