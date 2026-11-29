import XCTest
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// A streaming deck's playback rate reaches the capture, so the in-page latency it reports follows the rate.
final class CaptureRateTests: XCTestCase {
    func testInPageLatencyFollowsTheDeckRate() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.latencyFollowsTheRate(box)
    }

    @MainActor
    private static func latencyFollowsTheRate(_ box: Sandbox) throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let taps = try XCTUnwrap(model.engine.windowsTaps)
        taps.capture(for: .a).simulateInPageForTesting()

        // A deck that streams (no local file) at 1x: the 31 ms figure.
        XCTAssertEqual(taps.upstreamLatencySeconds(.a), 0.031, accuracy: 0.0001)

        // The slider rate goes to the helper and to the capture (the model clamps it to 1.5x).
        model.setPlaybackRate(.a, rate: 1.5)
        XCTAssertEqual(taps.playbackRate(for: .a), 1.5, accuracy: 0.0001)
        XCTAssertEqual(taps.upstreamLatencySeconds(.a), 0.031 + 0.0034 * 0.5, accuracy: 0.0001)
        XCTAssertEqual(taps.playbackRate(for: .b), 1, "the other deck is untouched")

        // A pitch bend moves it too, and letting go returns to the base rate.
        model.setPitchBend(.a, deltaRate: -0.25)
        XCTAssertEqual(taps.playbackRate(for: .a), 1.25, accuracy: 0.0001)
        model.setPitchBend(.a, deltaRate: 0)
        XCTAssertEqual(taps.playbackRate(for: .a), 1.5, accuracy: 0.0001)

        // The helper's own report (a 2x pre-scan) is the same funnel: about 34 ms at 2x, back to 31 ms at 1x.
        model.noteCaptureRate(.a, 2)
        XCTAssertEqual(taps.upstreamLatencySeconds(.a), 0.034, accuracy: 0.0005, "34 ms at 2x (the measured figure is rounded)")
        model.noteCaptureRate(.a, 1)
        XCTAssertEqual(taps.upstreamLatencySeconds(.a), 0.031, accuracy: 0.0001)

        // The engine's figure carries it: upstream plus the reader's steady backlog.
        let backlog = model.engine.captureLatencySeconds(for: .a) - taps.upstreamLatencySeconds(.a)
        model.noteCaptureRate(.a, 2)
        XCTAssertEqual(model.engine.captureLatencySeconds(for: .a), 0.031 + 0.0034 + backlog, accuracy: 0.0001)
    }

    func testALocalDeckLeavesTheCaptureRateAlone() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeClickTrack(named: "local", bpm: 120, seconds: 6, in: box.directory)
        try await Self.localDeckLeavesIt(box, url)
    }

    @MainActor
    private static func localDeckLeavesIt(_ box: Sandbox, _ url: URL) throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        model.setPlaybackRate(.a, rate: 1.2)
        XCTAssertEqual(try XCTUnwrap(model.engine.windowsTaps).playbackRate(for: .a), 1)
    }
}
