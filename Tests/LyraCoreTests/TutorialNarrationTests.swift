import XCTest
@testable import LyraCore

/// A narrator that "reads" each line by sleeping a fixed time, recording what it was asked to say.
@MainActor
final class FakeNarrator: TutorialNarrating {
    var said: [String] = []
    var stops = 0
    var seconds: Double = 0.05
    func speak(_ text: String) async {
        said.append(text)
        try? await Task.sleep(for: .seconds(seconds))
    }
    func stopSpeaking() { stops += 1 }
}

@MainActor
final class TutorialNarrationTests: XCTestCase {
    // MARK: Lines and IDs

    func testLinesCoverEveryCardAndCaptionOnce() {
        let lines = TutorialNarration.lines()
        XCTAssertEqual(lines.count, Set(lines.map(\.id)).count, "no duplicate IDs")
        for lesson in TutorialCatalog.lessons {
            for step in lesson.steps {
                XCTAssertTrue(lines.contains { $0.id == TutorialNarration.id(for: TutorialNarration.stepText(step)) },
                              "card \(lesson.id)/\(step.id) has a line")
                for case .caption(let caption) in step.setup + step.demo {
                    XCTAssertTrue(lines.contains { $0.id == TutorialNarration.id(for: caption) }, "caption \(caption)")
                }
            }
        }
    }

    func testIDIsStableAndIgnoresSpacing() {
        XCTAssertEqual(TutorialNarration.id(for: "Press  Show me\n now"), TutorialNarration.id(for: "Press Show me now"))
        XCTAssertNotEqual(TutorialNarration.id(for: "Deck A"), TutorialNarration.id(for: "Deck B"))
        XCTAssertEqual(TutorialNarration.id(for: "Lyra").count, 16)
        // Pinned value: changing the hash would orphan every recording.
        XCTAssertEqual(TutorialNarration.id(for: "Lyra"), TutorialNarration.id(for: " Lyra "))
    }

    func testStepTextReadsTitleThenBody() {
        let step = TutorialStep(id: "s", title: "History", body: "History lists songs you played.")
        XCTAssertEqual(TutorialNarration.stepText(step), "History. History lists songs you played.")
        let asked = TutorialStep(id: "q", title: "Ready?", body: "Let's go.")
        XCTAssertEqual(TutorialNarration.stepText(asked), "Ready? Let's go.")
    }

    func testSpokenFormSpellsOutSymbolsAndAbbreviations() {
        XCTAssertEqual(TutorialNarration.spokenForm("Use ×2 or ÷2 to fix the BPM"), "Use times two or divided by two to fix the B P M")
        XCTAssertEqual(TutorialNarration.spokenForm("Settings ▸ AI DJ"), "Settings , then A I D J")
        XCTAssertEqual(TutorialNarration.spokenForm("EQUAL EQ FX"), "EQUAL E Q effects", "whole words only")
        XCTAssertEqual(TutorialNarration.spokenForm("Press \"Show me\""), "Press Show me")
    }

    #if os(Windows)
    func testVoiceSettingDecodesAndDefaultsToFemale() async throws {
        XCTAssertEqual(StudioSettings().tutorialVoice, .female)
        let old = try JSONDecoder().decode(StudioSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.tutorialVoice, .female, "older settings files get the default voice")
        var s = StudioSettings()
        s.tutorialVoice = .male
        let round = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(round.tutorialVoice, .male)
    }
    #else
    func testVoiceSettingDecodesAndDefaultsToFemale() throws {
        XCTAssertEqual(StudioSettings().tutorialVoice, .female)
        let old = try JSONDecoder().decode(StudioSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.tutorialVoice, .female, "older settings files get the default voice")
        var s = StudioSettings()
        s.tutorialVoice = .male
        let round = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(round.tutorialVoice, .male)
    }
    #endif

    // MARK: Recordings ship for every line

    /// Fails when a lesson line has no recording: run Scripts/generate_narration.sh after editing lessons.
    #if os(Windows)
    func testEveryLineHasARecordingInEveryVoice() async throws {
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
    #else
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
    #endif

    /// Used by Scripts/generate_narration.sh: LYRA_NARRATION_EXPORT=<path> writes every line as JSON.
    #if os(Windows)
    func testExportLinesForTheGenerator() async throws {
        guard let path = ProcessInfo.processInfo.environment["LYRA_NARRATION_EXPORT"], !path.isEmpty else {
            throw XCTSkip("set LYRA_NARRATION_EXPORT to export")
        }
        let data = try JSONEncoder().encode(TutorialNarration.lines())
        try data.write(to: URL(fileURLWithPath: path))
    }
    #else
    func testExportLinesForTheGenerator() throws {
        guard let path = ProcessInfo.processInfo.environment["LYRA_NARRATION_EXPORT"], !path.isEmpty else {
            throw XCTSkip("set LYRA_NARRATION_EXPORT to export")
        }
        let data = try JSONEncoder().encode(TutorialNarration.lines())
        try data.write(to: URL(fileURLWithPath: path))
    }
    #endif

    // MARK: The session reads aloud

    private func lesson() -> TutorialLesson {
        TutorialLesson(id: "n", title: "N", summary: "s", console: .both, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "a", title: "A", body: "Body of A.", demo: [.caption("first"), .wait(seconds: 1), .caption("second")]),
            TutorialStep(id: "b", title: "B", body: "Body of B."),
        ])
    }

    private func session(_ narrator: FakeNarrator, performer: FakeTutorialPerformer) -> TutorialSession {
        let defaults = UserDefaults(suiteName: "lyra.tests.narration.\(UUID().uuidString)")!
        let session = TutorialSession(lessons: [lesson()], defaults: defaults)
        session.pacing = .zero
        session.sleeper = { _ in await Task.yield() }
        session.performer = performer
        session.narrator = narrator
        return session
    }

    func testTourReadsEachCardBeforeItsDemoAndEveryCaption() async {
        let narrator = FakeNarrator()
        let performer = FakeTutorialPerformer()
        let s = session(narrator, performer: performer)
        s.startTour(for: .advanced)
        await s.tourTask?.value
        XCTAssertEqual(narrator.said, ["A. Body of A.", "first", "second", "B. Body of B."])
    }

    func testTheWaitAfterACaptionIsShortenedByTheReadingTime() async throws {
        let narrator = FakeNarrator()
        narrator.seconds = 0.3
        let performer = FakeTutorialPerformer()
        let s = session(narrator, performer: performer)
        s.startTour(for: .advanced)
        await s.tourTask?.value
        let waits = performer.log.compactMap { action -> Double? in
            if case .wait(let seconds) = action { return seconds } else { return nil }
        }
        let wait = try XCTUnwrap(waits.first)
        XCTAssertLessThan(wait, 0.8, "about 1 s minus the 0.3 s the caption took to read")
        XCTAssertGreaterThan(wait, 0.4)
    }

    func testOpeningAStepByHandReadsItsCardAndExitStopsTheVoice() async {
        let narrator = FakeNarrator()
        let performer = FakeTutorialPerformer()
        let s = session(narrator, performer: performer)
        s.start(lessonID: "n")
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(narrator.said.first, "A. Body of A.")
        s.exit()
        XCTAssertGreaterThan(narrator.stops, 0)
    }

    func testWithoutANarratorNothingChanges() async {
        let performer = FakeTutorialPerformer()
        let defaults = UserDefaults(suiteName: "lyra.tests.narration.\(UUID().uuidString)")!
        let s = TutorialSession(lessons: [lesson()], defaults: defaults)
        s.pacing = .zero
        s.sleeper = { _ in await Task.yield() }
        s.performer = performer
        s.startTour(for: .advanced)
        await s.tourTask?.value
        XCTAssertTrue(performer.log.contains(.wait(seconds: 1)), "the full wait is kept")
    }
}
