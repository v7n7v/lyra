import Foundation

// Learn Lyra: the session engine (T1). Everything runs on the main actor. Long work (setup, "Show me", the
// tour) lives in cancellable tasks that hold the session weakly and carry a generation number, so a task
// that was cancelled can never change the state a newer step has taken over.

/// How long the tour lingers. Tests use `.zero`.
struct TutorialPacing: Sendable, Equatable {
    /// A short beat after a step opens, before its demo starts (so the card can be read).
    var beforeDemo: Double = 1.0
    /// Reading time for a step without a demo: `readingBase + readingPerCharacter * body.count`, clamped.
    var readingBase: Double = 2.0
    var readingPerCharacter: Double = 0.045
    var readingMin: Double = 3.0
    var readingMax: Double = 8.0
    /// Pause after a demo before the tour moves on.
    var afterDemo: Double = 1.5

    static let zero = TutorialPacing(beforeDemo: 0, readingBase: 0, readingPerCharacter: 0,
                                     readingMin: 0, readingMax: 0, afterDemo: 0)

    func readingSeconds(forBody body: String) -> Double {
        min(max(readingBase + readingPerCharacter * Double(body.count), readingMin), readingMax)
    }
}

typealias TutorialSleeper = @Sendable (Double) async -> Void

extension TutorialSession {
    /// The real clock: sleeps, and returns early (without throwing) when the task is cancelled.
    static let realSleeper: TutorialSleeper = { seconds in
        guard seconds > 0 else {
            await Task.yield()
            return
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Cancelling

    /// Stops every task and the performer's glides and waits; leaves `state` alone.
    func cancelWork() {
        generation += 1
        demoTask?.cancel()
        setupTask?.cancel()
        tourTask?.cancel()
        demoTask = nil
        setupTask = nil
        tourTask = nil
        isPerformingSetup = false
        performer?.cancelTutorialActions()
        narrator?.stopSpeaking()
        narrationCredit = 0
        caption = nil
    }

    private func isCurrent(_ gen: Int) -> Bool { !Task.isCancelled && generation == gen }

    // MARK: Running actions

    /// The session handles captions and spotlights itself; everything else (waits included) goes to the performer.
    private func execute(_ action: TutorialAction) async {
        switch action {
        case .caption(let text):
            caption = text
            narrationCredit = await narrate(text)
        case .spotlight(let anchor): spotlight = anchor
        case .wait(let seconds) where narrationCredit > 0:
            // The voice already used part of this pause reading the caption.
            let remaining = seconds - narrationCredit
            narrationCredit = 0
            if remaining > 0.05 { await performer?.perform(.wait(seconds: remaining)) }
        default:
            narrationCredit = 0
            await performer?.perform(action)
        }
    }

    /// Reads `text` with the narrator (if any) and returns the seconds it took.
    private func narrate(_ text: String) async -> Double {
        guard let narrator else { return 0 }
        let started = Date()
        await narrator.speak(text)
        return Date().timeIntervalSince(started)
    }

    private func run(_ actions: [TutorialAction], gen: Int) async {
        for action in actions {
            guard isCurrent(gen) else { return }
            await execute(action)
        }
    }

    private func runSetup(_ step: TutorialStep, gen: Int) async {
        guard isCurrent(gen), !step.setup.isEmpty else { return }
        isPerformingSetup = true
        await run(step.setup, gen: gen)
        if generation == gen { isPerformingSetup = false }
    }

    private func pause(_ seconds: Double) async {
        await sleeper(seconds)
    }

    /// Rewrites the pieces of `.running` that change while a step is open.
    private func updateRunning(demoPlaying: Bool? = nil, goalMet: Bool? = nil, tour: Bool? = nil) {
        guard case .running(let id, let index, let playing, let met, let isTour) = state else { return }
        state = .running(lessonID: id, stepIndex: index, demoPlaying: demoPlaying ?? playing,
                         goalMet: goalMet ?? met, tour: tour ?? isTour)
    }

    // MARK: Starting a lesson

    func startLesson(_ lessonID: String) {
        guard let lesson = lessons.first(where: { $0.id == lessonID }), !lesson.steps.isEmpty else { return }
        cancelWork()
        tourLessons = []
        enter(lesson, stepIndex: 0)
    }

    /// Opens a step by hand: state, spotlight and its setup (not a demo, so `demoPlaying` stays false).
    private func enter(_ lesson: TutorialLesson, stepIndex: Int) {
        let step = lesson.steps[stepIndex]
        state = .running(lessonID: lesson.id, stepIndex: stepIndex, demoPlaying: false, goalMet: false, tour: false)
        caption = nil
        spotlight = step.anchor
        if let narrator {
            // Read the card while the learner looks at it (Show me or the next step stops it).
            let text = TutorialNarration.stepText(step)
            Task { await narrator.speak(text) }
        }
        guard !step.setup.isEmpty else { return }
        let gen = generation
        setupTask = Task { [weak self] in
            await self?.runSetup(step, gen: gen)
        }
    }

    // MARK: Next, back

    func goNext() {
        guard case .running(let id, let index, _, _, let tour) = state, let lesson = lessons.first(where: { $0.id == id }) else { return }
        if tour {
            tourNext(lesson: lesson, index: index)
            return
        }
        cancelWork()
        if index + 1 < lesson.steps.count {
            enter(lesson, stepIndex: index + 1)
        } else {
            finish(lesson.id)
        }
    }

    func goBack() {
        guard case .running(let id, let index, _, _, let tour) = state, index > 0,
              let lesson = lessons.first(where: { $0.id == id }) else { return }
        if tour {
            if let lessonIndex = tourLessons.firstIndex(where: { $0.id == id }) {
                launchTour(lessonIndex: lessonIndex, stepIndex: index - 1)
            }
            return
        }
        cancelWork()
        enter(lesson, stepIndex: index - 1)
    }

    private func finish(_ lessonID: String) {
        markCompleted(lessonID)
        spotlight = nil
        caption = nil
        state = .finished(lessonID: lessonID)
    }

    private func markCompleted(_ lessonID: String) {
        completedLessons.insert(lessonID)
        defaults.set(completedLessons.sorted(), forKey: Self.progressKey)
    }

    // MARK: Show me

    func playShowMe() {
        guard performer != nil,
              case .running(_, _, let playing, _, let tour) = state, !playing, !tour,
              let step = currentStep, !step.demo.isEmpty else { return }
        updateRunning(demoPlaying: true)
        let gen = generation
        demoTask = Task { [weak self] in
            await self?.playDemo(step, gen: gen)
        }
    }

    private func playDemo(_ step: TutorialStep, gen: Int) async {
        // Show me waits for the step's setup (the songs it loads) to finish.
        await setupTask?.value
        await run(step.demo, gen: gen)
        guard isCurrent(gen) else { return }
        demoTask = nil
        caption = nil
        spotlight = step.anchor
        updateRunning(demoPlaying: false)
    }

    func stopDemoEngine() {
        let wasTour: Bool
        if case .running(_, _, _, _, let tour) = state { wasTour = tour } else { wasTour = false }
        cancelWork()
        caption = nil
        spotlight = currentStep?.anchor
        // Stopping inside a tour hands the step back to the learner.
        updateRunning(demoPlaying: false, tour: wasTour ? false : nil)
        if wasTour { tourLessons = [] }
    }

    // MARK: Exit

    func exitEngine() {
        cancelWork()
        tourLessons = []
        state = .idle
        caption = nil
        spotlight = nil
    }

    // MARK: Goals

    func receiveEngine(_ signal: TutorialSignal) {
        guard case .running(_, _, let playing, let met, let tour) = state,
              !playing, !tour, !met, !isPerformingSetup,
              let goal = currentStep?.goal, goal.isMet(by: signal) else { return }
        updateRunning(goalMet: true)
    }

    // MARK: Tour

    func startTourEngine(for console: InterfaceMode) { startTourEngine(of: lessons(for: console)) }

    func startTourEngine(of lessons: [TutorialLesson]) {
        let selected = lessons.filter { !$0.steps.isEmpty }
        guard !selected.isEmpty else { return }
        cancelWork()
        tourLessons = selected
        launchTour(lessonIndex: 0, stepIndex: 0)
    }

    private func launchTour(lessonIndex: Int, stepIndex: Int) {
        cancelWork()
        // Show the step right away; the task takes over from here.
        let lesson = tourLessons[lessonIndex]
        state = .running(lessonID: lesson.id, stepIndex: stepIndex, demoPlaying: false, goalMet: false, tour: true)
        spotlight = lesson.steps[stepIndex].anchor
        let gen = generation
        tourTask = Task { [weak self] in
            await self?.runTour(lessonIndex: lessonIndex, stepIndex: stepIndex, gen: gen)
        }
    }

    private func tourNext(lesson: TutorialLesson, index: Int) {
        guard let lessonIndex = tourLessons.firstIndex(where: { $0.id == lesson.id }) else { return }
        if index + 1 < lesson.steps.count {
            launchTour(lessonIndex: lessonIndex, stepIndex: index + 1)
        } else if lessonIndex + 1 < tourLessons.count {
            markCompleted(lesson.id)
            launchTour(lessonIndex: lessonIndex + 1, stepIndex: 0)
        } else {
            cancelWork()
            tourLessons = []
            finish(lesson.id)
        }
    }

    private func runTour(lessonIndex: Int, stepIndex: Int, gen: Int) async {
        var lessonIndex = lessonIndex
        var stepIndex = stepIndex
        while lessonIndex < tourLessons.count {
            let lesson = tourLessons[lessonIndex]
            while stepIndex < lesson.steps.count {
                guard isCurrent(gen) else { return }
                let step = lesson.steps[stepIndex]
                state = .running(lessonID: lesson.id, stepIndex: stepIndex, demoPlaying: false, goalMet: false, tour: true)
                caption = nil
                spotlight = step.anchor

                // The voice reads the card while the step's setup (songs loading, tabs opening) runs.
                let reading: Task<Double, Never>? = narrator == nil ? nil : Task { [weak self] in
                    await self?.narrate(TutorialNarration.stepText(step)) ?? 0
                }
                await runSetup(step, gen: gen)
                let readSeconds = await reading?.value ?? 0
                guard isCurrent(gen) else { return }
                let narrated = readSeconds > 0.3

                if step.demo.isEmpty {
                    await pause(narrated ? min(0.6, pacing.readingMin) : pacing.readingSeconds(forBody: step.body))
                } else {
                    await pause(narrated ? min(0.4, pacing.beforeDemo) : pacing.beforeDemo)
                    guard isCurrent(gen) else { return }
                    updateRunning(demoPlaying: true)
                    await run(step.demo, gen: gen)
                    guard isCurrent(gen) else { return }
                    updateRunning(demoPlaying: false)
                    caption = nil
                    spotlight = step.anchor
                    await pause(pacing.afterDemo)
                }
                guard isCurrent(gen) else { return }
                stepIndex += 1
            }
            markCompleted(lesson.id)
            lessonIndex += 1
            stepIndex = 0
            if lessonIndex >= tourLessons.count {
                tourTask = nil
                tourLessons = []
                finish(lesson.id)
                return
            }
        }
    }
}
