import XCTest
@testable import LyraCore

/// The lessons of the one console (the Mac app): the writing rules, demos that work from the state their own setup
/// leaves, and nothing that is gone from the console.
@MainActor
final class OneConsoleLessonsTests: XCTestCase {
    private let lessons = TutorialCatalog.oneConsole

    private func allSteps() -> [(name: String, step: TutorialStep)] {
        lessons.flatMap { lesson in lesson.steps.map { ("\(lesson.id)/\($0.id)", $0) } }
    }

    private func actions(_ step: TutorialStep) -> [TutorialAction] { step.setup + step.demo }

    private func texts(_ step: TutorialStep) -> [String] {
        var result = [step.title, step.body]
        if let goal = step.goal { result.append(goal.instruction) }
        for case .caption(let text) in step.demo { result.append(text) }
        return result
    }

    private func anchors(_ step: TutorialStep) -> [TutorialAnchor] {
        var result = step.anchor.map { [$0] } ?? []
        for case .spotlight(let anchor) in step.demo { result.append(anchor) }
        return result
    }

    private func sentenceCount(_ text: String) -> Int {
        var count = 0
        var previous: Character = " "
        for character in text {
            if ".!?".contains(previous), character == " " { count += 1 }
            previous = character
        }
        if let last = text.last, ".!?".contains(last) { count += 1 }
        return count
    }

    private func scriptedSeconds(_ step: TutorialStep) -> Double { step.demo.reduce(0) { $0 + $1.scriptedSeconds } }

    // MARK: The list

    func testNineShortLessonsInTheOrderTheyAreNeeded() {
        XCTAssertEqual(lessons.map(\.id), ["welcome", "your-music", "adv-autopilot", "adv-set-list", "adv-decks", "adv-mixer",
                                           "adv-effects", "adv-waveforms", "adv-outputs"])
        XCTAssertEqual(TutorialCatalog.oneConsoleTour.map(\.id), ["welcome", "your-music", "adv-autopilot"])
        for lesson in lessons {
            XCTAssertTrue((3...7).contains(lesson.steps.count), "\(lesson.id) has \(lesson.steps.count) steps")
            XCTAssertEqual(Set(lesson.steps.map(\.id)).count, lesson.steps.count, "duplicate step id in \(lesson.id)")
            XCTAssertFalse(lesson.summary.isEmpty)
            // In a tour the card's second line is "<title> · Step 2 of 4": a longer title pushes the step out.
            XCTAssertLessThanOrEqual(lesson.title.count, 26, lesson.title)
        }
        XCTAssertLessThanOrEqual(lessons.reduce(0) { $0 + $1.steps.count }, 45, "the console got simpler; so do its lessons")
    }

    func testIDsAreSafeInFileNames() throws {
        let valid = try NSRegularExpression(pattern: "^[a-z0-9]+(-[a-z0-9]+)*$")
        for id in lessons.map(\.id) + lessons.flatMap({ $0.steps.map(\.id) }) {
            XCTAssertNotNil(valid.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)), id)
        }
    }

    /// Finished lessons are stored by id: every lesson here continues one the app had, so nobody's ticks are lost.
    func testEveryLessonKeepsAnIDTheAppAlreadyUsed() {
        let known = Set(TutorialCatalog.lessons.map(\.id))
        for lesson in lessons { XCTAssertTrue(known.contains(lesson.id), lesson.id) }
    }

    /// The minutes on the list are what the demos and a calm reading take, so they can be trusted.
    func testTheMinutesAreHonest() {
        for lesson in lessons {
            let seconds = lesson.steps.reduce(0.0) { sum, step in
                sum + Double(TutorialNarration.stepText(step).count) / 15 + scriptedSeconds(step) + 3
            }
            XCTAssertEqual(lesson.minutes, max(1, Int((seconds / 60).rounded())), "\(lesson.id) takes \(seconds / 60) min")
        }
        XCTAssertLessThanOrEqual(TutorialCatalog.oneConsoleTour.reduce(0) { $0 + $1.minutes }, 8)
    }

    // MARK: Writing rules

    func testCardsFollowTheWritingRules() {
        for (name, step) in allSteps() {
            XCTAssertLessThanOrEqual(step.title.count, 40, name)
            XCTAssertLessThanOrEqual(step.body.count, 240, "\(name): \(step.body.count) characters")
            XCTAssertTrue((1...3).contains(sentenceCount(step.body)), "\(name): \(sentenceCount(step.body)) sentences")
            if let goal = step.goal {
                XCTAssertLessThanOrEqual(goal.instruction.count, 80, name)
                XCTAssertTrue(goal.instruction.first?.isUppercase ?? false, name)
                XCTAssertFalse(goal.instruction.hasSuffix("."), name)
            }
            XCTAssertFalse(step.demo.isEmpty, "\(name) shows nothing")
            var captions = 0
            for case .caption(let text) in step.demo {
                captions += 1
                XCTAssertFalse(text.isEmpty, name)
                XCTAssertLessThanOrEqual(text.count, 60, "\(name): '\(text)'")
            }
            XCTAssertGreaterThan(captions, 0, name)
        }
    }

    func testNoCardUsesAWordThatIsGone() {
        let gone = ["Autopilot", "Lite", "Advanced", "crate shell", "Routing", "routing", "Hot cue", "hot cue", "Trim", "WET",
                    "Set List", "Library", "stunt", "Agent", "FX", "SYNC", "XY", "Gain", "crate", "Crate", "⋯", "Learn Lyra", "sliders"]
        for (name, step) in allSteps() {
            for text in texts(step) {
                for word in gone { XCTAssertFalse(text.contains(word), "\(name): '\(text)' says \(word)") }
            }
        }
        for lesson in lessons {
            for word in gone { XCTAssertFalse((lesson.title + lesson.summary).contains(word), lesson.id) }
        }
    }

    /// A card names a button the way the button names itself.
    func testCardsNameTheButtonsOnTheScreen() {
        let names = [ConsoleWords.aiDJKey(isOn: false), ConsoleWords.matchSpeed, ConsoleWords.mixNow, ConsoleWords.effectsAndSounds,
                     ConsoleWords.bassAndTreble]
        let cards = allSteps().flatMap { texts($0.step) }.joined(separator: "\n")
        for name in names { XCTAssertTrue(cards.contains(name), "no card says \(name)") }
    }

    /// Esc leaves a running lesson, so no card may tell the learner to press it for something else.
    func testEscIsOnlyNamedAsTheWayOut() {
        for (name, step) in allSteps() {
            for text in texts(step) where text.contains("Esc") {
                XCTAssertTrue(text.contains("leave"), "\(name): '\(text)'")
            }
        }
    }

    // MARK: The console

    func testEveryAnchorIsOnTheOneConsole() {
        for (name, step) in allSteps() {
            for anchor in anchors(step) {
                XCTAssertNotEqual(anchor.console, .lite, "\(name): \(anchor)")
                XCTAssertNotEqual(anchor, .modeSwitch, name)
                // Only on screen while the AI DJ is on; a lesson cannot count on it.
                XCTAssertNotEqual(anchor, .crateWhenQueueEnds, name)
            }
            for action in actions(step) {
                if case .setInterfaceMode = action { XCTFail("\(name) switches console") }
                if case .setAutopilot = action { XCTFail("\(name) uses the old name") }
            }
        }
    }

    func testGoalsThatNeedASongInTheListPutOneThere() {
        for (name, step) in allSteps() {
            guard let goal = step.goal, [.loaded, .queued, .searched].contains(goal.kind) else { continue }
            XCTAssertTrue(step.setup.contains { if case .loadSample = $0 { return true }; return false }, name)
            // The list shows the samples: under Files on this Mac, or under All songs, which a search opens.
            XCTAssertTrue(step.setup.contains(.selectCrateTab(.localFiles)) || step.setup.contains(.searchCrate("")), name)
        }
    }

    func testDemosThatPlayCanBeHeard() {
        for (name, step) in allSteps() {
            var crossfader: Double?
            var bPlays = false
            for action in actions(step) {
                switch action {
                case .glideCrossfader(let to, _):
                    if to > 0.5 { XCTAssertTrue(bPlays, "\(name) slides to a silent deck") }
                    crossfader = to
                case .play(.a), .loadSample(_, .a, true):
                    XCTAssertLessThanOrEqual(crossfader ?? 1, 0, "\(name): Deck A cannot be heard")
                case .play(.b), .loadSample(_, .b, true), .mixNow:
                    bPlays = true
                default: break
                }
            }
        }
    }

    func testTheAIDJTakesOverASongThatPlaysAndHasOneToFollow() {
        var checked = 0
        for (name, step) in allSteps() {
            guard let start = step.demo.firstIndex(of: .setAIDJ(true)) else { continue }
            checked += 1
            XCTAssertLessThan(step.demo.firstIndex(of: .play(.a)) ?? .max, start, name)
            XCTAssertLessThan(step.demo.firstIndex { if case .queueSamples = $0 { return true }; return false } ?? .max, start, name)
            XCTAssertGreaterThan(step.demo.lastIndex(of: .setAIDJ(false)) ?? -1, start, "\(name) leaves the AI DJ on")
        }
        XCTAssertEqual(checked, 2)
    }

    func testDemosAreShortAndTidyUp() {
        for (name, step) in allSteps() {
            let limit: Double = step.demo.contains(.setAIDJ(true)) ? 45 : 30
            XCTAssertTrue((4...limit).contains(scriptedSeconds(step)), "\(name): \(scriptedSeconds(step)) s")
            var bars: Int?, zoom: Int?, multiplier = 1.0, playing: Set<DeckID> = []
            for action in step.demo {
                switch action {
                case .setTransitionBars(let value): bars = value
                case .setWaveformZoom(let value): zoom = value
                case .setTempoMultiplier(_, let value): multiplier = value
                case .play(let deck), .loadSample(_, let deck, true): playing.insert(deck)
                case .pause(let deck): playing.remove(deck)
                case .setKeepPlaying, .setCrossfaderCurve, .clearQueue:
                    XCTFail("\(name) changes something the app does not put back: \(action)")
                default: break
                }
            }
            XCTAssertEqual(bars ?? 8, 8, name)
            XCTAssertEqual(zoom ?? 8, 8, name)
            XCTAssertEqual(multiplier, 1, name)
            // A mix leaves the new song playing; every other demo ends in silence.
            if !step.demo.contains(.setAIDJ(true)), !step.demo.contains(.mixNow) {
                XCTAssertEqual(playing, [], "\(name) leaves a deck playing")
            }
        }
    }

    func testCuesAreOnlyTouchedOnSampleSongs() {
        for (name, step) in allSteps() {
            var loaded: Set<DeckID> = []
            for action in actions(step) {
                switch action {
                case .loadSample(_, let deck, _): loaded.insert(deck)
                case .setHotCue(let deck, _), .triggerHotCue(let deck, _), .clearHotCue(let deck, _),
                     .setMixPointHere(let deck, _), .clearMixPoints(let deck):
                    XCTAssertTrue(loaded.contains(deck), name)
                default: break
                }
            }
        }
    }

    func testSamplesExistAndSeeksStayInsideThem() {
        for (name, step) in allSteps() {
            var onDeck: [DeckID: TutorialSample] = [:]
            for action in actions(step) {
                switch action {
                case .loadSample(let id, let deck, _):
                    let sample = TutorialSampleLibrary.sample(id: id)
                    XCTAssertNotNil(sample, "\(name): \(id)")
                    onDeck[deck] = sample
                case .queueSamples(let ids):
                    for id in ids { XCTAssertNotNil(TutorialSampleLibrary.sample(id: id), "\(name): \(id)") }
                case .seek(let deck, let seconds):
                    if let sample = onDeck[deck] { XCTAssertLessThan(seconds, sample.durationSeconds - 5, name) }
                default: break
                }
            }
        }
    }

    func testSetupsRunSilentlyAndNeverSignIn() {
        for (name, step) in allSteps() {
            for action in step.setup {
                switch action {
                case .caption, .spotlight: XCTFail("\(name): a setup has no captions")
                default: break
                }
            }
            XCTAssertFalse(actions(step).contains(.selectCrateTab(.streaming)), "\(name) opens a site by itself")
        }
        let streaming = lessons.flatMap(\.steps).first { $0.id == "streaming" }
        XCTAssertTrue(streaming?.body.contains("You sign in yourself") ?? false)
    }

    /// A card can only point at a control that is on screen: these are the ones the app has to bring out first.
    func testControlsInADrawerAndInUpNextAreKnown() {
        for deck in DeckID.allCases {
            for anchor in [TutorialAnchor.deckHotCues(deck), .deckFX(deck), .deckEffectKey(deck), .deckPitch(deck), .mixerTrim(deck)] {
                XCTAssertEqual(anchor.drawerDeck, deck, "\(anchor)")
                XCTAssertTrue(anchor.needsDecksVisible, "\(anchor)")
            }
            XCTAssertNil(TutorialAnchor.deckPlay(deck).drawerDeck)
        }
        XCTAssertEqual(TutorialAnchor.performanceBar.drawerDeck, .a)
        XCTAssertEqual(TutorialAnchor.xyPad.drawerDeck, .a)
        XCTAssertTrue(TutorialAnchor.mixerEQ(.b).isInToneDrawer)
        XCTAssertFalse(TutorialAnchor.channelFader(.b).isInToneDrawer)
        XCTAssertTrue(TutorialAnchor.smartOrder.isInUpNext)
        XCTAssertFalse(TutorialAnchor.crateSongTable.isInUpNext)
    }

    func testTheWrittenGuideHasEveryCardOnceAndNoConsoleNames() {
        let guide = TutorialMarkdown.renderOneConsole(lessons)
        for lesson in lessons {
            XCTAssertTrue(guide.contains("## \(lesson.title)\n"), lesson.id)
            for step in lesson.steps {
                let image = "(\(TutorialMarkdown.imagePath(lessonID: lesson.id, stepID: step.id)))"
                XCTAssertEqual(guide.components(separatedBy: image).count, 2, image)
                XCTAssertTrue(guide.contains(step.body), step.id)
            }
        }
        XCTAssertFalse(guide.contains("Lite"))
        XCTAssertFalse(guide.contains("Advanced"))
        XCTAssertTrue(guide.contains("# Credits"))
    }

    // MARK: The tour

    func testTheTourPlaysTheChosenLessonsAndOnlyThose() {
        let defaults = UserDefaults(suiteName: "lyra.tests.oneconsole.\(UUID().uuidString)")!
        let session = TutorialSession(lessons: lessons, defaults: defaults)
        session.startTour(of: TutorialCatalog.oneConsoleTour)
        XCTAssertEqual(session.tourLessons.map(\.id), ["welcome", "your-music", "adv-autopilot"])
        guard case .running(let id, let index, _, _, let isTour) = session.state else { return XCTFail("the tour does not run") }
        XCTAssertEqual(id, "welcome")
        XCTAssertEqual(index, 0)
        XCTAssertTrue(isTour)
        session.exit()
    }

    func testProgressCountsOnlyTheLessonsThatAreShown() {
        let defaults = UserDefaults(suiteName: "lyra.tests.oneconsole.\(UUID().uuidString)")!
        defaults.set(["welcome", "adv-tour", "lite-mix-now", "adv-decks"], forKey: TutorialSession.progressKey)
        let session = TutorialSession(lessons: lessons, defaults: defaults)
        XCTAssertEqual(session.finishedLessonCount, 2, "adv-tour and lite-mix-now are not lessons of this console")
    }
}
