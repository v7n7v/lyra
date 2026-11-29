import XCTest
import Foundation
@testable import LyraCore

/// Waveform colour and height math (E4, waveform plan §2): colour means frequency, height means loudness.
final class WaveformColorTests: XCTestCase {
    private typealias S = WaveformRenderTestSupport

    private func color(_ c: WaveformColumn, _ style: WaveformStyle = .rgb) -> (rgb: WaveformRGB, alpha: Float) {
        WaveformColorMath.color(for: c, style: style, tint: .deckA)
    }

    func testBandColoursAreThePlansHexValues() {
        XCTAssertEqual(WaveformRGB.bass, WaveformRGB(r: 1, g: 0x3A / 255, b: 0x2A / 255))
        XCTAssertEqual(WaveformRGB.mids, WaveformRGB(r: 0x2E / 255, g: 0xE2 / 255, b: 0x70 / 255))
        XCTAssertEqual(WaveformRGB.highs, WaveformRGB(r: 0x40 / 255, g: 0x92 / 255, b: 1))
        XCTAssertEqual(WaveformColorMath.bandColor(.low), .bass)
        XCTAssertEqual(WaveformColorMath.bandColor(.mid), .mids)
        XCTAssertEqual(WaveformColorMath.bandColor(.high), .highs)
        XCTAssertEqual(WaveformColorMath.bandColor(.full), WaveformColorMath.white)
    }

    func testSingleBandColumnsTakeThatBandsColour() {
        let bass = color(S.column(low: 0.5, mid: 0.02, high: 0.005)).rgb
        XCTAssertGreaterThan(bass.r, 0.9)
        XCTAssertGreaterThan(bass.r, bass.g + 0.3)
        XCTAssertGreaterThan(bass.r, bass.b + 0.3)

        let mids = color(S.column(low: 0.01, mid: 0.12, high: 0.005)).rgb
        XCTAssertGreaterThan(mids.g, mids.r + 0.3)
        XCTAssertGreaterThan(mids.g, mids.b + 0.3)

        let highs = color(S.column(low: 0.005, mid: 0.01, high: 0.10)).rgb
        XCTAssertGreaterThan(highs.b, highs.r + 0.3)
        XCTAssertGreaterThan(highs.b, highs.g + 0.1)
    }

    func testAllThreeBandsStrongTurnsWhite() {
        let hit = color(S.column(low: 0.6, mid: 0.4, high: 0.25)).rgb
        XCTAssertGreaterThan(hit.r, 0.93)
        XCTAssertGreaterThan(hit.g, 0.93)
        XCTAssertGreaterThan(hit.b, 0.93)
        // Two strong bands and a quiet third stay coloured.
        let two = color(S.column(low: 0.6, mid: 0.4, high: 0.001)).rgb
        XCTAssertLessThan(two.b, 0.8)
    }

    func testColoursMixBySquaredEnergy() {
        // Bass and mids equally strong after the tilt: an even mix, so red and green are comparable (a yellow-orange).
        let even = color(S.column(low: 0.3, mid: 0.15, high: 0.0)).rgb
        XCTAssertEqual(even.r, even.g, accuracy: 0.12)
        XCTAssertLessThan(even.b, 0.65)
        // Twice the bass level is four times the energy: clearly red-led.
        let redLed = color(S.column(low: 0.6, mid: 0.15, high: 0.0)).rgb
        XCTAssertGreaterThan(redLed.r - redLed.g, even.r - even.g + 0.1)
        // Squared weights: a 2:1 level ratio is an 80 / 20 split of energy, so the mix sits near the stronger band.
        let share = color(S.column(low: 0.4, mid: 0.1, high: 0.0)).rgb   // tilted 0.4 vs 0.2
        XCTAssertGreaterThan(share.r, 0.9)
        XCTAssertLessThan(share.g, 0.55)
    }

    func testBrightnessFollowsLoudnessAndSilenceIsInvisible() {
        XCTAssertEqual(color(.silent).alpha, 0)
        XCTAssertEqual(color(.silent, .simple).alpha, 0)
        var previous: Float = 0
        for level: Float in [0.01, 0.03, 0.08, 0.2, 0.5, 0.9] {
            let a = color(S.column(low: level, mid: level / 4, high: level / 8)).alpha
            XCTAssertGreaterThanOrEqual(a, previous)
            XCTAssertGreaterThanOrEqual(a, WaveformColorMath.minimumBrightness)
            XCTAssertLessThanOrEqual(a, 1)
            previous = a
        }
        XCTAssertEqual(previous, 1, accuracy: 0.001)
        // A quiet passage fades, a drop is bright.
        XCTAssertLessThan(color(S.column(mid: 0.03)).alpha, 0.6)
        XCTAssertGreaterThan(color(S.column(low: 0.5, mid: 0.3)).alpha, 0.95)
    }

    func testSimpleStyleUsesTheDeckColour() {
        let tint = WaveformRGB.deckB
        let c = WaveformColorMath.color(for: S.column(low: 0.5, mid: 0.2, high: 0.1), style: .simple, tint: tint)
        XCTAssertEqual(c.rgb, tint)
        XCTAssertGreaterThanOrEqual(c.alpha, 0.8)
        XCTAssertLessThanOrEqual(c.alpha, 1)
    }

    func testThreeBandReportsTheCombinedHue() {
        let c = S.column(low: 0.5, mid: 0.05, high: 0.01)
        XCTAssertEqual(color(c, .threeBand).rgb, color(c, .rgb).rgb)
    }

    func testEnvelopeHeightIsMonotonicAndBounded() {
        XCTAssertEqual(WaveformColorMath.envelopeHeight(0), 0)
        XCTAssertEqual(WaveformColorMath.envelopeHeight(255), 1, accuracy: 0.0001)
        var previous: Float = -1
        for v in stride(from: 0, through: 255, by: 5) {
            let h = WaveformColorMath.envelopeHeight(UInt8(v))
            XCTAssertGreaterThanOrEqual(h, previous)
            XCTAssertLessThanOrEqual(h, 1)
            previous = h
        }
        // A typical body (-18 dBFS) is visible next to a kick peak (-3 dBFS).
        let body = WaveformColorMath.envelopeHeight(WaveformData.encode(0.126))
        let kick = WaveformColorMath.envelopeHeight(WaveformData.encode(0.71))
        XCTAssertEqual(body, 0.275, accuracy: 0.04)
        XCTAssertGreaterThan(kick, 0.7)
    }

    func testOuterEnvelopeIsLighterThanTheBody() {
        for base in [WaveformRGB.bass, .mids, .highs, .deckA, .deckB] {
            let o = WaveformColorMath.outer(of: base)
            XCTAssertGreaterThanOrEqual(o.r + o.g + o.b, base.r + base.g + base.b)
            XCTAssertLessThanOrEqual(max(o.r, o.g, o.b), 1)
        }
    }

    func testNoColumnProducesNaNOrOutOfRangeColour() {
        for v in stride(from: 0, through: 255, by: 17) {
            for style in WaveformStyle.allCases {
                let u = UInt8(v)
                let c = WaveformColumn(lowPeak: u, lowRMS: u, midPeak: u, midRMS: UInt8(255 - v), highPeak: u, highRMS: u / 2, peak: u, rms: u)
                let r = WaveformColorMath.color(for: c, style: style, tint: .deckA)
                for channel in [r.rgb.r, r.rgb.g, r.rgb.b, r.alpha] {
                    XCTAssertTrue(channel.isFinite)
                    XCTAssertGreaterThanOrEqual(channel, 0)
                    XCTAssertLessThanOrEqual(channel, 1.0001)
                }
            }
        }
    }
}
