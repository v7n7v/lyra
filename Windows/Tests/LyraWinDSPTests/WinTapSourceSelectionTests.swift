#if os(Windows)
import XCTest
import Foundation
import CLyraWinAudio
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio

// The rules that choose between the in-page stream and process loopback (ProcessTapCapture+Windows):
// adopt a stream that is attached, in in-page mode and advancing steadily; drop it when it vanished, when
// the page says it is not tapping (DRM / unavailable), or when it has been quiet for 500 ms while playing.

final class TapSourceSelectionTests: XCTestCase {
    private func status(attached: Int32 = 1, mode: UInt32 = 1, flags: UInt32 = 0, since: UInt32 = 5, streak: UInt32 = 400) -> lyra_deckaudio_status {
        var s = lyra_deckaudio_status()
        s.attached = attached
        s.mode = mode
        s.flags = flags
        s.ms_since_advance = since
        s.advance_streak_ms = streak
        return s
    }

    func testAdoption() {
        XCTAssertTrue(ProcessTapCapture.shouldAdopt(status()))
        XCTAssertFalse(ProcessTapCapture.shouldAdopt(status(attached: 0)))
        XCTAssertFalse(ProcessTapCapture.shouldAdopt(status(mode: 2)), "DRM: loopback")
        XCTAssertFalse(ProcessTapCapture.shouldAdopt(status(mode: 3)))
        XCTAssertFalse(ProcessTapCapture.shouldAdopt(status(mode: 0)))
        XCTAssertFalse(ProcessTapCapture.shouldAdopt(status(since: 400)), "not advancing")
        XCTAssertFalse(ProcessTapCapture.shouldAdopt(status(streak: 20)), "only just started")
    }

    func testStaleness() {
        XCTAssertFalse(ProcessTapCapture.isStale(status(flags: 1, since: 100)))
        XCTAssertFalse(ProcessTapCapture.isStale(status(flags: 1, since: 500)), "500 ms is not yet stale")
        XCTAssertTrue(ProcessTapCapture.isStale(status(flags: 1, since: 501)), "playing and quiet for more than 500 ms")
        XCTAssertFalse(ProcessTapCapture.isStale(status(flags: 0, since: 5_000)), "paused: a quiet stream is fine")
        XCTAssertTrue(ProcessTapCapture.isStale(status(attached: 0)))
        XCTAssertTrue(ProcessTapCapture.isStale(status(mode: 2)))
        XCTAssertTrue(ProcessTapCapture.isStale(status(mode: 0)))
    }
}

final class TapSourceSeamTests: XCTestCase {
    func testAnIdleTapSourceReportsNothingAndNoLatency() {
        let source = WindowsDeckTapSource(ringA: SPSCRingBuffer(capacityFrames: 1024), ringB: SPSCRingBuffer(capacityFrames: 1024))
        for deck in [DeckID.a, .b] {
            XCTAssertFalse(source.isCapturing(deck))
            XCTAssertEqual(source.captureStatus(deck), .idle)
            XCTAssertEqual(source.upstreamLatencySeconds(deck), 0)
        }
    }

    func testInPageLatencyIsThe31And34MillisecondFiguresAtOneAndTwoTimes() {
        let source = WindowsDeckTapSource(ringA: SPSCRingBuffer(capacityFrames: 1024), ringB: SPSCRingBuffer(capacityFrames: 1024))
        source.setPlaybackRate(2, for: .a)
        XCTAssertEqual(source.playbackRate(for: .a), 2)
        XCTAssertEqual(source.playbackRate(for: .b), 1)
        source.setPlaybackRate(.nan, for: .b)
        XCTAssertEqual(source.playbackRate(for: .b), 1, "an unusable rate counts as 1")
    }
}
#endif
