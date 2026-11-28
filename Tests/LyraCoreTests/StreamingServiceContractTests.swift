import XCTest
@testable import LyraCore

/// Phase D contract tests (orchestrator scaffold).
final class StreamingServiceContractTests: XCTestCase {

    func testTrackIDValidation() {
        XCTAssertTrue(StreamingService.youtubeMusic.isValidTrackID("yhKSV2aE3lU"))
        XCTAssertFalse(StreamingService.youtubeMusic.isValidTrackID("yhKSV2aE3l"))
        XCTAssertTrue(StreamingService.spotify.isValidTrackID("6dOtVTDdiauQNBQEDOtlAB"))
        XCTAssertFalse(StreamingService.spotify.isValidTrackID("6dOtVTDdiauQNBQEDOtlA'"))
        XCTAssertTrue(StreamingService.appleMusic.isValidTrackID("1440857786"))
        XCTAssertTrue(StreamingService.appleMusic.isValidTrackID("i.ZVgPZJmTqqYJQ"))
        XCTAssertFalse(StreamingService.appleMusic.isValidTrackID("1440857786;alert(1)"))
        XCTAssertNil(StreamingService.spotify.trackURL(id: "../../x"))
        XCTAssertEqual(StreamingService.spotify.trackURL(id: "6dOtVTDdiauQNBQEDOtlAB")?.absoluteString,
                       "https://open.spotify.com/track/6dOtVTDdiauQNBQEDOtlAB")
        XCTAssertNil(StreamingService.appleMusic.trackURL(id: "i.ZVgPZJmTqqYJQ"), "library IDs have no public page")
    }

    func testNavigationAllowListsAreScopedPerService() {
        let spotify = StreamingService.spotify
        XCTAssertTrue(spotify.allowsNavigation(to: URL(string: "https://open.spotify.com/track/x")!))
        XCTAssertTrue(spotify.allowsNavigation(to: URL(string: "https://accounts.spotify.com/login")!))
        XCTAssertFalse(spotify.allowsNavigation(to: URL(string: "http://open.spotify.com")!), "https only")
        XCTAssertFalse(spotify.allowsNavigation(to: URL(string: "https://evil-spotify.com")!), "suffix match needs a dot")
        XCTAssertFalse(spotify.allowsNavigation(to: URL(string: "https://music.apple.com")!), "no cross-service navigation")
        XCTAssertFalse(spotify.allowsNavigation(to: URL(string: "https://accounts.google.com")!))
        XCTAssertTrue(spotify.allowsNavigation(to: URL(string: "https://accounts.google.com")!, inSignInPopup: true))
        XCTAssertTrue(StreamingService.appleMusic.isSessionCookieDomain(".apple.com"))
        XCTAssertFalse(StreamingService.appleMusic.isSessionCookieDomain(".spotify.com"))
        XCTAssertTrue(StreamingService.appleMusic.isPlayerOrigin(host: "music.apple.com"))
        XCTAssertFalse(StreamingService.appleMusic.isPlayerOrigin(host: "evil.apple.com.example"))
    }

    func testQueueSourceKeysAndBackwardCompatibleDecoding() throws {
        let sp = QueueSource.streaming(.spotify, trackID: "6dOtVTDdiauQNBQEDOtlAB")
        XCTAssertEqual(sp.trackID, "sp:6dOtVTDdiauQNBQEDOtlAB")
        XCTAssertEqual(sp.service, .spotify)
        XCTAssertEqual(sp.serviceTrackID, "6dOtVTDdiauQNBQEDOtlAB")
        XCTAssertFalse(sp.isLocal)
        XCTAssertEqual(QueueSource.streaming(.youtubeMusic, trackID: "yhKSV2aE3lU"), .youtube(videoID: "yhKSV2aE3lU"))
        XCTAssertEqual(QueueSource.youtube(videoID: "yhKSV2aE3lU").trackID, "yhKSV2aE3lU", "YouTube keys unchanged")

        // A queue item as written by v1.0 still decodes.
        let legacy = #"{"id":"6F1E2C3D-0000-4000-8000-000000000001","source":{"youtube":{"videoID":"yhKSV2aE3lU"}},"title":"Ping Pong","artist":"","pinned":false}"#
        let item = try JSONDecoder().decode(QueueItem.self, from: Data(legacy.utf8))
        XCTAssertEqual(item.source, .youtube(videoID: "yhKSV2aE3lU"))
        // And the new case round-trips.
        let roundTrip = try JSONDecoder().decode(QueueSource.self, from: JSONEncoder().encode(sp))
        XCTAssertEqual(roundTrip, sp)
    }

    func testProtectedServicesBlockMixRecording() {
        XCTAssertTrue(StreamingService.youtubeMusic.allowsMixRecording, "v1.0 behaviour kept")
        XCTAssertFalse(StreamingService.appleMusic.allowsMixRecording)
        XCTAssertFalse(StreamingService.spotify.allowsMixRecording)
    }

    func testExclusiveStreamingFlags() {
        XCTAssertFalse(StreamingService.youtubeMusic.exclusiveStreaming, "both decks played YouTube at once live")
        XCTAssertTrue(StreamingService.spotify.exclusiveStreaming)
        XCTAssertTrue(StreamingService.appleMusic.exclusiveStreaming)
    }
}
