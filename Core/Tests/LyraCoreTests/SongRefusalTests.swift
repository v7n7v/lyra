import XCTest
@testable import LyraCore

/// A deck says why a YouTube Music song doesn't come on, once per song.
final class SongRefusalTests: XCTestCase {
    func testASongThatPlaysIsNoProblem() {
        var refusal = SongRefusal()
        for now in stride(from: 0.0, to: 60, by: 0.12) {
            XCTAssertNil(refusal.look(playability: now < 20 ? "" : "OK", isElsewhere: false, hasLength: now > 21, now: now), "a slow page is no refusal")
        }
        XCTAssertFalse(refusal.isRefused)
    }

    func testAPlayerThatNeverComesCountsAsOutOfReach() {
        var refusal = SongRefusal()
        for now in stride(from: 0.0, to: 29.9, by: 0.12) {
            XCTAssertNil(refusal.look(playability: "", isElsewhere: false, hasLength: false, now: now))
        }
        XCTAssertEqual(refusal.look(playability: "", isElsewhere: false, hasLength: false, now: 30), SongRefusal.unreachable)
        XCTAssertFalse(refusal.waitsForUser)
        var silent = SongRefusal()
        for now in stride(from: 0.0, to: 60, by: 0.12) {
            XCTAssertNil(silent.look(playability: "", isElsewhere: false, hasLength: true, now: now), "a player that has the song plays it")
        }
    }

    func testARefusedSongIsToldOnce() {
        var refusal = SongRefusal()
        XCTAssertNil(refusal.look(playability: "ERROR", isElsewhere: false, hasLength: false, now: 0), "a page that is still opening may change its mind")
        XCTAssertTrue(refusal.isRefused)
        XCTAssertNil(refusal.look(playability: "ERROR", isElsewhere: false, hasLength: false, now: 1.9))
        XCTAssertEqual(refusal.look(playability: "ERROR", isElsewhere: false, hasLength: false, now: 2), SongRefusal.unplayable)
        for now in stride(from: 2.12, to: 60, by: 0.12) {
            XCTAssertNil(refusal.look(playability: "ERROR", isElsewhere: false, hasLength: false, now: now))
        }
        XCTAssertFalse(refusal.waitsForUser, "nothing the user does on the page changes that")
    }

    func testAWordThatPassesIsNotTold() {
        var refusal = SongRefusal()
        XCTAssertNil(refusal.look(playability: "UNPLAYABLE", isElsewhere: false, hasLength: false, now: 0))
        XCTAssertNil(refusal.look(playability: "OK", isElsewhere: false, hasLength: false, now: 1))
        XCTAssertFalse(refusal.isRefused)
        XCTAssertNil(refusal.look(playability: "UNPLAYABLE", isElsewhere: false, hasLength: false, now: 2.5), "the time starts over")
        XCTAssertEqual(refusal.look(playability: "UNPLAYABLE", isElsewhere: false, hasLength: false, now: 4.5), SongRefusal.unplayable)
    }

    func testASongForMembersAsksForTheSignIn() {
        for word in ["LOGIN_REQUIRED", "AGE_VERIFICATION_REQUIRED", "AGE_CHECK_REQUIRED"] {
            var refusal = SongRefusal()
            _ = refusal.look(playability: word, isElsewhere: false, hasLength: false, now: 0)
            XCTAssertEqual(refusal.look(playability: word, isElsewhere: false, hasLength: false, now: 2), SongRefusal.signInRequired, word)
            XCTAssertTrue(refusal.waitsForUser)
        }
    }

    func testAPageInFrontOfTheSongGetsMoreTime() {
        var refusal = SongRefusal()
        XCTAssertNil(refusal.look(playability: "", isElsewhere: true, hasLength: false, now: 0))
        XCTAssertNil(refusal.look(playability: "", isElsewhere: true, hasLength: false, now: 4.9), "it may only be on its way to the player")
        XCTAssertEqual(refusal.look(playability: "", isElsewhere: true, hasLength: false, now: 5), SongRefusal.elsewhere)
        XCTAssertTrue(refusal.waitsForUser)
        XCTAssertNil(refusal.look(playability: "OK", isElsewhere: false, hasLength: false, now: 40), "the question is answered")
        XCTAssertFalse(refusal.isRefused)
    }

    func testAPageThatKeepsCrashingIsNotOpenedOverAndOver() {
        var crashes = PageCrashes()
        XCTAssertTrue(crashes.crashed(now: 100))
        XCTAssertTrue(crashes.crashed(now: 105))
        XCTAssertFalse(crashes.crashed(now: 110))
        XCTAssertFalse(crashes.crashed(now: 150))
        XCTAssertTrue(crashes.crashed(now: 300), "long ago")
    }
}
