import Foundation

// Learn Lyra (tutorial) — FROZEN shared contracts (orchestrator scaffold, 2026-11-27).
// Builders code against these types. Do not change signatures or semantics; additive changes only, and
// list them as deviations. See docs/plans/tutorial-plan.md.

// MARK: - Where a step points

/// A control or area a tutorial step spotlights. Views tag themselves with `.tutorialAnchor(_:)` (LyraApp);
/// the overlay looks the frame up by this value. Deck-specific anchors carry the deck.
public enum TutorialAnchor: Hashable, Codable, Sendable {
    // Top bar (both consoles)
    case modeSwitch            // Lite | Advanced switch
    case learnButton           // opens Learn Lyra
    case settingsButton
    case recordButton
    case routingButton         // audio routing (outputs, headphones)
    case masterVolume

    // Crate (Library drawer, both consoles)
    case crate                 // the whole drawer
    case crateTabs             // Streaming · Local Files · History · Queue
    case crateServiceMenu      // a streaming pane's service menu
    case crateSearch           // Library | Search switch / search field
    case cratePaneToggle       // one or two panes
    case localFiles            // Local Files list ("Add Files")
    case historyList
    case queueList             // the Set List / Queue panel
    case keepPlaying           // "Keep playing" toggle
    case smartOrder            // Smart Order + energy arc

    // Lite console
    case liteDeck(DeckID)
    case liteTempoFix(DeckID)  // ×2 / ÷2 keys
    case liteCrossfader
    case liteAutopilot         // the Lite AI DJ key (on / off; the id keeps its old name so nothing stored changes)
    case liteMixNow
    case liteStyle             // Auto / Smooth / Crossfade / Cut
    case liteUpNext

    // Advanced deck card
    case deckCard(DeckID)
    case deckPlay(DeckID)
    case deckPlatter(DeckID)
    case deckBPM(DeckID)       // BPM readout (click: nudge / whole number / tap tempo)
    case deckTempoFix(DeckID)  // ×2 / ÷2
    case deckSync(DeckID)
    case deckPitch(DeckID)     // tempo / pitch slider
    case deckHotCues(DeckID)
    case deckMixPoints(DeckID) // mix-in / mix-out menu
    case deckFX(DeckID)        // FX rack strip

    // Advanced mixer
    case mixerEQ(DeckID)
    case mixerFilter(DeckID)
    case mixerTrim(DeckID)
    case channelFader(DeckID)
    case headphoneCue(DeckID)  // only exists with a headphone output
    case crossfader
    case crossfaderCurve
    case mixNow
    case autopilotRow          // the mixer's AI DJ row (key, status line, Skip)
    case transitionBars        // blend length in bars (inside the AI DJ setup)
    case tempoMode             // tempo handling (inside the AI DJ setup)
    case performanceBar        // one-tap stunts
    case xyPad                 // the XY pad (the effect key's menu)
    case waveformStage

    // Overhaul (scaffold C0, additive): anchors for the new controls, so the wave-2 builders can tag them and
    // L1 can point lessons at them in wave 3. Until then nothing carries them.
    case aiDJKey               // the mixer's AI DJ key (on / off, status line)
    case aiDJSkip              // the mixer's Skip key
    case aiDJHeaderKey         // the header's wide AI DJ key (opens the setup)
    case aiDJSetup             // the AI DJ setup panel
    case headerMenu            // the header's ⋯ menu (View, Routing, Compact, Settings, Learn)
    case headerStatusStrip     // the header's A ▸ B centre strip
    case deckEffectKey(DeckID) // the deck's one effect key (on / off, with an arrow for its menu)
    case waveformLanes         // the parallel lanes
    case waveformOverview(DeckID)
    case waveformMixWindow     // the AI DJ mix window on the lanes
    case crateCollapsedStrip   // the crate's one-line strip (search, Up next, countdown)
    case crateSources          // the sources sidebar
    case crateSongTable        // the song table
    case crateUpNext           // the Up next column
    case crateWhenQueueEnds    // "When it ends: keep going" in Up next
    case foldedDecks           // the decks folded into one line while browsing

    /// Controls on the decks, the mixer and the Lite centre column. The open crate folds the decks into one line and
    /// hides the mixer and the Lite centre column, so a step that points at one of these closes the crate first.
    /// (The crossfader keeps a mini copy on the folded line, and the lanes stay on top, so neither is listed.)
    public var needsDecksVisible: Bool {
        switch self {
        case .liteDeck, .liteTempoFix, .liteAutopilot, .liteMixNow, .liteStyle, .liteUpNext,
             .deckCard, .deckPlay, .deckPlatter, .deckBPM, .deckTempoFix, .deckSync, .deckPitch, .deckHotCues,
             .deckMixPoints, .deckFX, .deckEffectKey,
             .mixerEQ, .mixerFilter, .mixerTrim, .channelFader, .headphoneCue, .crossfaderCurve,
             .mixNow, .autopilotRow, .transitionBars, .tempoMode, .performanceBar, .xyPad, .aiDJKey, .aiDJSkip:
            return true
        default:
            return false
        }
    }

    /// Controls inside the crate (the open crate, in Browse or Full).
    public var isInCrate: Bool {
        switch self {
        case .crate, .crateTabs, .crateServiceMenu, .crateSearch, .cratePaneToggle, .localFiles,
             .historyList, .queueList, .keepPlaying, .smartOrder,
             .crateSources, .crateSongTable, .crateUpNext, .crateWhenQueueEnds, .foldedDecks:
            return true
        default:
            return false
        }
    }
}

// MARK: - What "Show me" does

public enum TutorialEQBand: String, Codable, Sendable, CaseIterable { case low, mid, high }
public enum TutorialStunt: String, Codable, Sendable, CaseIterable { case bassDrop, echoFreeze, vinylBrake }
public enum TutorialCrateTab: String, Codable, Sendable, CaseIterable { case streaming, localFiles, history, queue }
public enum TutorialMixPoint: String, Codable, Sendable, CaseIterable { case mixIn, mixOut }

/// One scripted step of a demo. The app performs it on the real console (real audio, real controls), so the
/// learner sees and hears exactly what the control does. Every action is safe to run at any time: when it
/// can't apply (nothing loaded, wrong console) the performer skips it.
public enum TutorialAction: Hashable, Sendable {
    // Songs (the bundled samples, see `TutorialSampleLibrary`)
    case loadSample(sampleID: String, deck: DeckID, autoPlay: Bool)
    case queueSamples([String])          // appended to the queue in this order
    case clearQueue

    // Transport
    case play(DeckID)
    case pause(DeckID)
    case seek(DeckID, seconds: Double)

    // Mixer (values in the engine's own ranges)
    case glideCrossfader(to: Double, seconds: Double)            // -1 = A ... 1 = B, moved smoothly
    case glideChannelFader(DeckID, to: Double, seconds: Double)   // 0...1
    case glideEQ(DeckID, band: TutorialEQBand, to: Double, seconds: Double)   // 0...2, 1 = flat
    case glideFilter(DeckID, to: Double, seconds: Double)         // -1 low-pass ... 0 off ... 1 high-pass
    case setCrossfaderCurve(CrossfaderCurve)
    case resetMixer                                               // EQ flat, filter off, FX off, faders up

    // Tempo
    case setTempoMultiplier(DeckID, Double)   // 0.5, 1, 2
    case nudgeBPM(DeckID, by: Double)
    case roundBPM(DeckID)
    case resetBPM(DeckID)
    case sync(DeckID)
    case tapTempo(DeckID, taps: Int)          // taps on the track's own beat

    // Cues and mix points
    case setHotCue(DeckID, slot: Int)         // at the current position
    case triggerHotCue(DeckID, slot: Int)
    case clearHotCue(DeckID, slot: Int)
    case setMixPointHere(DeckID, TutorialMixPoint)
    case clearMixPoints(DeckID)

    // Effects
    case selectFX(DeckID, slot: Int)
    case showXYPad(DeckID, Bool)          // the deck's "FX | XY Pad" switch: true shows the pad
    case glideFXWet(DeckID, to: Double, seconds: Double)          // 0...1 (0 = FX off)
    case stunt(DeckID, TutorialStunt)

    // AI DJ (the merged Autopilot): the lessons turn on the queue-only run, never a "Pick for me" set
    case setAutopilot(Bool)              // the old name; performs exactly what `setAIDJ` does
    case setAIDJ(Bool)
    case mixNow
    case setLiteStyle(LiteTransitionStyle)
    case setTransitionBars(Int)              // 2, 4, 8 or 16
    case setTempoMode(AutopilotTempoMode)
    case setKeepPlaying(Bool)
    case smartOrder

    // Console and crate
    case setInterfaceMode(InterfaceMode)
    case setCrateOpen(Bool)
    case selectCrateTab(TutorialCrateTab)
    case searchCrate(String)                 // types into the crate's one search field ("" clears it)

    // Waveforms (Advanced)
    case setWaveformZoom(bars: Int)          // 2, 4, 8 or 16; both lanes zoom together

    // Pacing and presentation
    case wait(seconds: Double)
    case spotlight(TutorialAnchor)           // move the spotlight mid-demo
    case caption(String)                     // one-line subtitle under the card while the demo runs
}

// MARK: - What the learner does ("Try it")

/// Something the learner did on the console. The app reports these to the session; a step whose goal
/// matches completes and the card offers Next (or advances on its own in the tour).
public enum TutorialSignalKind: String, Codable, Sendable, CaseIterable {
    case loaded, played, paused
    case crossfaderMoved, channelFaderMoved, curveChanged
    case eqChanged, filterChanged, fxChanged, stuntTriggered
    case tempoFixChanged, bpmNudged, synced, tapped
    case hotCueSet, hotCueTriggered, mixPointSet
    case autopilotStarted, autopilotStopped, mixNowStarted, transitionFinished
    case styleChanged, barsChanged, tempoModeChanged
    case crateOpened, crateTabChanged, queued, keepPlayingChanged, smartOrdered
    case modeChanged
    /// The crate's search field got text (the learner typed or pasted a search).
    case searched
    /// The lanes' zoom changed (scroll, pinch, double-click or the lane's menu).
    case waveformZoomed
}

public struct TutorialSignal: Hashable, Sendable {
    public var kind: TutorialSignalKind
    public var deck: DeckID?
    public init(_ kind: TutorialSignalKind, deck: DeckID? = nil) {
        self.kind = kind
        self.deck = deck
    }
}

/// A step's "Try it" goal: completes on a matching signal (any deck when `deck` is nil).
public struct TutorialGoal: Hashable, Codable, Sendable {
    public var kind: TutorialSignalKind
    public var deck: DeckID?
    /// What to do, in the imperative, e.g. "Drag the crossfader to Deck B".
    public var instruction: String
    public init(_ kind: TutorialSignalKind, deck: DeckID? = nil, instruction: String) {
        self.kind = kind
        self.deck = deck
        self.instruction = instruction
    }

    public func isMet(by signal: TutorialSignal) -> Bool {
        signal.kind == kind && (deck == nil || signal.deck == deck)
    }
}

// MARK: - Lessons

public enum TutorialConsole: String, Codable, Sendable, CaseIterable {
    case lite, advanced, both
}

public struct TutorialStep: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// One to three short sentences, plain words, second person.
    public var body: String
    public var anchor: TutorialAnchor?
    /// Run silently when the step opens (load the songs it needs, open the crate...). Not shown as a demo.
    public var setup: [TutorialAction]
    /// "Show me": performed on the real console while the card shows captions.
    public var demo: [TutorialAction]
    /// "Try it": nil means the step is read-only (Next is always enabled).
    public var goal: TutorialGoal?

    public init(id: String, title: String, body: String, anchor: TutorialAnchor? = nil,
                setup: [TutorialAction] = [], demo: [TutorialAction] = [], goal: TutorialGoal? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.anchor = anchor
        self.setup = setup
        self.demo = demo
        self.goal = goal
    }
}

public struct TutorialLesson: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var summary: String
    public var console: TutorialConsole
    public var minutes: Int
    public var symbol: String          // SF Symbol name
    public var steps: [TutorialStep]

    public init(id: String, title: String, summary: String, console: TutorialConsole, minutes: Int,
                symbol: String, steps: [TutorialStep]) {
        self.id = id
        self.title = title
        self.summary = summary
        self.console = console
        self.minutes = minutes
        self.symbol = symbol
        self.steps = steps
    }
}

// MARK: - Bundled sample songs

/// A CC0 sample song bundled with the app for lessons (Contents/Resources/Samples/<fileName>).
public struct TutorialSample: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artist: String
    public var bpm: Double
    public var durationSeconds: Double
    public var fileName: String
    public var sourceURL: String
    public var license: String

    public init(id: String, title: String, artist: String, bpm: Double, durationSeconds: Double,
                fileName: String, sourceURL: String, license: String) {
        self.id = id
        self.title = title
        self.artist = artist
        self.bpm = bpm
        self.durationSeconds = durationSeconds
        self.fileName = fileName
        self.sourceURL = sourceURL
        self.license = license
    }
}

public enum TutorialSampleLibrary {
    static let pack = "https://opengameart.org/content/free-rhythm-game-music-pack-1"
    static let artist = "Tricks & Traps"

    /// From "Free Rhythm Game Music Pack 1" (album "Cutting Edge Music from the Past, Present and Future"),
    /// CC0. BPMs as published by the artist. Converted to AAC 192 kbps by Scripts/fetch_samples.sh.
    public static let samples: [TutorialSample] = [
        TutorialSample(id: "starting-over", title: "Starting Over", artist: artist, bpm: 122, durationSeconds: 289.4,
                       fileName: "starting-over.m4a", sourceURL: pack, license: "CC0 1.0"),
        TutorialSample(id: "lost-utopia", title: "Lost Utopia", artist: artist, bpm: 127, durationSeconds: 187.1,
                       fileName: "lost-utopia.m4a", sourceURL: pack, license: "CC0 1.0"),
        TutorialSample(id: "flying-temple", title: "Flying Temple", artist: artist, bpm: 128, durationSeconds: 136.9,
                       fileName: "flying-temple.m4a", sourceURL: pack, license: "CC0 1.0"),
        TutorialSample(id: "ascend", title: "Ascend", artist: artist, bpm: 130, durationSeconds: 226.8,
                       fileName: "ascend.m4a", sourceURL: pack, license: "CC0 1.0"),
        TutorialSample(id: "glory-days", title: "Glory Days", artist: artist, bpm: 184, durationSeconds: 217.8,
                       fileName: "glory-days.m4a", sourceURL: pack, license: "CC0 1.0"),
    ]

    public static func sample(id: String) -> TutorialSample? { samples.first { $0.id == id } }

    /// The bundled sample a file is, by its file name inside a folder named "Samples" (the app bundle's
    /// Contents/Resources/Samples, or Assets/Samples in a checkout). Nil for any other file.
    public static func sample(forFileURL url: URL) -> TutorialSample? {
        guard url.deletingLastPathComponent().lastPathComponent == "Samples" else { return nil }
        return samples.first { $0.fileName == url.lastPathComponent }
    }

    /// True for a track that is one of the bundled samples (same title, by Tricks & Traps).
    public static func isSample(title: String, artist: String) -> Bool {
        artist == Self.artist && samples.contains { $0.title == title }
    }
}

// MARK: - The app side

/// Performs tutorial actions on the real console (StudioViewModel conforms, in LyraApp).
@MainActor
public protocol TutorialActionPerformer: AnyObject {
    /// Performs `action` and returns when it has finished (glides and waits included). Skips silently
    /// what cannot apply. Must return promptly after `cancelTutorialActions()`.
    func perform(_ action: TutorialAction) async
    /// False when the action cannot apply right now (e.g. a Lite-hidden control in Lite, a missing sample).
    func canPerform(_ action: TutorialAction) -> Bool
    /// Stops any running glide or wait; leaves the console as it is (no jumps).
    func cancelTutorialActions()
}

/// Where the session is. `.running` carries the position; the overlay renders from this alone.
public enum TutorialState: Equatable, Sendable {
    case idle
    case picker                                   // the Learn Lyra lesson list
    case running(lessonID: String, stepIndex: Int, demoPlaying: Bool, goalMet: Bool, tour: Bool)
    case finished(lessonID: String)               // "Lesson complete" card
}

/// Drives lessons: navigation, "Show me" playback through the performer, "Try it" goals from signals,
/// the full tour (every step's demo in order, advancing on its own), and remembered progress.
/// Implemented by T1 (bodies only; this API is frozen).
@MainActor
public final class TutorialSession: ObservableObject {
    @Published public internal(set) var state: TutorialState = .idle
    /// Lesson IDs the learner has completed (persisted in UserDefaults under `progressKey`).
    @Published public internal(set) var completedLessons: Set<String> = []
    /// Current one-line caption while a demo runs (nil otherwise).
    @Published public internal(set) var caption: String?
    /// The anchor to spotlight now: the step's anchor, or the last `.spotlight` of a running demo.
    @Published public internal(set) var spotlight: TutorialAnchor?

    public static let progressKey = "lyra.tutorial.completedLessons"

    public let lessons: [TutorialLesson]
    public weak var performer: TutorialActionPerformer?
    /// Reads cards and captions aloud (the app's recorded voice). nil = silent, exactly as before.
    public weak var narrator: (any TutorialNarrating)?
    /// Seconds the narrator spent reading the last caption; the next `.wait` is shortened by it.
    var narrationCredit: Double = 0
    /// The console on screen; lessons for the other console are offered with a switch.
    public var console: InterfaceMode = .advanced
    let defaults: UserDefaults
    var demoTask: Task<Void, Never>?

    // Engine bookkeeping (T1, internal; see TutorialSession+Engine.swift).
    /// The running step-setup task (the demo waits for it).
    var setupTask: Task<Void, Never>?
    /// The task that plays a whole tour.
    var tourTask: Task<Void, Never>?
    /// The lessons a running tour walks through, in order.
    public internal(set) var tourLessons: [TutorialLesson] = []
    /// Bumped whenever work is cancelled or a step is entered, so a stale task can never touch the state.
    var generation = 0
    /// True while a step's setup actions are being performed (learner signals the setup itself causes are ignored).
    var isPerformingSetup = false
    /// Reading pauses used by the tour. Tests set `.zero`.
    var pacing = TutorialPacing()
    /// How the tour and pauses wait. Tests replace it with an immediate one.
    var sleeper: TutorialSleeper = TutorialSession.realSleeper

    public init(lessons: [TutorialLesson] = TutorialCatalog.lessons, defaults: UserDefaults = .standard) {
        self.lessons = lessons
        self.defaults = defaults
        loadProgress()
    }

    public var currentLesson: TutorialLesson? {
        guard case .running(let id, _, _, _, _) = state else { return nil }
        return lessons.first { $0.id == id }
    }

    public var currentStep: TutorialStep? {
        guard case .running(_, let index, _, _, _) = state, let lesson = currentLesson,
              lesson.steps.indices.contains(index) else { return nil }
        return lesson.steps[index]
    }

    /// Lessons for a console, in catalog order (`.both` lessons appear in each).
    public func lessons(for console: InterfaceMode) -> [TutorialLesson] {
        lessons.filter { $0.console == .both || $0.console.rawValue == console.rawValue }
    }

    // MARK: Navigation (bodies in TutorialSession+Engine.swift)

    /// Opens the lesson list; anything running stops first.
    public func openPicker() {
        cancelWork()
        spotlight = nil
        tourLessons = []
        state = .picker
    }

    public func start(lessonID: String) { startLesson(lessonID) }
    /// Plays every step of the console's lessons in order, running each demo, advancing on its own.
    public func startTour(for console: InterfaceMode) { startTourEngine(for: console) }
    /// A tour of chosen lessons (the one console's tour is only the first three).
    public func startTour(of lessons: [TutorialLesson]) { startTourEngine(of: lessons) }
    public func next() { goNext() }
    public func back() { goBack() }
    public func showMe() { playShowMe() }
    public func stopDemo() { stopDemoEngine() }
    public func exit() { exitEngine() }
    /// Reports something the learner did; completes a matching "Try it" goal.
    public func receive(_ signal: TutorialSignal) { receiveEngine(signal) }

    public func resetProgress() {
        completedLessons = []
        defaults.removeObject(forKey: Self.progressKey)
    }

    /// How many of this session's lessons are finished. Stored ids of lessons it does not have (another console's, or
    /// ones that are gone) do not count.
    public var finishedLessonCount: Int { lessons.reduce(0) { $0 + (completedLessons.contains($1.id) ? 1 : 0) } }

    func loadProgress() {
        if let ids = defaults.array(forKey: Self.progressKey) as? [String] {
            completedLessons = Set(ids)
        } else {
            completedLessons = []
        }
    }
}
