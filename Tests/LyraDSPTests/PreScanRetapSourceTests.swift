import XCTest
import LyraCore

// The pre-scan test that reads the Mac app's source (the rest of PreScanTests is in Core's LyraDSPCoreTests).
final class PreScanRetapTests: XCTestCase {
    /// Every re-tap (relock, the tap watchdog, a changed audio process) goes through the one handshake, and it quiets
    /// the scan before it touches the tap (LyraApp is not importable from tests: the source is read as text).
    func testEveryRetapQuietsTheScanFirst() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/LyraApp/State/StudioViewModel.swift"),
                                encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private func performSingleDeckHandshake(_ deck: DeckID) async {"))
        let body = String(source[start.upperBound...].prefix(900))
        let quiet = try XCTUnwrap(body.range(of: "await preScanQuietBeforeRetap(deck)"))
        let pulse = try XCTUnwrap(body.range(of: ".pulseAudioHandshake("))
        XCTAssertLessThan(quiet.lowerBound, pulse.lowerBound, "quieted before the pulse and the re-attach")
        XCTAssertEqual(source.components(separatedBy: "engine.attachProcessTap(").count - 1, 1,
                       "the handshake is the only place a deck's tap is attached")
    }
}
