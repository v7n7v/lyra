import XCTest
import Foundation
@testable import LyraCore

/// The Learn Lyra lessons after the console overhaul (plans C6, W6 and K6): the AI DJ replaces Autopilot in every card,
/// the moved controls are named where they live now, the new waveform and crate lessons exist, every spotlight anchor is
/// tagged by a view, and every demo path the app has to perform exists. The Lite crate's pure rules are here too.
@MainActor
final class TutorialOverhaulLessonsTests: XCTestCase {
    private let lessons = TutorialCatalog.lessons

    // MARK: Helpers

    private func allSteps() -> [(lesson: TutorialLesson, step: TutorialStep)] {
        lessons.flatMap { lesson in lesson.steps.map { (lesson, $0) } }
    }

    private func lesson(_ id: String) -> TutorialLesson { TutorialCatalog.lesson(id: id)! }

    private func step(_ lessonID: String, _ stepID: String) -> TutorialStep {
        lesson(lessonID).steps.first { $0.id == stepID }!
    }

    /// Every piece of text the learner reads or hears in a step.
    private func texts(_ step: TutorialStep) -> [String] {
        var result = [step.title, step.body]
        if let goal = step.goal { result.append(goal.instruction) }
        for case .caption(let text) in step.setup + step.demo { result.append(text) }
        return result
    }

    private func anchors(of step: TutorialStep) -> [TutorialAnchor] {
        var result: [TutorialAnchor] = []
        if let anchor = step.anchor { result.append(anchor) }
        for case .spotlight(let anchor) in step.setup + step.demo { result.append(anchor) }
        return result
    }

    /// The case name of an anchor ("deckCard" for `.deckCard(.a)`).
    private func caseName(_ anchor: TutorialAnchor) -> String {
        let text = String(describing: anchor)
        return String(text.prefix { $0 != "(" })
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The Swift files under `folders` (paths relative to the repository root).
    private func swiftFiles(in folders: [String]) -> [URL] {
        var urls: [URL] = []
        for folder in folders {
            let root = repoRoot.appendingPathComponent(folder, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "swift" { urls.append(url) }
        }
        return urls
    }

    /// Every anchor case the views in `urls` tag (`.tutorialAnchor(.name…)` and `.tutorialAnchorIf(…, .name…)`).
    private func taggedAnchorNames(in urls: [URL]) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"tutorialAnchor(?:If)?\((?:[^,()]+,\s*)?\.(\w+)"#)
        var names = Set<String>()
        for url in urls {
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { names.insert(String(text[range])) }
            }
        }
        return names
    }

    // MARK: AI DJ replaces Autopilot

    func testNoLessonTextTalksAboutAutopilotAnyMore() {
        for (lesson, step) in allSteps() {
            for text in texts(step) {
                XCTAssertFalse(text.contains("Autopilot"), "\(lesson.id)/\(step.id): \(text)")
                XCTAssertFalse(text.contains("AUTO "), "\(lesson.id)/\(step.id): \(text)")
                XCTAssertFalse(text.contains("Keep playing"), "\(lesson.id)/\(step.id): \(text)")
                XCTAssertFalse(text.contains("Press Start"), "\(lesson.id)/\(step.id): \(text)")
            }
        }
        for lesson in lessons {
            XCTAssertFalse(lesson.title.contains("Autopilot"), lesson.id)
            XCTAssertFalse(lesson.summary.contains("Autopilot"), lesson.id)
        }
    }

    func testLessonsTurnTheAIDJOnWithTheAIDJAction() {
        // `.setAutopilot` stays in the contract as the old name; the catalog speaks AI DJ.
        for (lesson, step) in allSteps() {
            for action in step.setup + step.demo {
                if case .setAutopilot = action { XCTFail("\(lesson.id)/\(step.id) uses the old action name") }
            }
        }
        let start = step("lite-autopilot", "start")
        XCTAssertTrue(start.demo.contains(.setAIDJ(true)))
        XCTAssertEqual(start.goal?.kind, .autopilotStarted)
        XCTAssertEqual(start.goal?.instruction, "Press the AI DJ key")
        XCTAssertEqual(start.anchor, .liteAutopilot)
    }

    func testTheLiteLessonsKeepTheirIDsSoProgressSurvives() {
        // Finished lessons are stored by id: the renamed lessons keep the old ids.
        XCTAssertEqual(lesson("lite-autopilot").title, "Let Lyra DJ")
        XCTAssertEqual(lesson("adv-autopilot").title, "AI DJ, advanced")
        XCTAssertEqual(lesson("adv-set-list").title, "Up next and the queue")
        XCTAssertEqual(lesson("lite-autopilot").steps.map(\.id), ["meet", "queue", "keep-playing", "start", "stop"])
    }

    func testTheLiteAIDJLessonCoversTheQueueAndWhenItEnds() {
        let queue = step("lite-autopilot", "queue")
        XCTAssertEqual(queue.anchor, .crateSongTable)
        XCTAssertEqual(queue.goal?.kind, .queued)
        let ends = step("lite-autopilot", "keep-playing")
        XCTAssertEqual(ends.goal?.kind, .keepPlayingChanged)
        XCTAssertTrue(ends.body.contains("keeps going"))
        XCTAssertTrue(ends.body.contains("make it stop"))
        // The Lite crate shows Up next, so the line is on screen once the crate is open.
        XCTAssertTrue(ends.setup.contains(.setCrateOpen(true)))
    }

    func testTheCrossfaderLessonHandsBlendsToTheAIDJ() {
        let ai = step("lite-crossfader", "ai-dj")
        XCTAssertEqual(ai.title, "The AI DJ does it for you")
        XCTAssertTrue(ai.body.contains("AI DJ"))
    }

    func testTempoFixLessonsNameTheNewControls() {
        // Advanced: long-press the BPM; Lite keeps its two keys.
        let fix = step("adv-decks", "tempo-fix")
        XCTAssertTrue(fix.body.contains("Long-press the BPM"))
        XCTAssertEqual(fix.anchor, .deckTempoFix(.a))
        XCTAssertTrue(fix.goal?.instruction.contains("Long-press") ?? false)
        let why = step("lite-tempo-fix", "why")
        XCTAssertTrue(why.body.contains("AI DJ"))
    }

    func testTheAdvancedAIDJLessonPointsAtTheRealControls() {
        let lesson = lesson("adv-autopilot")
        XCTAssertEqual(lesson.steps.map(\.id), ["strip", "setup", "bars", "tempo-mode", "style", "watch", "mix-now", "streaming-cuts"])
        XCTAssertEqual(step("adv-autopilot", "strip").anchor, .aiDJKey)
        XCTAssertTrue(anchors(of: step("adv-autopilot", "strip")).contains(.aiDJSkip))
        // The setup lives in a popover, so its steps point at the header key that opens it.
        for id in ["setup", "bars", "tempo-mode", "style"] {
            XCTAssertEqual(step("adv-autopilot", id).anchor, .aiDJHeaderKey, id)
        }
        XCTAssertEqual(step("adv-autopilot", "mix-now").anchor, .mixNow)
        XCTAssertEqual(step("adv-cues", "autopilot-obeys").anchor, .aiDJKey)
    }

    func testTheEffectsLessonUsesTheEffectKeyAndMoves() {
        let rack = step("adv-effects", "rack")
        XCTAssertEqual(rack.anchor, .deckEffectKey(.a))
        XCTAssertTrue(rack.body.contains("effect key"))
        XCTAssertTrue(step("adv-effects", "xy-pad").body.contains("effect key"))
        XCTAssertEqual(step("adv-effects", "xy-pad").anchor, .deckEffectKey(.a))
        let moves = step("adv-effects", "stunts")
        XCTAssertEqual(moves.title, "One-tap moves")
        XCTAssertTrue(moves.body.contains("click it to flip"))
    }

    func testTheCurveStepSaysRightClick() {
        let curve = step("adv-mixer", "curve")
        XCTAssertTrue(curve.body.contains("Right-click the crossfader"))
        XCTAssertTrue(curve.goal?.instruction.contains("Right-click") ?? false)
    }

    // MARK: The ⋯ menu

    func testMovedHeaderControlsAreNamedInTheMenu() {
        // Mode switch, learn, settings and routing moved into the ⋯ menu; their anchors sit on the menu button.
        for (lessonID, stepID) in [("welcome", "two-consoles"), ("welcome", "learn-button"), ("welcome", "settings"),
                                   ("adv-outputs", "routing"), ("adv-outputs", "midi")] {
            XCTAssertTrue(step(lessonID, stepID).body.contains("⋯"), "\(lessonID)/\(stepID)")
        }
        XCTAssertEqual(step("welcome", "two-consoles").anchor, .modeSwitch)
        XCTAssertEqual(step("welcome", "learn-button").anchor, .learnButton)
        XCTAssertEqual(step("welcome", "settings").anchor, .settingsButton)
        XCTAssertEqual(step("adv-outputs", "routing").anchor, .routingButton)
        XCTAssertTrue(step("welcome", "two-consoles").body.contains("the AI DJ"))
    }

    func testTheWelcomeLessonIntroducesTheHeaderAIDJKeyAndStrip() {
        let intro = step("welcome", "ai-dj")
        XCTAssertEqual(intro.anchor, .aiDJHeaderKey)
        XCTAssertTrue(anchors(of: intro).contains(.headerStatusStrip))
        XCTAssertEqual(TutorialAnchor.aiDJHeaderKey.console, .both)
        XCTAssertEqual(TutorialAnchor.headerStatusStrip.console, .both)
    }

    // MARK: Reading the waveforms

    func testReadingTheWaveformsIsAnAdvancedLessonAfterTheDecks() {
        let waveforms = lesson("adv-waveforms")
        XCTAssertEqual(waveforms.title, "Reading the waveforms")
        XCTAssertEqual(waveforms.console, .advanced)
        XCTAssertEqual(waveforms.steps.map(\.id), ["colours", "lanes", "bars", "zoom", "mix-window", "overview"])
        let ids = lessons.map(\.id)
        XCTAssertEqual(ids.firstIndex(of: "adv-waveforms"), ids.firstIndex(of: "adv-decks")! + 1)
    }

    func testTheWaveformCardsDescribeTheRealColoursAndMarks() {
        let colours = step("adv-waveforms", "colours")
        for word in ["red is bass", "green the middle", "blue the highs", "white"] {
            XCTAssertTrue(colours.body.contains(word), word)
        }
        XCTAssertTrue(step("adv-waveforms", "bars").body.contains("bar numbers"))
        XCTAssertTrue(step("adv-waveforms", "mix-window").body.contains("MIX 16 BARS"))
        XCTAssertEqual(step("adv-waveforms", "mix-window").anchor, .waveformMixWindow)
        XCTAssertEqual(step("adv-waveforms", "overview").anchor, .waveformOverview(.a))
        XCTAssertTrue(step("adv-waveforms", "overview").body.contains("magenta"))
    }

    func testTheZoomStepZoomsThroughRealLevelsAndPutsTheDefaultBack() {
        let zoom = step("adv-waveforms", "zoom")
        XCTAssertEqual(zoom.goal?.kind, .waveformZoomed)
        let levels = zoom.demo.compactMap { action -> Int? in
            if case .setWaveformZoom(let bars) = action { return bars }
            return nil
        }
        XCTAssertEqual(levels, [2, 16, 8])
        for bars in levels { XCTAssertTrue([2, 4, 8, 16].contains(bars), "\(bars)") }
        XCTAssertTrue(TutorialAction.setWaveformZoom(bars: 4).isAdvancedOnly)
    }

    func testTheMixWindowDemoRunsAnAIDJBlendFromNearTheEndOfASong() {
        let window = step("adv-waveforms", "mix-window")
        XCTAssertTrue(window.demo.contains(.setAIDJ(true)))
        XCTAssertTrue(window.demo.contains(.setAIDJ(false)), "the demo turns the AI DJ off again")
        XCTAssertTrue(window.setup.contains(.loadSample(sampleID: "lost-utopia", deck: .a, autoPlay: true)))
        let play = window.demo.firstIndex(of: .play(.a))!
        XCTAssertLessThan(play, window.demo.firstIndex(of: .setAIDJ(true))!)
    }

    // MARK: The crate lessons

    func testFindMusicWalksTheNewCrate() {
        let find = lesson("your-music")
        XCTAssertEqual(find.title, "Find music")
        XCTAssertEqual(find.steps.map(\.id), ["crate", "sources", "search", "fit", "load", "local-files", "streaming", "history"])
        XCTAssertEqual(step("your-music", "crate").anchor, .crateCollapsedStrip)
        XCTAssertEqual(step("your-music", "sources").anchor, .crateSources)
        XCTAssertEqual(step("your-music", "search").anchor, .crateSearch)
        XCTAssertEqual(step("your-music", "fit").anchor, .crateSongTable)
    }

    func testTheSearchStepTeachesCommandKAndTypesARealSample() {
        let search = step("your-music", "search")
        XCTAssertTrue(search.title.contains("⌘K"))
        XCTAssertTrue(search.body.contains("⌘K"))
        XCTAssertEqual(search.goal?.kind, .searched)
        let typed = search.demo.compactMap { action -> String? in
            if case .searchCrate(let text) = action { return text }
            return nil
        }
        XCTAssertEqual(typed.count, 2)
        XCTAssertFalse(typed[0].isEmpty)
        XCTAssertEqual(typed[1], "", "the demo clears the field again")
        // The text finds exactly one bundled sample, and the card says which.
        let matches = TutorialSampleLibrary.samples.filter { $0.title.lowercased().contains(typed[0].lowercased()) }
        XCTAssertEqual(matches.map(\.title), ["Flying Temple"])
        // The songs have to be in the library for the search to find them.
        XCTAssertTrue(search.setup.contains { if case .loadSample = $0 { return true }; return false })
    }

    func testTheFitStepExplainsTheLightsAndPlaysADeck() {
        let fit = step("your-music", "fit")
        for word in ["green fits", "amber is close", "grey does not fit", "2 percent"] {
            XCTAssertTrue(fit.body.contains(word), word)
        }
        // The lights compare with the song that plays: the demo plays Deck A, from an audible mixer.
        XCTAssertTrue(fit.demo.contains(.play(.a)))
        XCTAssertTrue(fit.demo.contains(.pause(.a)))
    }

    func testLoadingSongsMentionsTheKeysAndDragging() {
        let load = step("your-music", "load")
        XCTAssertTrue(load.body.contains("A or B key"))
        XCTAssertTrue(load.body.contains("Return adds it to Up next"))
        XCTAssertEqual(load.goal?.kind, .loaded)
    }

    func testBrowseWhileYouMixIsAnAdvancedLesson() {
        let browse = lesson("adv-browse")
        XCTAssertEqual(browse.console, .advanced)
        XCTAssertEqual(browse.steps.map(\.id), ["fold", "drag", "full"])
        let drag = step("adv-browse", "drag")
        XCTAssertTrue(drag.body.contains("waveform lane"))
        XCTAssertTrue(drag.body.contains("Up next"))
        XCTAssertTrue(anchors(of: drag).contains(.waveformLanes))
        XCTAssertEqual(drag.goal?.kind, .loaded)
        XCTAssertTrue(step("adv-browse", "fold").body.contains("fold into one line"))
        XCTAssertTrue(anchors(of: step("adv-browse", "fold")).contains(.foldedDecks))
    }

    func testTheQueueLessonCoversWhenItEnds() {
        let ends = step("adv-set-list", "when-it-ends")
        XCTAssertEqual(ends.anchor, .crateWhenQueueEnds)
        XCTAssertEqual(ends.goal?.kind, .keepPlayingChanged)
        XCTAssertEqual(step("adv-set-list", "smart-order").anchor, .smartOrder)
        XCTAssertEqual(step("adv-set-list", "queue").anchor, .crateSongTable)
    }

    // MARK: Anchors resolve

    func testEveryAnchorALessonUsesIsTaggedByAView() throws {
        let tagged = try taggedAnchorNames(in: swiftFiles(in: ["Sources/LyraApp"]))
        XCTAssertGreaterThan(tagged.count, 40, "the scan found the views' anchors")
        // The Mac teaches its one console; `TutorialCatalog.lessons` belongs to the Windows app.
        for lesson in TutorialCatalog.oneConsole {
            for step in lesson.steps {
                for anchor in anchors(of: step) {
                    XCTAssertTrue(tagged.contains(caseName(anchor)), "\(lesson.id)/\(step.id): no view tags \(anchor)")
                }
            }
        }
    }

    func testTheMacShowsTheOneConsolesLessonsAndItsShortTour() throws {
        let app = swiftFiles(in: ["Sources/LyraApp"])
        XCTAssertFalse(app.isEmpty)
        var oldLists = 0
        for url in app {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("TutorialCatalog.lessons") || text.contains("startTour(for:") { oldLists += 1 }
        }
        XCTAssertEqual(oldLists, 0, "no view starts the old console's lessons or tour")
        let model = try String(contentsOf: repoRoot.appendingPathComponent("Sources/LyraApp/State/StudioViewModel.swift"), encoding: .utf8)
        XCTAssertTrue(model.contains("TutorialSession(lessons: TutorialCatalog.oneConsole)"))
    }

    func testStepsOpenOrCloseTheCrateForTheAnchorsTheyPointAt() {
        // A control in the open crate needs the crate open; the collapsed strip needs it closed; deck and mixer
        // controls need nothing (the console closes the crate for them, see `needsDecksVisible`).
        var checked = 0
        for (lesson, step) in allSteps() {
            var open: Bool?
            func check(_ anchor: TutorialAnchor, _ where_: String) {
                if anchor == .crateCollapsedStrip {
                    XCTAssertEqual(open, false, "\(lesson.id)/\(step.id): \(where_) needs the crate closed")
                    checked += 1
                } else if anchor.isInCrate, anchor != .foldedDecks {
                    XCTAssertEqual(open, true, "\(lesson.id)/\(step.id): \(where_) needs the crate open")
                    checked += 1
                }
            }
            func track(_ action: TutorialAction) {
                switch action {
                case .setCrateOpen(let value): open = value
                case .selectCrateTab, .searchCrate: open = true
                default: break
                }
            }
            step.setup.forEach(track)
            if let anchor = step.anchor { check(anchor, "the step's anchor") }
            for action in step.demo {
                if case .spotlight(let anchor) = action { check(anchor, "a demo spotlight") }
                track(action)
            }
        }
        XCTAssertGreaterThan(checked, 25)
    }

    func testDeckAndMixerAnchorsAreNeverInTheCrateGroup() {
        let samples: [TutorialAnchor] = [
            .deckCard(.a), .deckEffectKey(.b), .mixerEQ(.a), .aiDJKey, .aiDJSkip, .mixNow, .liteAutopilot, .liteDeck(.a),
            .liteUpNext, .performanceBar, .crossfaderCurve,
        ]
        for anchor in samples {
            XCTAssertTrue(anchor.needsDecksVisible, "\(anchor)")
            XCTAssertFalse(anchor.isInCrate, "\(anchor)")
        }
        // The lanes stay on top of the open crate, the folded line carries its own crossfader, the header is always there.
        let always: [TutorialAnchor] = [
            .waveformLanes, .waveformMixWindow, .waveformOverview(.a), .waveformStage, .crossfader, .liteCrossfader,
            .aiDJHeaderKey, .headerMenu, .headerStatusStrip, .modeSwitch, .learnButton, .masterVolume,
        ]
        for anchor in always { XCTAssertFalse(anchor.needsDecksVisible, "\(anchor)") }
        let crate: [TutorialAnchor] = [
            .crate, .crateSearch, .crateSources, .crateSongTable, .crateUpNext, .crateWhenQueueEnds, .smartOrder,
            .queueList, .historyList, .localFiles, .foldedDecks,
        ]
        for anchor in crate {
            XCTAssertTrue(anchor.isInCrate, "\(anchor)")
            XCTAssertFalse(anchor.needsDecksVisible, "\(anchor)")
        }
    }

    // MARK: Demo paths exist

    func testEveryDemoActionIsOneTheAppPerformsWithRealArguments() {
        for (lesson, step) in allSteps() {
            let where_ = "\(lesson.id)/\(step.id)"
            for action in step.setup + step.demo {
                switch action {
                case .searchCrate(let text):
                    XCTAssertLessThanOrEqual(text.count, 60, where_)
                case .setWaveformZoom(let bars):
                    XCTAssertTrue([2, 4, 8, 16].contains(bars), where_)
                case .loadSample(let id, _, _):
                    XCTAssertNotNil(TutorialSampleLibrary.sample(id: id), where_)
                case .queueSamples(let ids):
                    for id in ids { XCTAssertNotNil(TutorialSampleLibrary.sample(id: id), where_) }
                case .setAIDJ, .setAutopilot, .mixNow:
                    // The queue-only run needs something to mix: a song on Deck A, played before the demo turns it on.
                    break
                default: break
                }
            }
        }
    }

    func testDemosThatTurnTheAIDJOnHaveSomethingToMix() {
        var checked = 0
        for (lesson, step) in allSteps() {
            guard step.demo.contains(.setAIDJ(true)) else { continue }
            checked += 1
            let loadsA = (step.setup + step.demo).contains { action in
                if case .loadSample(_, .a, _) = action { return true }
                return false
            }
            XCTAssertTrue(loadsA, "\(lesson.id)/\(step.id): nothing on Deck A for the AI DJ to adopt")
            let queued = (step.setup + step.demo).contains { if case .queueSamples = $0 { return true }; return false }
            XCTAssertTrue(queued, "\(lesson.id)/\(step.id): nothing queued to mix into")
        }
        XCTAssertGreaterThanOrEqual(checked, 4)
    }

    func testStepsWithSearchOrCrateSourcesNeverTouchStreamingSites() {
        // `.selectCrateTab(.streaming)` only shows the site; nothing signs in or searches there.
        for (lesson, step) in allSteps() {
            for action in step.setup + step.demo {
                if case .selectCrateTab(.streaming) = action {
                    XCTAssertEqual(lesson.id, "your-music", "\(lesson.id)/\(step.id)")
                }
            }
        }
    }

    // MARK: Signals and goals

    func testNewSignalsCompleteTheirGoals() {
        XCTAssertTrue(TutorialGoal(.searched, instruction: "Search").isMet(by: TutorialSignal(.searched)))
        XCTAssertFalse(TutorialGoal(.searched, instruction: "Search").isMet(by: TutorialSignal(.crateOpened)))
        XCTAssertTrue(TutorialGoal(.waveformZoomed, instruction: "Zoom").isMet(by: TutorialSignal(.waveformZoomed)))
        XCTAssertTrue(TutorialSignalKind.allCases.contains(.searched))
        XCTAssertTrue(TutorialSignalKind.allCases.contains(.waveformZoomed))
    }

    func testASearchSignalCompletesTheSearchStep() {
        let defaults = UserDefaults(suiteName: "lyra.tests.overhaul.\(UUID().uuidString)")!
        let session = TutorialSession(defaults: defaults)
        session.start(lessonID: "your-music")
        // Walk to the search step by hand.
        while session.currentStep?.id != "search" { session.next() }
        guard case .running(_, _, _, let before, _) = session.state else { return XCTFail("not running") }
        XCTAssertFalse(before)
        session.receive(TutorialSignal(.searched))
        guard case .running(_, _, _, let after, _) = session.state else { return XCTFail("not running") }
        XCTAssertTrue(after)
    }

    // MARK: Narration

    func testNarrationSpellsOutTheNewSymbols() {
        XCTAssertEqual(TutorialNarration.spokenForm("Open the ⋯ menu"), "Open the more menu")
        XCTAssertEqual(TutorialNarration.spokenForm("Press ⌘K"), "Press Command K")
        XCTAssertEqual(TutorialNarration.spokenForm("Press the + key"), "Press the plus key")
        XCTAssertEqual(TutorialNarration.spokenForm("pick ÷2 or ×2"), "pick divided by two or times two")
        XCTAssertTrue(TutorialNarration.spokenForm("The AI DJ key").contains("A I D J"))
    }

    func testNoSpokenLineKeepsASymbolTheVoiceWouldMisread() {
        let forbidden = Set("⋯⌘⇧÷×▸→↔±…")
        for line in TutorialNarration.lines() {
            XCTAssertTrue(line.spoken.filter { forbidden.contains($0) }.isEmpty, "\(line.text) -> \(line.spoken)")
        }
    }

    func testTheNewLessonsAreReadAloud() {
        let lines = Set(TutorialNarration.lines().map(\.text))
        for (lessonID, stepID) in [("adv-waveforms", "colours"), ("adv-browse", "fold"), ("your-music", "search"),
                                   ("welcome", "ai-dj"), ("lite-autopilot", "keep-playing")] {
            XCTAssertTrue(lines.contains(TutorialNarration.normalized(TutorialNarration.stepText(step(lessonID, stepID)))),
                          "\(lessonID)/\(stepID)")
        }
    }

    // MARK: Lite crate rules

    func testTheLiteCrateShowsWhatWasAskedFor() {
        let collapsed = LiteCrateLayout.make(requested: .collapsed)
        XCTAssertTrue(collapsed.showsDecks)
        XCTAssertFalse(collapsed.showsFoldedDecks)
        let browse = LiteCrateLayout.make(requested: .browse)
        XCTAssertFalse(browse.showsDecks)
        XCTAssertTrue(browse.showsFoldedDecks, "Browse folds the decks into one line")
        let full = LiteCrateLayout.make(requested: .full)
        XCTAssertFalse(full.showsDecks)
        XCTAssertFalse(full.showsFoldedDecks, "Full gives the whole height to the crate")
        // A short Advanced window forces Full; Lite has no waveform stage, so a requested Browse stays Browse.
        XCTAssertEqual(browse.state, .browse)
        XCTAssertEqual(CrateBrowseRules.effectiveState(requested: .browse, windowHeight: 840), .full)
    }

    func testTheLiteSongListHasNoWaveformOrEnergyColumn() {
        XCTAssertFalse(LiteCrateLayout.tableColumns.waveform)
        XCTAssertFalse(LiteCrateLayout.tableColumns.energy)
        XCTAssertEqual(LiteCrateLayout.foldedBarHeight, CrateBrowseRules.foldedBarHeight)
    }

    func testTheLiteSourceMenuKeepsEverySourceOfTheSidebar() {
        let crate = Crate(id: UUID(), name: "Warm-up", tracks: [])
        let sections = CrateSidebarBuilder.sections(
            crates: [crate], folders: ["/Users/me/Music/Funk"], counts: CrateSourceCounts(), enabledServices: [.spotify])
        let all = sections.flatMap(\.rows).map(\.source)
        for source: CrateSource in [.searchEverything, .upNext, .history, .aiDJPicks, .library, .crate(crate.id),
                                    .folder("/Users/me/Music/Funk"), .streaming(.youtubeMusic), .streaming(.spotify)] {
            XCTAssertTrue(all.contains(source), "\(source)")
        }
        XCTAssertEqual(LiteCrateSources.title(for: .library, in: sections), "Library")
        XCTAssertEqual(LiteCrateSources.title(for: .crate(crate.id), in: sections), "Warm-up")
        XCTAssertEqual(LiteCrateSources.title(for: .streaming(.spotify), in: sections), "Spotify")
        // A crate that was deleted falls back to the search.
        XCTAssertEqual(LiteCrateSources.title(for: .crate(UUID()), in: sections), "Search everything")
    }

    func testTheLiteSourceMenuShowsCounts() {
        var counts = CrateSourceCounts()
        counts.history = 12
        let sections = CrateSidebarBuilder.sections(crates: [], folders: [], counts: counts, enabledServices: [])
        let history = sections.flatMap(\.rows).first { $0.source == .history }!
        XCTAssertEqual(LiteCrateSources.menuTitle(for: history), "History  12")
        let site = sections.flatMap(\.rows).first { $0.source == .streaming(.youtubeMusic) }!
        XCTAssertEqual(LiteCrateSources.menuTitle(for: site), "YouTube Music", "a site has no count")
    }

    // MARK: Budget

    func testNoLessonRunsLongerThanSevenMinutesOnTheTour() {
        let pacing = TutorialPacing()
        for lesson in lessons {
            var seconds = 0.0
            for step in lesson.steps {
                if step.demo.isEmpty {
                    seconds += pacing.readingSeconds(forBody: step.body)
                } else {
                    seconds += pacing.beforeDemo + step.demo.reduce(0) { $0 + $1.scriptedSeconds } + pacing.afterDemo + 2
                }
            }
            XCTAssertLessThan(seconds / 60, 7, lesson.id)
        }
    }
}
