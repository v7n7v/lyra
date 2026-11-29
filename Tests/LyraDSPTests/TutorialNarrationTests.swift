import XCTest
@testable import LyraCore

// The narration tests that need the Mac app's Assets folder (the rest are in Core's LyraCoreTests).
// Scripts/generate_narration.sh runs `swift test --filter TutorialNarrationTests/testExportLinesForTheGenerator`.
@MainActor
final class TutorialNarrationTests: XCTestCase {
    // MARK: Recordings ship for every line

    /// Fails when a lesson line has no recording: run Scripts/generate_narration.sh after editing lessons.
    func testEveryLineHasARecordingInEveryVoice() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Assets/Narration")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: root.path), "no narration recorded yet")
        var missing: [String] = []
        for voice in TutorialVoice.recorded {
            guard let folder = voice.folder else { continue }
            for line in TutorialNarration.lines() {
                let file = root.appendingPathComponent(folder).appendingPathComponent(line.id + ".m4a")
                if !FileManager.default.fileExists(atPath: file.path) { missing.append("\(folder)/\(line.id): \(line.text)") }
            }
        }
        XCTAssertTrue(missing.isEmpty, "missing recordings (run Scripts/generate_narration.sh):\n" + missing.prefix(10).joined(separator: "\n"))
    }

    /// Used by Scripts/generate_narration.sh: LYRA_NARRATION_EXPORT=<path> writes every line as JSON.
    func testExportLinesForTheGenerator() throws {
        guard let path = ProcessInfo.processInfo.environment["LYRA_NARRATION_EXPORT"], !path.isEmpty else {
            throw XCTSkip("set LYRA_NARRATION_EXPORT to export")
        }
        let data = try JSONEncoder().encode(TutorialNarration.lines())
        try data.write(to: URL(fileURLWithPath: path))
    }
}
