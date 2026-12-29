import XCTest
@testable import LyraCore

/// A waiting deck lets the site's advert run out in silence and then holds the song at its start.
final class WaitingAdvertTests: XCTestCase {
    private func look(_ advert: inout WaitingAdvert, at now: Double, ad: Bool = false, due: Bool = false, paused: Bool,
                      time: Double = 7, start: Double = 7) -> WaitingAdvert.Step {
        advert.look(isAd: ad, isAdDue: due, isPaused: paused, time: time, start: start, now: now)
    }

    func testAPageWithoutAdvertsIsLeftAlone() {
        var advert = WaitingAdvert()
        for now in stride(from: 0.0, to: 10, by: 0.12) {
            XCTAssertEqual(look(&advert, at: now, paused: now > 1), .none)
        }
        XCTAssertFalse(advert.isRunning)
    }

    func testAnAdvertRunsOutAndTheSongIsHeldAtItsStart() {
        var advert = WaitingAdvert()
        XCTAssertEqual(look(&advert, at: 0, ad: true, paused: true), .play)
        XCTAssertEqual(look(&advert, at: 0.12, ad: true, paused: true), .wait, "it was asked a moment ago")
        for now in stride(from: 0.24, to: 30, by: 0.12) {
            XCTAssertEqual(look(&advert, at: now, ad: true, paused: false), .wait, "nothing is skipped")
        }
        XCTAssertTrue(advert.isRunning)
        XCTAssertEqual(look(&advert, at: 30.1, paused: true, time: 0), .play, "the page went still between two adverts")
        XCTAssertEqual(look(&advert, at: 30.2, ad: true, paused: false), .wait)
        XCTAssertEqual(look(&advert, at: 45, paused: false, time: 7.1), .hold)
        XCTAssertEqual(look(&advert, at: 45.1, paused: false, time: 7.2), .hold)
        XCTAssertEqual(look(&advert, at: 45.2, paused: true, time: 7), .wait)
        XCTAssertTrue(advert.isRunning, "the page stays silent until the song stands still")
        XCTAssertEqual(look(&advert, at: 45.8, paused: true, time: 7), .release)
        XCTAssertFalse(advert.isRunning)
        XCTAssertEqual(look(&advert, at: 46, paused: true), .none)
    }

    func testAnAdvertThatAlreadyPlaysGoesSilentAtOnce() {
        var advert = WaitingAdvert()
        XCTAssertEqual(look(&advert, at: 0, ad: true, paused: false), .play)
        XCTAssertEqual(look(&advert, at: 0.12, ad: true, paused: false), .wait)
    }

    func testAnAdvertThatIsStillDueRunsBeforeTheDeckIsStarted() {
        var advert = WaitingAdvert()
        XCTAssertEqual(look(&advert, at: 0, due: true, paused: true), .play)
        XCTAssertEqual(look(&advert, at: 0.3, paused: true), .wait, "the page is fetching: this is no time to stop it")
        XCTAssertEqual(look(&advert, at: 0.5, ad: true, paused: false), .wait)
        XCTAssertEqual(look(&advert, at: 15.5, paused: false, time: 0.1, start: 0), .hold)
    }

    func testTheSongGoesBackToItsStart() {
        var advert = WaitingAdvert()
        _ = look(&advert, at: 0, ad: true, paused: true)
        XCTAssertEqual(look(&advert, at: 8, paused: false, time: 0.2, start: 60), .hold)
        XCTAssertEqual(look(&advert, at: 8.2, paused: true, time: 0.2, start: 60), .hold, "still at the wrong place")
        XCTAssertEqual(look(&advert, at: 9, paused: true, time: 60, start: 60), .release)
    }

    func testAPageThatStandsStillIsAskedAgain() {
        var advert = WaitingAdvert()
        XCTAssertEqual(look(&advert, at: 0, ad: true, paused: true), .play)
        XCTAssertEqual(look(&advert, at: 0.6, ad: true, paused: true), .wait)
        XCTAssertEqual(look(&advert, at: 1.1, ad: true, paused: true), .play)
    }

    func testItDoesNotGoOnForEver() {
        var advert = WaitingAdvert()
        _ = look(&advert, at: 0, ad: true, paused: true)
        XCTAssertEqual(look(&advert, at: 151, ad: true, paused: false), .hold)
        XCTAssertEqual(look(&advert, at: 151.2, ad: true, paused: true, time: 3), .wait)
        XCTAssertEqual(look(&advert, at: 152, ad: true, paused: true, time: 3), .release)
        XCTAssertEqual(look(&advert, at: 153, ad: true, paused: true), .none)
    }

    func testADeckThatIsStartedIsHeard() {
        var advert = WaitingAdvert()
        _ = look(&advert, at: 0, ad: true, paused: true)
        advert.end()
        XCTAssertFalse(advert.isRunning)
        XCTAssertEqual(look(&advert, at: 1, ad: true, paused: false), .none)
    }

    /// What the site did on 2026-12-27: asked to go to 60 as soon as the advert was over, the song still began at 7.
    func testADeckMovedDuringTheAdvertInsistsOnItsPlace() {
        var seek = WaitingSeek(to: 60)
        XCTAssertEqual(seek.look(time: 0, duration: 449, isReady: false, now: 0), 60)
        XCTAssertNil(seek.look(time: 60, duration: 449, isReady: false, now: 0.12), "it says so, but it is still fetching")
        XCTAssertEqual(seek.look(time: 7.05, duration: 449, isReady: true, now: 0.4), 60, "the page had its own idea")
        XCTAssertNil(seek.look(time: 60.05, duration: 449, isReady: true, now: 0.6))
        XCTAssertFalse(seek.isDone)
        XCTAssertNil(seek.look(time: 60.7, duration: 449, isReady: true, now: 1.2))
        XCTAssertTrue(seek.isDone)
    }

    func testAPlaceJustBeforeTheSongsOwnStartIsKeptToo() {
        var seek = WaitingSeek(to: 6.4)
        XCTAssertEqual(seek.look(time: 7, duration: 200, isReady: true, now: 0), 6.4)
        XCTAssertEqual(seek.look(time: 7.05, duration: 200, isReady: true, now: 0.12), 6.4)
        XCTAssertNil(seek.look(time: 6.5, duration: 200, isReady: true, now: 0.24))
        XCTAssertNil(seek.look(time: 7.1, duration: 200, isReady: true, now: 0.8), "by now it has played on")
        XCTAssertTrue(seek.isDone)
    }

    func testAPlaceBehindTheEndIsTheEndAndNobodyAsksForEver() {
        var seek = WaitingSeek(to: 500)
        XCTAssertEqual(seek.look(time: 0, duration: 200, isReady: false, now: 0), 199)
        XCTAssertEqual(seek.look(time: 3, duration: 200, isReady: false, now: 19), 199)
        XCTAssertNil(seek.look(time: 4, duration: 200, isReady: true, now: 20.1))
        XCTAssertTrue(seek.isDone)
    }

    func testTheAIDJLoadsEarlyEnoughForAnAdvert() {
        XCTAssertLessThan(WaitingAdvert.patienceSeconds(isOnSong: false), WaitingAdvert.patienceSeconds(isOnSong: true))
        XCTAssertLessThanOrEqual(WaitingAdvert.patienceSeconds(isOnSong: true) + WaitingAdvert.patienceSeconds(isOnSong: false),
                                 WaitingAdvert.leadSeconds)
    }
}
