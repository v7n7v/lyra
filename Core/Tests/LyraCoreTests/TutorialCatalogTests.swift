import XCTest
@testable import LyraCore

/// Validates the Learn Lyra lessons: ids, samples, the console each lesson may touch, value ranges,
/// the writing rules and the written guide.
@MainActor
final class TutorialCatalogTests: XCTestCase {
    private let lessons = TutorialCatalog.lessons

    private static let expectedIDs = [
        "welcome", "your-music", "lite-autopilot", "lite-mix-now", "lite-tempo-fix", "lite-crossfader",
        "adv-tour", "adv-decks", "adv-waveforms", "adv-cues", "adv-mixer", "adv-effects", "adv-autopilot", "adv-browse",
        "adv-set-list", "adv-outputs",
    ]

    /// Every action of a step (setup and demo).
    private func actions(_ step: TutorialStep) -> [TutorialAction] { step.setup + step.demo }

    private func allSteps() -> [(lesson: TutorialLesson, step: TutorialStep)] {
        lessons.flatMap { lesson in lesson.steps.map { (lesson, $0) } }
    }

    private func anchors(of step: TutorialStep) -> [TutorialAnchor] {
        var result: [TutorialAnchor] = []
        if let anchor = step.anchor { result.append(anchor) }
        for case .spotlight(let anchor) in actions(step) { result.append(anchor) }
        return result
    }

    private func sentenceCount(_ text: String) -> Int {
        var count = 0
        var previous: Character = " "
        for ch in text {
            if (previous == "." || previous == "!" || previous == "?"), ch == " " { count += 1 }
            previous = ch
        }
        if let last = text.last, ".!?".contains(last) { count += 1 }
        return count
    }

    // MARK: Structure

    func testAllLessonsArePresentInOrder() {
        XCTAssertEqual(lessons.map(\.id), Self.expectedIDs)
    }

    func testLessonAndStepIDsAreUniqueAndSafeInFileNames() {
        XCTAssertEqual(Set(lessons.map(\.id)).count, lessons.count)
        let valid = try! NSRegularExpression(pattern: "^[a-z0-9]+(-[a-z0-9]+)*$")
        func isValid(_ id: String) -> Bool {
            valid.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
        }
        for lesson in lessons {
            XCTAssertTrue(isValid(lesson.id), lesson.id)
            XCTAssertEqual(Set(lesson.steps.map(\.id)).count, lesson.steps.count, "duplicate step id in \(lesson.id)")
            for step in lesson.steps {
                XCTAssertTrue(isValid(step.id), "\(lesson.id)/\(step.id)")
            }
        }
    }

    func testEveryLessonHasThreeToEightStepsAndMetadata() {
        for lesson in lessons {
            XCTAssertTrue((3...8).contains(lesson.steps.count), "\(lesson.id) has \(lesson.steps.count) steps")
            XCTAssertFalse(lesson.title.isEmpty)
            XCTAssertFalse(lesson.summary.isEmpty)
            XCTAssertFalse(lesson.symbol.isEmpty)
            XCTAssertTrue((1...15).contains(lesson.minutes), lesson.id)
        }
    }

    func testConsolesMatchTheLessonIDs() {
        for lesson in lessons {
            switch lesson.id {
            case "welcome", "your-music": XCTAssertEqual(lesson.console, .both, lesson.id)
            case let id where id.hasPrefix("lite-"): XCTAssertEqual(lesson.console, .lite, lesson.id)
            case let id where id.hasPrefix("adv-"): XCTAssertEqual(lesson.console, .advanced, lesson.id)
            default: XCTFail("unexpected lesson \(lesson.id)")
            }
        }
        XCTAssertEqual(lessons.filter { $0.console == .both }.count, 2)
    }

    func testLessonLookup() {
        XCTAssertEqual(TutorialCatalog.lesson(id: "adv-mixer")?.title, "The mixer")
        XCTAssertNil(TutorialCatalog.lesson(id: "nope"))
    }

    // MARK: Samples

    func testEverySampleIDExists() {
        for (lesson, step) in allSteps() {
            for action in actions(step) {
                switch action {
                case .loadSample(let id, _, _):
                    XCTAssertNotNil(TutorialSampleLibrary.sample(id: id), "\(lesson.id)/\(step.id): \(id)")
                case .queueSamples(let ids):
                    XCTAssertFalse(ids.isEmpty)
                    for id in ids { XCTAssertNotNil(TutorialSampleLibrary.sample(id: id), "\(lesson.id)/\(step.id): \(id)") }
                default: break
                }
            }
        }
    }

    func testSamplesAreUsedRealistically() {
        var used: Set<String> = []
        for (_, step) in allSteps() {
            for action in actions(step) {
                if case .loadSample(let id, _, _) = action { used.insert(id) }
                if case .queueSamples(let ids) = action { used.formUnion(ids) }
            }
        }
        XCTAssertEqual(used, Set(TutorialSampleLibrary.samples.map(\.id)), "every sample song is used somewhere")
        // The headline demos: Sync 122 -> 128, and Glory Days (Lyra reads 92, it really runs at 184) -> x2 -> 184.
        let decks = TutorialCatalog.lesson(id: "adv-decks")!
        let sync = decks.steps.first { $0.id == "sync" }!
        XCTAssertTrue(sync.setup.contains(.loadSample(sampleID: "starting-over", deck: .a, autoPlay: false)))
        XCTAssertTrue(sync.setup.contains(.loadSample(sampleID: "flying-temple", deck: .b, autoPlay: false)))
        XCTAssertTrue(sync.demo.contains(.sync(.a)))
        XCTAssertEqual(TutorialSampleLibrary.sample(id: "starting-over")?.bpm, 122)
        XCTAssertEqual(TutorialSampleLibrary.sample(id: "flying-temple")?.bpm, 128)
        let liteFix = TutorialCatalog.lesson(id: "lite-tempo-fix")!
        XCTAssertTrue(liteFix.steps.contains { $0.demo.contains(.setTempoMultiplier(.a, 2)) })
        XCTAssertFalse(liteFix.steps.contains { $0.demo.contains(.setTempoMultiplier(.a, 0.5)) }, "Lyra reads Glory Days at 92, so /2 would give 46")
        let decksFix = decks.steps.first { $0.id == "tempo-fix" }!
        XCTAssertTrue(decksFix.demo.contains(.setTempoMultiplier(.a, 2)))
        XCTAssertFalse(decksFix.demo.contains(.setTempoMultiplier(.a, 0.5)))
        XCTAssertEqual(TutorialSampleLibrary.sample(id: "glory-days")?.bpm, 184)
    }

    func testAutopilotBlendDemosStartNearTheEndOfASong() {
        for (lessonID, stepID) in [("lite-autopilot", "start"), ("adv-autopilot", "watch")] {
            let step = TutorialCatalog.lesson(id: lessonID)!.steps.first { $0.id == stepID }!
            XCTAssertTrue(step.demo.contains(.setAIDJ(true)))
            // Deck A is already playing when the AI DJ starts, so it adopts that song.
            XCTAssertTrue(step.setup.contains(.loadSample(sampleID: "lost-utopia", deck: .a, autoPlay: true)), "\(lessonID)/\(stepID)")
            let seeks = step.setup.compactMap { action -> Double? in
                if case .seek(_, let seconds) = action { return seconds }
                return nil
            }
            let length = TutorialSampleLibrary.sample(id: "lost-utopia")!.durationSeconds
            XCTAssertEqual(seeks.count, 1)
            let remaining = length - (seeks.first ?? 0)
            XCTAssertTrue((35...40).contains(remaining), "\(lessonID)/\(stepID): \(remaining) s left")
        }
    }

    func testDeckAPlaysBeforeAutopilotStartsInEveryDemo() {
        // Autopilot with nothing playing loads the queue head onto Deck A, so Deck A must already be playing.
        var checked = 0
        for (lesson, step) in allSteps() {
            guard let start = step.demo.firstIndex(of: .setAIDJ(true)),
                  let play = step.demo.firstIndex(of: .play(.a)) else { continue }
            checked += 1
            XCTAssertLessThan(play, start, "\(lesson.id)/\(step.id): .play(.a) must come before .setAIDJ(true)")
        }
        XCTAssertGreaterThanOrEqual(checked, 3)
    }

    func testDemosThatPlayDeckAStartFromAnAudibleCrossfader() {
        // A blend leaves the crossfader on the incoming deck, so every step that plays Deck A puts it back first.
        var checked = 0
        for (lesson, step) in allSteps() where step.demo.contains(.play(.a)) {
            checked += 1
            var position: Double?
            for action in step.setup + step.demo {
                if case .glideCrossfader(let to, _) = action { position = to }
                if action == .play(.a) { break }
            }
            XCTAssertNotNil(position, "\(lesson.id)/\(step.id): no crossfader glide before .play(.a)")
            XCTAssertLessThanOrEqual(position ?? 1, 0, "\(lesson.id)/\(step.id): crossfader not on Deck A before .play(.a)")
        }
        XCTAssertGreaterThanOrEqual(checked, 15)
    }

    func testTempoFixLessonsMatchWhatLyraReadsForGloryDays() {
        // Lyra's BPM search tops out below 184, so Glory Days reads about 92: x2 makes it 184, never /2.
        for (lessonID, stepID) in [("lite-tempo-fix", "reading"), ("lite-tempo-fix", "double"), ("adv-decks", "tempo-fix")] {
            let step = TutorialCatalog.lesson(id: lessonID)!.steps.first { $0.id == stepID }!
            let text = step.body + step.demo.compactMap { action -> String? in
                if case .caption(let caption) = action { return caption }
                return nil
            }.joined(separator: " ")
            XCTAssertTrue(text.contains("92"), "\(lessonID)/\(stepID)")
            XCTAssertFalse(text.contains("reads about 184"), "\(lessonID)/\(stepID)")
        }
        // Every goal must be doable from the state its own setup leaves.
        let double = TutorialCatalog.lesson(id: "lite-tempo-fix")!.steps.first { $0.id == "double" }!
        XCTAssertTrue(double.setup.contains(.setTempoMultiplier(.a, 1)))
        XCTAssertTrue(double.goal?.instruction.contains("×2") ?? false)
        let half = TutorialCatalog.lesson(id: "lite-tempo-fix")!.steps.first { $0.id == "half" }!
        XCTAssertNil(half.goal)
    }

    func testDemosNeverChangeSettingsTheLessonDoesNotRestore() {
        // Keep playing and the crossfader curve are not saved and restored by the app, so demos leave them alone.
        for (lesson, step) in allSteps() {
            for action in actions(step) {
                switch action {
                case .setKeepPlaying, .setCrossfaderCurve:
                    XCTFail("\(lesson.id)/\(step.id) changes a setting nothing restores: \(action)")
                default: break
                }
            }
        }
    }

    func testCardsDescribeTheRealInterface() {
        let midi = TutorialCatalog.lesson(id: "adv-outputs")!.steps.first { $0.id == "midi" }!
        XCTAssertEqual(midi.anchor, .routingButton)
        XCTAssertTrue(midi.body.contains("Audio routing"))
        XCTAssertFalse(midi.body.contains("In Settings"))
        let settings = TutorialCatalog.lesson(id: "welcome")!.steps.first { $0.id == "settings" }!
        XCTAssertFalse(settings.body.lowercased().contains("theme"))
        // The song list has A and B keys on a row and songs can be dragged onto a deck.
        let load = TutorialCatalog.lesson(id: "your-music")!.steps.first { $0.id == "load" }!
        XCTAssertTrue(load.body.contains("A or B key"))
        XCTAssertTrue(load.body.lowercased().contains("drag"))
        for (lessonID, stepID) in [("lite-autopilot", "queue"), ("adv-set-list", "queue")] {
            let step = TutorialCatalog.lesson(id: lessonID)!.steps.first { $0.id == stepID }!
            XCTAssertTrue(step.goal?.instruction.contains("+ key") ?? false, lessonID)
        }
        // "When the queue ends" replaced Keep playing: the AI DJ keeps going with similar songs (owner decision).
        let keep = TutorialCatalog.lesson(id: "lite-autopilot")!.steps.first { $0.id == "keep-playing" }!
        XCTAssertEqual(keep.title, "When the queue ends")
        XCTAssertTrue(keep.body.contains("keeps going"))
        XCTAssertEqual(keep.anchor, .crateWhenQueueEnds)
    }

    func testEffectsCardsNameTheRealControls() {
        // The effect key's main area switches the effect on and off, its arrow opens the menu, and the knob is labelled WET.
        let effects = TutorialCatalog.lesson(id: "adv-effects")!
        let rack = effects.steps.first { $0.id == "rack" }!
        XCTAssertTrue(rack.body.contains("switch the effect on or off"))
        XCTAssertTrue(rack.body.contains("arrow"))
        XCTAssertFalse(rack.body.contains("FX ON"), "there is no FX ON key any more")
        XCTAssertTrue(rack.demo.contains { if case .caption(let c) = $0 { return c.contains("switching it on") }; return false })
        XCTAssertTrue(rack.goal?.instruction.contains("effect key") ?? false)
        let wet = effects.steps.first { $0.id == "wet" }!
        XCTAssertTrue(wet.body.contains("WET"))
        XCTAssertTrue(wet.goal?.instruction.contains("WET") ?? false)
        let pad = effects.steps.first { $0.id == "xy-pad" }!
        XCTAssertTrue(pad.body.contains("XY Pad"), "the pad is behind the FX | XY Pad switch")
    }

    func testListGoalsHaveSongsInTheListFromTheirOwnSetup() {
        // On a fresh install Local Files is empty: a goal that needs a song in the list loads the samples
        // (which adds them to Local Files) in its own setup.
        var checked = 0
        for (lesson, step) in allSteps() {
            guard let goal = step.goal, goal.kind == .loaded || goal.kind == .queued else { continue }
            checked += 1
            let loadsSample = step.setup.contains { if case .loadSample = $0 { return true }; return false }
            XCTAssertTrue(loadsSample, "\(lesson.id)/\(step.id): the list may be empty")
            XCTAssertTrue(step.setup.contains(.selectCrateTab(.localFiles)), "\(lesson.id)/\(step.id): show the list")
        }
        XCTAssertGreaterThanOrEqual(checked, 3)
    }

    func testDemosThatSlideToDeckBHaveDeckBPlaying() {
        // Sliding the crossfader to B is silent unless Deck B plays (in the setup or earlier in the demo).
        for (lesson, step) in allSteps() {
            var bPlaying = step.setup.contains(.play(.b)) || step.setup.contains {
                if case .loadSample(_, .b, true) = $0 { return true }; return false
            }
            for action in step.demo {
                if action == .play(.b) { bPlaying = true }
                if case .loadSample(_, .b, true) = action { bPlaying = true }
                if case .mixNow = action { break }
                if case .setAIDJ(true) = action { break }
                if case .glideCrossfader(let to, _) = action, to > 0.5 {
                    XCTAssertTrue(bPlaying, "\(lesson.id)/\(step.id): slides to Deck B but Deck B isn't playing")
                    break
                }
            }
        }
    }

    func testAdvancedLessonsNeverMentionAStartButtonForAutopilot() {
        // The Advanced console turns the AI DJ on and off with the AI DJ key; "Start" exists nowhere any more.
        for (lesson, step) in allSteps() where lesson.console == .advanced {
            var texts = [step.title, step.body]
            if let goal = step.goal { texts.append(goal.instruction) }
            for case .caption(let text) in actions(step) { texts.append(text) }
            for text in texts {
                XCTAssertFalse(text.contains("Start and Stop"), "\(lesson.id)/\(step.id): \(text)")
                XCTAssertFalse(text.contains("Press Start"), "\(lesson.id)/\(step.id): \(text)")
                XCTAssertFalse(text.contains("pressing Start"), "\(lesson.id)/\(step.id): \(text)")
            }
            if let goal = step.goal, goal.kind == .autopilotStarted {
                XCTAssertTrue(goal.instruction.contains("AI DJ"), "\(lesson.id)/\(step.id)")
            }
        }
    }

    // MARK: Console rules

    func testLiteAndSharedLessonsOnlyUseAnchorsAndActionsLiteShows() {
        for (lesson, step) in allSteps() where lesson.console != .advanced {
            for anchor in anchors(of: step) {
                XCTAssertTrue(anchor.console == .both || anchor.console == lesson.console,
                              "\(lesson.id)/\(step.id) uses \(anchor), which \(lesson.console) does not show")
                XCTAssertNotEqual(anchor.console, .advanced, "\(lesson.id)/\(step.id): \(anchor)")
            }
            for action in actions(step) {
                XCTAssertFalse(action.isAdvancedOnly, "\(lesson.id)/\(step.id) uses an Advanced-only action: \(action)")
                if let console = action.impliedConsoleAction {
                    XCTAssertTrue(InterfaceModePresentation.isAllowed(console, in: .lite),
                                  "\(lesson.id)/\(step.id): \(action) is hidden in Lite")
                }
                if case .setInterfaceMode = action { XCTFail("\(lesson.id)/\(step.id) switches console") }
            }
        }
    }

    func testBothLessonsOnlyUseSharedAnchors() {
        for lesson in lessons where lesson.console == .both {
            for step in lesson.steps {
                for anchor in anchors(of: step) {
                    XCTAssertEqual(anchor.console, .both, "\(lesson.id)/\(step.id): \(anchor)")
                }
            }
        }
    }

    func testAdvancedLessonsDoNotUseLiteOnlyAnchors() {
        for lesson in lessons where lesson.console == .advanced {
            for step in lesson.steps {
                for anchor in anchors(of: step) {
                    XCTAssertNotEqual(anchor.console, .lite, "\(lesson.id)/\(step.id): \(anchor)")
                }
            }
        }
    }

    func testAnchorConsoleTableCoversTheLiteHiddenControls() {
        XCTAssertEqual(TutorialAnchor.deckHotCues(.a).console, .advanced)
        XCTAssertEqual(TutorialAnchor.xyPad.console, .advanced)
        XCTAssertEqual(TutorialAnchor.liteMixNow.console, .lite)
        XCTAssertEqual(TutorialAnchor.crate.console, .both)
        XCTAssertTrue(TutorialAction.stunt(.a, .bassDrop).isAdvancedOnly)
        XCTAssertTrue(TutorialAction.glideEQ(.a, band: .low, to: 0, seconds: 1).isAdvancedOnly)
        XCTAssertTrue(TutorialAction.tapTempo(.a, taps: 4).isAdvancedOnly)
        XCTAssertFalse(TutorialAction.mixNow.isAdvancedOnly)
        XCTAssertFalse(TutorialAction.setLiteStyle(.cut).isAdvancedOnly)
    }

    // MARK: Safety for the learner's data

    func testLessonsNeverClearTheQueue() {
        for (lesson, step) in allSteps() {
            XCTAssertFalse(actions(step).contains(.clearQueue), "\(lesson.id)/\(step.id) clears the queue")
        }
    }

    func testCuesAndMixPointsAreOnlyTouchedOnLoadedSamples() {
        for (lesson, step) in allSteps() {
            var loaded: Set<DeckID> = []
            for action in actions(step) {
                switch action {
                case .loadSample(_, let deck, _): loaded.insert(deck)
                case .setHotCue(let deck, _), .triggerHotCue(let deck, _), .clearHotCue(let deck, _),
                     .setMixPointHere(let deck, _), .clearMixPoints(let deck):
                    XCTAssertTrue(loaded.contains(deck), "\(lesson.id)/\(step.id) edits cues on a deck it did not load a sample on")
                default: break
                }
            }
        }
    }

    func testSetupHasNoPresentationActions() {
        for (lesson, step) in allSteps() {
            for action in step.setup {
                switch action {
                case .caption, .spotlight:
                    XCTFail("\(lesson.id)/\(step.id): setup runs silently")
                default: break
                }
            }
        }
    }

    func testStreamingIsNeverAutomated() {
        // The action set has no sign-in or search actions; the streaming lessons only show the crate tab.
        let streaming = TutorialCatalog.lesson(id: "your-music")!.steps.first { $0.id == "streaming" }!
        XCTAssertTrue(streaming.body.contains("never signs in"))
        XCTAssertTrue(streaming.demo.allSatisfy { action in
            switch action {
            case .caption, .spotlight, .wait: return true
            default: return false
            }
        }, "the streaming step only points at controls")
    }

    // MARK: Value ranges

    func testActionValuesAreInRange() {
        let maxSeek = TutorialSampleLibrary.samples.map(\.durationSeconds).max() ?? 0
        for (lesson, step) in allSteps() {
            let where_ = "\(lesson.id)/\(step.id)"
            for action in actions(step) {
                switch action {
                case .glideCrossfader(let to, let seconds):
                    XCTAssertTrue((-1.0...1.0).contains(to), where_)
                    XCTAssertTrue((0.1...20).contains(seconds), where_)
                case .glideChannelFader(_, let to, let seconds):
                    XCTAssertTrue((0.0...1.0).contains(to), where_)
                    XCTAssertTrue((0.1...20).contains(seconds), where_)
                case .glideEQ(_, _, let to, let seconds):
                    XCTAssertTrue((0.0...2.0).contains(to), where_)
                    XCTAssertTrue((0.1...20).contains(seconds), where_)
                case .glideFilter(_, let to, let seconds):
                    XCTAssertTrue((-1.0...1.0).contains(to), where_)
                    XCTAssertTrue((0.1...20).contains(seconds), where_)
                case .glideFXWet(_, let to, let seconds):
                    XCTAssertTrue((0.0...1.0).contains(to), where_)
                    XCTAssertTrue((0.1...20).contains(seconds), where_)
                case .setTempoMultiplier(_, let multiplier):
                    XCTAssertTrue([0.5, 1.0, 2.0].contains(multiplier), where_)
                case .setTransitionBars(let bars):
                    XCTAssertTrue([2, 4, 8, 16].contains(bars), where_)
                case .setHotCue(_, let slot), .triggerHotCue(_, let slot), .clearHotCue(_, let slot), .selectFX(_, let slot):
                    XCTAssertTrue((0...3).contains(slot), where_)
                case .seek(_, let seconds):
                    XCTAssertTrue((0.0...maxSeek).contains(seconds), "\(where_): seek \(seconds)")
                case .wait(let seconds):
                    XCTAssertTrue((0.5...30).contains(seconds), where_)
                case .tapTempo(_, let taps):
                    XCTAssertTrue((4...16).contains(taps), where_)
                case .nudgeBPM(_, let by):
                    XCTAssertTrue(abs(by) <= 2, where_)
                default: break
                }
            }
        }
    }

    func testSeeksStayInsideTheSampleLoadedOnThatDeck() {
        for (lesson, step) in allSteps() {
            var onDeck: [DeckID: String] = [:]
            for action in actions(step) {
                if case .loadSample(let id, let deck, _) = action { onDeck[deck] = id }
                if case .seek(let deck, let seconds) = action, let id = onDeck[deck],
                   let sample = TutorialSampleLibrary.sample(id: id) {
                    XCTAssertLessThan(seconds, sample.durationSeconds - 5, "\(lesson.id)/\(step.id): seek \(seconds) in \(id)")
                }
            }
        }
    }

    // MARK: Writing rules

    func testTitlesBodiesAndGoalsFollowTheWritingRules() {
        for (lesson, step) in allSteps() {
            let where_ = "\(lesson.id)/\(step.id)"
            XCTAssertFalse(step.title.isEmpty, where_)
            XCTAssertLessThanOrEqual(step.title.count, 40, "\(where_): title '\(step.title)'")
            XCTAssertFalse(step.body.isEmpty, "\(where_): empty body")
            XCTAssertLessThanOrEqual(step.body.count, 240, "\(where_): body is \(step.body.count) characters")
            XCTAssertLessThanOrEqual(sentenceCount(step.body), 3, "\(where_): body has \(sentenceCount(step.body)) sentences")
            XCTAssertGreaterThanOrEqual(sentenceCount(step.body), 1, where_)
            if let goal = step.goal {
                XCTAssertFalse(goal.instruction.isEmpty, where_)
                XCTAssertLessThanOrEqual(goal.instruction.count, 80, where_)
                XCTAssertTrue(goal.instruction.first?.isUppercase ?? false, "\(where_): instruction should start with a capital")
                XCTAssertFalse(goal.instruction.hasSuffix("."), "\(where_): no full stop on an instruction")
            }
        }
    }

    func testCaptionsAreShortAndEveryDemoWithActionsHasOne() {
        for (lesson, step) in allSteps() {
            let where_ = "\(lesson.id)/\(step.id)"
            var captions = 0
            for case .caption(let text) in step.demo {
                captions += 1
                XCTAssertFalse(text.isEmpty, where_)
                XCTAssertLessThanOrEqual(text.count, 60, "\(where_): caption '\(text)' is \(text.count) characters")
            }
            if !step.demo.isEmpty {
                XCTAssertGreaterThanOrEqual(captions, 1, "\(where_): demo without a caption")
            }
        }
    }

    func testDemosLastFourToThirtySecondsAndBlendsAtMostFortyFive() {
        for (lesson, step) in allSteps() where !step.demo.isEmpty {
            let seconds = step.demo.reduce(0) { $0 + $1.scriptedSeconds }
            let isBlend = step.demo.contains(.setAIDJ(true))
            let limit: Double = isBlend ? 45 : 30
            XCTAssertGreaterThanOrEqual(seconds, 4, "\(lesson.id)/\(step.id): \(seconds) s")
            XCTAssertLessThanOrEqual(seconds, limit, "\(lesson.id)/\(step.id): \(seconds) s")
        }
    }

    func testDemosEndInASensibleState() {
        for (lesson, step) in allSteps() {
            // Whatever a demo turns on it turns off again before it ends.
            var style: LiteTransitionStyle?
            var bars: Int?
            var tempoMode: AutopilotTempoMode?
            var crossfaderCurve: CrossfaderCurve?
            var multiplier: [DeckID: Double] = [:]
            var autopilotOn = false
            var zoom: Int?
            for action in step.demo {
                switch action {
                case .setLiteStyle(let value): style = value
                case .setTransitionBars(let value): bars = value
                case .setTempoMode(let value): tempoMode = value
                case .setCrossfaderCurve(let value): crossfaderCurve = value
                case .setTempoMultiplier(let deck, let value): multiplier[deck] = value
                case .setAIDJ(let value): autopilotOn = value
                case .setWaveformZoom(let bars): zoom = bars
                default: break
                }
            }
            let where_ = "\(lesson.id)/\(step.id)"
            if let style { XCTAssertEqual(style, .auto, where_) }
            if let bars { XCTAssertEqual(bars, 8, where_) }
            if let tempoMode { XCTAssertEqual(tempoMode, .syncThenGlide, where_) }
            if let crossfaderCurve { XCTAssertEqual(crossfaderCurve, .smoothBlend, where_) }
            for (_, value) in multiplier { XCTAssertEqual(value, 1, "\(where_): tempo key left on") }
            if let zoom { XCTAssertEqual(zoom, 8, "\(where_): the lanes' zoom is put back") }
            // AI DJ demos either stop it, or are the lesson's "start" step that the next step stops.
            if autopilotOn {
                XCTAssertTrue(["lite-autopilot/start"].contains(where_), "\(where_) leaves the AI DJ running")
            }
        }
    }

    func testEveryStepWithAGoalNamesTheSignalTheAppReports() {
        // Spot-check that goals use kinds the performer side can report for that control.
        let decks = TutorialCatalog.lesson(id: "adv-decks")!
        XCTAssertEqual(decks.steps.first { $0.id == "sync" }?.goal?.kind, .synced)
        XCTAssertEqual(decks.steps.first { $0.id == "sync" }?.goal?.deck, .a)
        let mixer = TutorialCatalog.lesson(id: "adv-mixer")!
        XCTAssertEqual(mixer.steps.first { $0.id == "bass-swap" }?.goal?.deck, .b)
        XCTAssertGreaterThanOrEqual(lessons.flatMap(\.steps).filter { $0.goal != nil }.count, 25)
    }

    /// Lite stays under twelve minutes. Advanced has grown with the overhaul (the waveform lesson, Browse while you
    /// mix, the AI DJ setup steps and the new crate lessons), so its hands-free tour may run up to sixteen: it is
    /// optional, and every lesson on it is also a lesson of its own (see `TutorialOverhaulLessonsTests`, which
    /// caps each lesson at seven minutes).
    func testTourLengthStaysUnderTheLimitPerConsole() {
        let pacing = TutorialPacing()
        for console in InterfaceMode.allCases {
            let session = TutorialSession(defaults: UserDefaults(suiteName: "lyra.tests.tutorial.len.\(UUID().uuidString)")!)
            var seconds = 0.0
            for lesson in session.lessons(for: console) {
                for step in lesson.steps {
                    if step.demo.isEmpty {
                        seconds += pacing.readingSeconds(forBody: step.body)
                    } else {
                        // Demos cost their scripted time plus a little for loads and seeks.
                        seconds += pacing.beforeDemo + step.demo.reduce(0) { $0 + $1.scriptedSeconds } + pacing.afterDemo + 2
                    }
                }
            }
            XCTAssertGreaterThan(seconds / 60, 3, "\(console) tour: \(seconds / 60) min")
            let limit: Double = console == .lite ? 12 : 16
            XCTAssertLessThan(seconds / 60, limit, "\(console) tour: \(seconds / 60) min")
        }
    }

    // MARK: Markdown

    func testMarkdownHasOneExactImageLinePerStep() {
        let text = TutorialMarkdown.render(lessons)
        let imageLines = text.split(separator: "\n").filter { $0.contains("](images/") }
        XCTAssertEqual(imageLines.count, allSteps().count)
        for (lesson, step) in allSteps() {
            let path = "images/\(lesson.id)--\(step.id).jpg"
            let matches = imageLines.filter { $0.hasSuffix("](\(path))") }
            XCTAssertEqual(matches.count, 1, path)
            XCTAssertTrue(matches[0].hasPrefix("   ![\(step.title)]("), path)
            XCTAssertEqual(TutorialMarkdown.imagePath(lessonID: lesson.id, stepID: step.id), path)
        }
    }

    func testMarkdownStructureAndContent() {
        let text = TutorialMarkdown.render(lessons)
        XCTAssertTrue(text.hasPrefix("# Learn Lyra\n"))
        XCTAssertTrue(text.contains("Learn button"))
        XCTAssertTrue(text.contains("Help ▸ Learn Lyra"))
        XCTAssertTrue(text.contains("Watch the tour"))
        let headings = text.split(separator: "\n").filter { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)) }
        let ordered = [TutorialConsole.both, .lite, .advanced].flatMap { console in lessons.filter { $0.console == console }.map(\.title) }
        XCTAssertEqual(headings, ordered)
        // Sections: both first, then Lite, then Advanced.
        let both = text.range(of: "# Both consoles")!.lowerBound
        let lite = text.range(of: "# Lite console")!.lowerBound
        let advanced = text.range(of: "# Advanced console")!.lowerBound
        XCTAssertLessThan(both, lite)
        XCTAssertLessThan(lite, advanced)
        // Steps are numbered, goals and demos appear.
        XCTAssertTrue(text.contains("1. **Welcome to Lyra**"))
        XCTAssertTrue(text.contains("   Try it: Press SYNC on Deck A"))
        XCTAssertTrue(text.contains("   Show me: Deck A runs at 122 and Deck B at 128 → Pressing SYNC on Deck A → Deck A now runs at 128 and the beats match"))
        // A step without a goal has no Try it line, and one without a demo has no Show me line.
        let trim = TutorialCatalog.lesson(id: "adv-mixer")!.steps.first { $0.id == "trim" }!
        XCTAssertNil(trim.goal)
        XCTAssertEqual(text.components(separatedBy: "Try it:").count - 1, allSteps().filter { $0.step.goal != nil }.count)
        XCTAssertEqual(text.components(separatedBy: "Show me:").count - 1,
                       allSteps().filter { $0.step.demo.contains { if case .caption = $0 { return true } else { return false } } }.count)
    }

    func testMarkdownEndsWithCreditsForEverySample() {
        let text = TutorialMarkdown.render(lessons)
        let credits = text.components(separatedBy: "# Credits")
        XCTAssertEqual(credits.count, 2)
        let tail = credits[1]
        for sample in TutorialSampleLibrary.samples {
            XCTAssertTrue(tail.contains(sample.title), sample.title)
            XCTAssertTrue(tail.contains(sample.artist))
            XCTAssertTrue(tail.contains("CC0"))
            XCTAssertTrue(tail.contains("[Source](\(sample.sourceURL))"))
            XCTAssertTrue(tail.contains("\(Int(sample.bpm)) BPM"))
        }
        XCTAssertFalse(tail.contains("## "), "credits are the last section")
    }

    func testMarkdownIsDeterministic() {
        XCTAssertEqual(TutorialMarkdown.render(lessons), TutorialMarkdown.render(lessons))
        XCTAssertTrue(TutorialMarkdown.render([]).contains("# Credits"))
    }

    func testSampleLookupByFileOnlyMatchesTheSamplesFolder() {
        let bundled = URL(fileURLWithPath: "/Applications/Lyra.app/Contents/Resources/Samples/flying-temple.m4a")
        XCTAssertEqual(TutorialSampleLibrary.sample(forFileURL: bundled)?.title, "Flying Temple")
        let elsewhere = URL(fileURLWithPath: "/Users/someone/Music/flying-temple.m4a")
        XCTAssertNil(TutorialSampleLibrary.sample(forFileURL: elsewhere))
        let unknown = URL(fileURLWithPath: "/Applications/Lyra.app/Contents/Resources/Samples/other.m4a")
        XCTAssertNil(TutorialSampleLibrary.sample(forFileURL: unknown))
    }

    func testIsSampleNeedsTitleAndArtist() {
        XCTAssertTrue(TutorialSampleLibrary.isSample(title: "Glory Days", artist: "Tricks & Traps"))
        XCTAssertFalse(TutorialSampleLibrary.isSample(title: "Glory Days", artist: "Someone Else"))
        XCTAssertFalse(TutorialSampleLibrary.isSample(title: "Another Song", artist: "Tricks & Traps"))
    }

    /// The card and the picture both show the console as the demo leaves it: a demo that switches crate tabs
    /// must end on the tab that holds its step's control, or the spotlight has nothing to point at.
    func testDemosEndOnTheTabThatHoldsTheirAnchor() {
        func tab(for anchor: TutorialAnchor) -> TutorialCrateTab? {
            switch anchor {
            case .localFiles: return .localFiles
            case .historyList: return .history
            default: return nil
            }
        }
        for lesson in lessons {
            for step in lesson.steps {
                guard let anchor = step.anchor, let wanted = tab(for: anchor) else { continue }
                let lastTab = (step.setup + step.demo).compactMap { action -> TutorialCrateTab? in
                    if case .selectCrateTab(let tab) = action { return tab }
                    return nil
                }.last
                guard let lastTab else { continue }
                XCTAssertEqual(lastTab, wanted, "\(lesson.id)/\(step.id) ends on \(lastTab), its anchor is in \(wanted)")
            }
        }
    }
}
