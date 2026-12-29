import XCTest
@testable import LyraCore

// The narration tests that need the Mac app's Assets folder (the rest are in Core's LyraCoreTests).
// Scripts/generate_narration.sh runs `swift test --filter TutorialNarrationTests/testExportLinesForTheGenerator`.
@MainActor
final class TutorialNarrationTests: XCTestCase {
    // MARK: Recordings ship for every line

    private func missingRecordings(of lines: [TutorialNarration.Line]) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Assets/Narration")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: root.path), "no narration recorded yet")
        var missing: [String] = []
        for folder in TutorialVoice.recorded.compactMap(\.folder) {
            for line in lines {
                let file = root.appendingPathComponent(folder).appendingPathComponent(line.id + ".m4a")
                if !FileManager.default.fileExists(atPath: file.path) { missing.append("\(folder)/\(line.id): \(line.text)") }
            }
        }
        return missing
    }

    /// Fails when a lesson line has no recording: run Scripts/generate_narration.sh after editing lessons.
    func testEveryLineHasARecordingInEveryVoice() throws {
        let missing = try missingRecordings(of: TutorialNarration.lines())
        XCTAssertTrue(missing.isEmpty, "missing recordings (run Scripts/generate_narration.sh):\n" + missing.prefix(10).joined(separator: "\n"))
    }

    /// The Mac's own lessons. A line without a recording is shown and not spoken, so this one only says how many wait.
    func testTheOneConsolesLinesThatWaitForTheirRecording() throws {
        let lines = TutorialNarration.lines(for: TutorialCatalog.oneConsole)
        let waiting = Set(try missingRecordings(of: lines).compactMap { $0.split(separator: "/").last?.prefix(16) })
        if !waiting.isEmpty {
            throw XCTSkip("\(waiting.count) of \(lines.count) lines have no voice yet: run Scripts/generate_narration.sh")
        }
    }

    /// Used by Scripts/generate_narration.sh: LYRA_NARRATION_EXPORT=<path> writes every line as JSON.
    func testExportLinesForTheGenerator() throws {
        guard let path = ProcessInfo.processInfo.environment["LYRA_NARRATION_EXPORT"], !path.isEmpty else {
            throw XCTSkip("set LYRA_NARRATION_EXPORT to export")
        }
        // Both catalogs: the generator removes the recording of every line that is not in this list.
        let data = try JSONEncoder().encode(TutorialNarration.lines(for: TutorialCatalog.lessons + TutorialCatalog.oneConsole))
        try data.write(to: URL(fileURLWithPath: path))
    }
}
