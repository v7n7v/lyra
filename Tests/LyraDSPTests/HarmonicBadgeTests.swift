import XCTest
import LyraCore

final class HarmonicBadgeTests: XCTestCase {
    /// Key from a Camelot position (number 1...12, minor = "A").
    private func key(_ number: Int, minor: Bool, confidence: Double = 0.9) -> MusicalKey {
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor, confidence: confidence)
            if k.camelotNumber == number { return k }
        }
        fatalError("no key")
    }

    private func badge(_ a: MusicalKey?, _ b: MusicalKey?) -> HarmonicBadge {
        HarmonicBadge.compatibility(onAir: a, candidate: b)
    }

    func testSameKeyMatches() {
        XCTAssertEqual(badge(key(8, minor: true), key(8, minor: true)), .match)
        XCTAssertEqual(badge(key(11, minor: false), key(11, minor: false)), .match)
    }

    func testRelativeMajorMinorMatchesBothWays() {
        XCTAssertEqual(badge(key(8, minor: true), key(8, minor: false)), .match)
        XCTAssertEqual(badge(key(8, minor: false), key(8, minor: true)), .match)
    }

    func testOneCamelotStepMatchesBothWaysAndWraps() {
        XCTAssertEqual(badge(key(8, minor: true), key(9, minor: true)), .match)
        XCTAssertEqual(badge(key(9, minor: true), key(8, minor: true)), .match)
        XCTAssertEqual(badge(key(12, minor: false), key(1, minor: false)), .match)
        XCTAssertEqual(badge(key(1, minor: false), key(12, minor: false)), .match)
    }

    func testUpTwoStepsIsBoostButDownTwoIsClash() {
        XCTAssertEqual(badge(key(8, minor: true), key(10, minor: true)), .boost)
        XCTAssertEqual(badge(key(11, minor: false), key(1, minor: false)), .boost)   // wraps
        XCTAssertEqual(badge(key(10, minor: true), key(8, minor: true)), .clash)
    }

    func testPlusTwoSemitonesIsBoost() {
        let c = MusicalKey(pitchClass: 0, isMinor: false)
        XCTAssertEqual(badge(c, c.transposed(by: 2)), .boost)
    }

    func testPlusSevenSemitonesIsOneCamelotStepSoMatch() {
        let c = MusicalKey(pitchClass: 0, isMinor: false)
        XCTAssertEqual(badge(c, c.transposed(by: 7)), .match)
    }

    func testEverythingElseClashes() {
        XCTAssertEqual(badge(key(8, minor: true), key(2, minor: true)), .clash)    // tritone
        XCTAssertEqual(badge(key(8, minor: true), key(11, minor: true)), .clash)   // +3
        XCTAssertEqual(badge(key(8, minor: true), key(9, minor: false)), .clash)   // cross letter, not relative
        XCTAssertEqual(badge(key(8, minor: true), key(10, minor: false)), .clash)
    }

    func testMissingKeysAreUnknown() {
        XCTAssertEqual(badge(nil, key(8, minor: true)), .unknown)
        XCTAssertEqual(badge(key(8, minor: true), nil), .unknown)
        XCTAssertEqual(badge(nil, nil), .unknown)
    }

    func testLowConfidenceStillGivesAVerdict() {
        // The crate, deck and queue print every detected key, so the light agrees with the text whatever the confidence.
        let sure = key(8, minor: true, confidence: 0.9)
        XCTAssertEqual(badge(sure, key(8, minor: true, confidence: 0.02)), .match)
        XCTAssertEqual(badge(key(8, minor: true, confidence: 0.2), sure), .match)
        XCTAssertEqual(badge(key(8, minor: true, confidence: 0.1), key(3, minor: false, confidence: 0.1)), .clash)
    }

    func testMatchIsSymmetricAndBoostReversesToClash() {
        for a in 1...12 {
            for aMinor in [false, true] {
                for b in 1...12 {
                    for bMinor in [false, true] {
                        let ka = key(a, minor: aMinor), kb = key(b, minor: bMinor)
                        let forward = badge(ka, kb), back = badge(kb, ka)
                        if forward == .match { XCTAssertEqual(back, .match, "\(ka.camelot)->\(kb.camelot)") }
                        if forward == .boost { XCTAssertEqual(back, .clash, "\(ka.camelot)->\(kb.camelot)") }
                    }
                }
            }
        }
    }

    func testTexts() {
        XCTAssertEqual(HarmonicBadge.match.text, "Fits the playing song")
        XCTAssertEqual(HarmonicBadge.boost.text, "Energy lift: works for a build")
        XCTAssertEqual(HarmonicBadge.clash.text, "Different key: try Cut or Echo Out")
        XCTAssertEqual(HarmonicBadge.unknown.text, "Key not known yet")
    }

    func testOnAirDeckSelection() {
        XCTAssertNil(HarmonicBadge.onAirDeck(playingA: false, playingB: false, gainA: 1, gainB: 1))
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: true, playingB: false, gainA: 0, gainB: 1), .a)
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: false, playingB: true, gainA: 1, gainB: 0), .b)
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: true, playingB: true, gainA: 0.3, gainB: 0.9), .b)
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: true, playingB: true, gainA: 0.9, gainB: 0.3), .a)
    }
}
