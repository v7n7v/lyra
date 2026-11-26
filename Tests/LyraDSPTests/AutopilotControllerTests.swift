import XCTest
@testable import LyraCore

// MARK: - Fakes

/// Two decks on an advancing audio clock, plus a faithful model of the engine's transition scheduler:
/// activation at the earliest recipe beat, the incoming local deck started at `incomingStartBeat`
/// with `tempo.incomingRate` applied from activation, the final state published on completion, and
/// requested rates published for tap (streaming) decks.
@MainActor
final class FakeHost: AutopilotDeckHost {
    struct Deck {
        var item: QueueItem?
        var isLocal = true
        var position = 0.0
        var duration = 0.0
        var playing = false
        var rate = 1.0
        var trim: Float = 0
        var stalled = false
        var loaded: Bool { item != nil }
    }

    struct ArmRecord {
        var frame: UInt64
        var positionOutgoing: Double
        var rateOutgoing: Double
        var recipe: TransitionRecipe
        var outgoing: DeckID
        var startFrame: UInt64
        var framesPerBeat: Double
    }

    struct Beat0Record {
        var frame: UInt64
        var positionA: Double
        var positionB: Double
    }

    struct Scheduler {
        var recipe: TransitionRecipe
        var outgoing: DeckID
        var startFrame: Int64
        var framesPerBeat: Double
        var activationFrame: Int64
        var incomingStartFrame: Int64
        var endFrame: Int64
        var activated = false
        var incomingStarted = false
        var beat0Seen = false
    }

    let sampleRate = 48000.0
    var frame: UInt64 = 0
    var decks: [DeckID: Deck] = [.a: Deck(), .b: Deck()]
    var log: [String] = []
    var failingLoads: Set<String> = []
    var loadLatencyFrames: UInt64 = 0
    var pendingLoads: [(due: UInt64, resume: CheckedContinuation<Void, Never>)] = []
    var armRecords: [ArmRecord] = []
    var beat0Records: [Beat0Record] = []
    /// Position of the incoming deck at the frame the scheduler started it.
    var incomingStartPositions: [(frame: UInt64, position: Double)] = []
    var rejectStart = false
    /// Streaming decks' true beat grid (native bpm, first beat) used to synthesise live estimates,
    /// plus an offset (beats) that makes the stream deliberately early or late.
    var streamGrids: [DeckID: (bpm: Double, first: Double)] = [:]
    var streamPhaseOffsetBeats: [DeckID: Double] = [:]
    var setRateLog: [(deck: DeckID, rate: Double, frame: UInt64)] = []
    var setPlayingLog: [(deck: DeckID, playing: Bool, frame: UInt64)] = []

    private var scheduler: Scheduler?
    private var lastFinished = false
    private var lastBeat = 0.0
    private var lastRequestedIncoming: Double?
    private var finalsAvailable = false

    // MARK: Test controls

    func put(_ item: QueueItem, on deck: DeckID, position: Double = 0, playing: Bool = false, duration: Double? = nil) {
        decks[deck] = Deck(item: item, isLocal: item.source.isLocal, position: position,
                           duration: duration ?? item.durationSeconds ?? 0, playing: playing)
    }

    func advance(seconds: Double) { advance(frames: Int((seconds * sampleRate).rounded())) }

    func advance(frames total: Int) {
        var remaining = Int64(total)
        while remaining > 0 {
            var step = remaining
            let now = Int64(frame)
            if let s = scheduler {
                for target in [s.activationFrame, s.incomingStartFrame, s.endFrame, s.startFrame] where target > now {
                    step = min(step, target - now)
                }
            }
            // Deck ends.
            for (_, d) in decks where d.playing && !d.stalled && d.rate > 0 {
                let framesLeft = Int64(((d.duration - d.position) / d.rate * sampleRate).rounded(.up))
                if framesLeft > 0 { step = min(step, framesLeft) }
            }
            for load in pendingLoads where Int64(load.due) > now { step = min(step, Int64(load.due) - now) }
            step = max(1, step)

            let dt = Double(step) / sampleRate
            for id in DeckID.allCases {
                guard var d = decks[id], d.playing, !d.stalled else { continue }
                d.position = min(d.duration, d.position + dt * d.rate)
                if d.position >= d.duration { d.playing = false }
                decks[id] = d
            }
            frame += UInt64(step)
            remaining -= step
            processScheduler()
            let due = pendingLoads.filter { $0.due <= frame }
            pendingLoads.removeAll { $0.due <= frame }
            for load in due { load.resume.resume() }
        }
    }

    private func processScheduler() {
        guard var s = scheduler else { return }
        let now = Int64(frame)
        let incoming: DeckID = s.outgoing == .a ? .b : .a
        if !s.activated, now >= s.activationFrame {
            s.activated = true
            if decks[incoming]?.isLocal == true { decks[incoming]?.rate = s.recipe.tempo.incomingRate }
            if decks[incoming]?.isLocal == false { lastRequestedIncoming = s.recipe.tempo.incomingRate }
        }
        if !s.beat0Seen, now >= s.startFrame {
            s.beat0Seen = true
            beat0Records.append(Beat0Record(frame: frame, positionA: decks[.a]?.position ?? 0, positionB: decks[.b]?.position ?? 0))
        }
        if !s.incomingStarted, now >= s.incomingStartFrame {
            s.incomingStarted = true
            if decks[incoming]?.isLocal == true {
                decks[incoming]?.playing = true
                incomingStartPositions.append((frame, decks[incoming]?.position ?? 0))
            }
        }
        if now >= s.endFrame {
            lastFinished = true
            lastBeat = s.recipe.lengthBeats
            finalsAvailable = true
            scheduler = nil
            log.append("scheduler finished")
            return
        }
        scheduler = s
    }

    func positionAt(_ deck: DeckID) -> Double { decks[deck]?.position ?? 0 }
    var currentFrame: UInt64 { frame }

    // MARK: AutopilotDeckHost

    func isLoaded(_ deck: DeckID) -> Bool { decks[deck]?.loaded ?? false }
    func isPlaying(_ deck: DeckID) -> Bool { decks[deck]?.playing ?? false }
    func isLocal(_ deck: DeckID) -> Bool { decks[deck]?.isLocal ?? true }
    func loadedItem(_ deck: DeckID) -> QueueItem? { decks[deck]?.item }
    func position(_ deck: DeckID) -> (current: Double, duration: Double) {
        (decks[deck]?.position ?? 0, decks[deck]?.duration ?? 0)
    }
    func playbackRate(_ deck: DeckID) -> Double { decks[deck]?.rate ?? 1 }

    func load(_ item: QueueItem, on deck: DeckID, startAt seconds: Double, autoPlay: Bool) async -> Bool {
        log.append("load \(item.title) on \(deck.rawValue) at \(String(format: "%.3f", seconds))")
        if loadLatencyFrames > 0 {
            await withCheckedContinuation { c in pendingLoads.append((frame + loadLatencyFrames, c)) }
        }
        if failingLoads.contains(item.trackID) { return false }
        decks[deck] = Deck(item: item, isLocal: item.source.isLocal, position: seconds,
                           duration: item.durationSeconds ?? 0, playing: autoPlay)
        return true
    }

    func setPlaying(_ deck: DeckID, _ playing: Bool) {
        log.append("setPlaying \(deck.rawValue) \(playing)")
        setPlayingLog.append((deck, playing, frame))
        let isLoaded = decks[deck]?.loaded ?? false
        decks[deck]?.playing = playing && isLoaded
    }
    func seek(_ deck: DeckID, to seconds: Double) {
        log.append("seek \(deck.rawValue) \(String(format: "%.3f", seconds))")
        let duration = decks[deck]?.duration ?? 0
        decks[deck]?.position = min(max(0, seconds), duration)
    }
    func setRate(_ deck: DeckID, _ rate: Double) {
        setRateLog.append((deck, rate, frame))
        decks[deck]?.rate = rate
    }
    func setTrim(_ deck: DeckID, dB: Float) {
        log.append("setTrim \(deck.rawValue) \(dB)")
        decks[deck]?.trim = dB
    }
    func prepareForTransition(outgoing: DeckID) { log.append("prepare \(outgoing.rawValue)") }
    func restoreAfterTransition() { log.append("restore") }

    var engineFrame: UInt64 { frame }

    func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64, framesPerBeat: Double) -> Bool {
        log.append("startTransition \(recipe.kind.rawValue)")
        guard !rejectStart, scheduler == nil else { return false }
        armRecords.append(ArmRecord(frame: frame, positionOutgoing: decks[outgoing]?.position ?? 0,
                                    rateOutgoing: decks[outgoing]?.rate ?? 1, recipe: recipe, outgoing: outgoing,
                                    startFrame: startFrame, framesPerBeat: framesPerBeat))
        func f(_ beat: Double) -> Int64 { Int64((beat * framesPerBeat).rounded()) }
        var earliest = min(0, recipe.incomingStartBeat)
        for lane in recipe.lanes { if let p = lane.points.first { earliest = min(earliest, p.beat) } }
        for e in recipe.fxEvents { earliest = min(earliest, e.beat) }
        let start = Int64(startFrame)
        scheduler = Scheduler(recipe: recipe, outgoing: outgoing, startFrame: start, framesPerBeat: framesPerBeat,
                              activationFrame: start + f(earliest), incomingStartFrame: start + f(recipe.incomingStartBeat),
                              endFrame: start + f(recipe.lengthBeats))
        lastFinished = false
        lastRequestedIncoming = nil
        finalsAvailable = false
        processScheduler()
        return true
    }

    func cancelTransition() {
        log.append("cancelTransition")
        if let s = scheduler {
            lastBeat = (Double(frame) - Double(s.startFrame)) / s.framesPerBeat
            finalsAvailable = s.activated
            scheduler = nil
            lastFinished = false
        }
    }

    func transitionSnapshot() -> AutopilotTransitionSnapshot {
        if let s = scheduler {
            return AutopilotTransitionSnapshot(isActive: true, beat: (Double(frame) - Double(s.startFrame)) / s.framesPerBeat,
                                               finished: false, requestedOutgoingRate: nil,
                                               requestedIncomingRate: lastRequestedIncoming)
        }
        return AutopilotTransitionSnapshot(isActive: false, beat: lastBeat, finished: lastFinished,
                                           requestedOutgoingRate: nil, requestedIncomingRate: lastRequestedIncoming)
    }

    func adoptTransitionFinalState() { log.append("adopt") }

    func liveBeat(_ deck: DeckID) -> AutopilotLiveBeat? {
        guard let grid = streamGrids[deck], let d = decks[deck], d.playing, !d.isLocal else { return nil }
        let beatsPos = (d.position - grid.first) * grid.bpm / 60 + (streamPhaseOffsetBeats[deck] ?? 0)
        let whole = beatsPos.rounded(.down)
        let frac = beatsPos - whole
        let heardBPM = grid.bpm * d.rate
        let beatFrame = Double(frame) - frac * 60 / heardBPM * sampleRate
        return AutopilotLiveBeat(bpm: heardBPM, confidence: 0.9, beatEngineFrame: UInt64(max(0, beatFrame.rounded())),
                                 trackSecondsAtBeat: grid.first + whole * 60 / grid.bpm)
    }
}

@MainActor
final class FakeAnalysis: AutopilotAnalysisProviding {
    var cache: [String: TrackAnalysis] = [:]
    var computable: [String: TrackAnalysis] = [:]
    var live: [String: TrackAnalysis] = [:]
    var hanging: Set<String> = []
    var analyzeCalls: [String] = []

    func cachedAnalysis(for item: QueueItem) -> TrackAnalysis? { cache[item.trackID] }
    func analyze(_ item: QueueItem) async -> TrackAnalysis? {
        analyzeCalls.append(item.trackID)
        if hanging.contains(item.trackID) {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        }
        if let r = cache[item.trackID] { return r }
        if let r = computable[item.trackID] {
            cache[item.trackID] = r
            return r
        }
        return nil
    }
    func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? {
        live[item.trackID] ?? cache[item.trackID]
    }
}

@MainActor
final class FakeQueue: AutopilotQueueAccess {
    var items: [QueueItem] = []
    var played: [UUID] = []
    func nextUnplayed() -> QueueItem? { items.first { !played.contains($0.id) } }
    func markPlayed(_ id: UUID) { if !played.contains(id) { played.append(id) } }
}

// MARK: - Rig

@MainActor
struct Rig {
    let host = FakeHost()
    let provider = FakeAnalysis()
    let fakeQueue = FakeQueue()
    let controller: AutopilotController

    init(settings: AutopilotSettings = AutopilotSettings()) {
        controller = AutopilotController(queue: QueueModel(), settings: settings, queueAccess: fakeQueue)
        controller.host = host
        controller.analysis = provider
    }

    @discardableResult
    func add(_ title: String, local: Bool = true, duration: Double = 200, analysis: TrackAnalysis? = nil,
             computable: Bool = false) -> QueueItem {
        let id = local ? "/music/\(title).wav" : String(title.prefix(11)).padding(toLength: 11, withPad: "x", startingAt: 0)
        let item = QueueItem(source: local ? .local(path: id) : .youtube(videoID: id), title: title, artist: "Artist \(title)",
                             durationSeconds: duration)
        fakeQueue.items.append(item)
        if let analysis {
            if computable { provider.computable[item.trackID] = analysis } else { provider.cache[item.trackID] = analysis }
        }
        return item
    }

    func pump() async { for _ in 0..<8 { await Task.yield() } }

    func step(_ seconds: Double = 0.1) async {
        host.advance(seconds: seconds)
        controller.tick()
        await pump()
    }

    /// Steps until `condition` holds; returns false on timeout (audio-clock seconds).
    @discardableResult
    func run(timeout: Double, step dt: Double = 0.1, until condition: () -> Bool) async -> Bool {
        var elapsed = 0.0
        while elapsed < timeout {
            if condition() { return true }
            await step(dt)
            elapsed += dt
        }
        return condition()
    }

    /// Starts the controller and lets the first track load and play.
    func startAndPlayFirst() async {
        controller.start()
        await pump()
        await step(0.1)
    }
}

// MARK: - Analysis builders

func gridKey(_ camelot: String) -> MusicalKey {
    let minor = camelot.hasSuffix("A")
    let number = Int(camelot.dropLast())!
    for pc in 0..<12 {
        let k = MusicalKey(pitchClass: pc, isMinor: minor)
        if k.camelotNumber == number && k.isMinor == minor { return k }
    }
    fatalError("bad camelot")
}

func makeAnalysis(bpm: Double = 128, key: String? = "8A", energy: Double = 6, duration: Double = 200,
                  firstBeat: Double = 0.2, firstPhrase: Int = 0, confidence: Double = 0.9,
                  source: AnalysisSource = .offline, loudness: Double? = nil, phrases: Bool = true) -> TrackAnalysis {
    let grid = BeatGrid(bpm: bpm, firstBeatSeconds: firstBeat, beatsPerBar: 4, downbeatPhase: 0, confidence: confidence)
    let total = Int(grid.beatIndex(at: duration).rounded(.down))
    var map: PhraseMap?
    if phrases {
        let starts = Array(stride(from: firstPhrase, through: total - 32, by: 32))
        map = PhraseMap(phraseStartBeats: starts, introEndBeat: firstPhrase + 32,
                        outroStartBeat: max(firstPhrase + 32, (total / 32 - 1) * 32))
    }
    let bars = max(1, Int(duration / (grid.secondsPerBeat * 4)))
    let profile = EnergyProfile(score: energy, curve: [Float](repeating: 0.5, count: bars),
                                vocalPresence: [Float](repeating: 0.1, count: bars), curveIsPerBar: true)
    return TrackAnalysis(source: source, durationSeconds: duration, grid: grid, phrases: map,
                         key: key.map { gridKey($0) }, energy: profile,
                         loudness: loudness.map { LoudnessInfo(integratedLUFS: $0, peakDBFS: -1) })
}

// MARK: - Tests

@MainActor
final class AutopilotControllerTests: XCTestCase {

    /// Two 200 s local tracks: A 128 BPM (8A), B 126 BPM (9A) with a 32-beat intro (so a pre-roll exists).
    private func localPair(_ rig: Rig) -> (QueueItem, QueueItem) {
        let a = rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", loudness: -8))
        let b = rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32, loudness: -13))
        return (a, b)
    }

    // MARK: Local -> local

    func testLocalToLocalArmsAtThePlannedPhraseStartWithinOneFrame() async throws {
        let rig = Rig()
        let (a, b) = localPair(rig)
        await rig.startAndPlayFirst()
        XCTAssertTrue(rig.host.isPlaying(.a))
        XCTAssertEqual(rig.host.decks[.a]?.item?.id, a.id)
        XCTAssertTrue(rig.fakeQueue.played.contains(a.id), "the first track is marked played when it starts")
        XCTAssertEqual(rig.controller.nextItem?.id, b.id)

        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "a transition must be armed (log: \(rig.host.log.suffix(8)))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertEqual(arm.recipe.kind, .eqBlend)
        XCTAssertEqual(arm.recipe.lengthBeats, 32)
        XCTAssertEqual(arm.recipe.incomingStartBeat, -8, "8 beats of inaudible pre-roll")

        // R1: beat 0 of the transition is a phrase start (multiple of 32 beats) of the outgoing grid.
        let spbA = 60.0 / 128
        let positionAtStart = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000 * arm.rateOutgoing
        let phraseIndex = (positionAtStart - 0.2) / (32 * spbA)
        XCTAssertEqual(phraseIndex, phraseIndex.rounded(), accuracy: 2e-5, "transition starts on a phrase boundary")
        XCTAssertEqual(arm.framesPerBeat, 48000 * 60 / 128, accuracy: 1e-9)

        // The fake clock actually reaches beat 0 on the outgoing grid at the armed frame (±1 frame).
        let finished = await rig.run(timeout: 120) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        let beat0 = try XCTUnwrap(rig.host.beat0Records.first)
        XCTAssertEqual(beat0.frame, arm.startFrame)
        let expectedBeat0Seconds = 0.2 + phraseIndex.rounded() * 32 * spbA
        XCTAssertEqual(beat0.positionA, expectedBeat0Seconds, accuracy: 1.5 / 48000, "startFrame within ±1 frame of the phrase start")

        // R2: the incoming's phrase-start downbeat (beat 32 of B) lands on transition beat 0.
        let gridB = try XCTUnwrap(rig.provider.cache[b.trackID]?.grid)
        XCTAssertEqual(beat0.positionB, gridB.time(ofBeat: 32), accuracy: 2.0 / 48000, "downbeat on downbeat")
        // It started playing at the pre-roll position (8 beats before the phrase).
        let started = try XCTUnwrap(rig.host.incomingStartPositions.first)
        XCTAssertEqual(started.position, gridB.time(ofBeat: 24), accuracy: 1e-6)
        XCTAssertEqual(Int64(started.frame), Int64(arm.startFrame) - Int64(8 * arm.framesPerBeat))
        // Tempo matched by the scheduler's rate (A 128 / B 126).
        XCTAssertEqual(arm.recipe.tempo.incomingRate, 128.0 / 126.0, accuracy: 1e-9)
    }

    func testCallOrderAndHandoverAfterTheTransition() async throws {
        let rig = Rig()
        let (a, b) = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let done = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(done)
        await rig.step(0.1)

        let log = rig.host.log
        let prepare = try XCTUnwrap(log.lastIndex(of: "prepare A"))
        let start = try XCTUnwrap(log.firstIndex { $0.hasPrefix("startTransition") })
        XCTAssertLessThan(prepare, start, "decks are normalised before the recipe is armed")
        let finished = try XCTUnwrap(log.firstIndex(of: "scheduler finished"))
        let adopt = try XCTUnwrap(log.lastIndex(of: "adopt"))
        let restore = try XCTUnwrap(log.lastIndex(of: "restore"))
        XCTAssertGreaterThan(adopt, finished)
        XCTAssertGreaterThan(restore, adopt, "final state is adopted before the curve is restored (decision 6)")

        // Queue advance: both played, B is now the playing deck, A is parked.
        XCTAssertTrue(rig.fakeQueue.played.contains(b.id))
        XCTAssertEqual(rig.fakeQueue.played, [a.id, b.id])
        XCTAssertFalse(rig.host.isPlaying(.a))
        XCTAssertTrue(rig.host.isPlaying(.b))
        XCTAssertEqual(rig.host.playbackRate(.a), 1.0, "the parked deck is reset to native")
        XCTAssertNil(rig.controller.nextItem)
        XCTAssertEqual(rig.controller.phase, .playing(secondsToMix: nil))

        // Loudness trim: target -10 LUFS; B is -13 LUFS so +3 dB. A (-8) got -2 dB.
        XCTAssertEqual(try XCTUnwrap(rig.host.decks[.b]?.trim), 3, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(rig.host.decks[.a]?.trim), -2, accuracy: 1e-4)
    }

    func testPhasesAcrossTheTransitionAndPlanSummary() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        var seen: [String] = []
        func note() {
            let label: String
            switch rig.controller.phase {
            case .off: label = "off"
            case .waitingForTracks: label = "waiting"
            case .playing: label = "playing"
            case .preparing: label = "preparing"
            case .armed: label = "armed"
            case .transitioning: label = "transitioning"
            case .recovering: label = "recovering"
            }
            if seen.last != label { seen.append(label) }
        }
        let done = await rig.run(timeout: 200) { note(); return rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(done)
        XCTAssertEqual(seen, Array(["playing", "preparing", "playing", "armed", "transitioning", "playing"].prefix(seen.count)),
                       "phase order must be monotonic: \(seen)")
        XCTAssertTrue(seen.contains("armed"))
        XCTAssertTrue(seen.contains("transitioning"))
        // Summary format: "<recipe> · 8A → 9A · 128 → 126 BPM" (checked while it was planned).
        let rig2 = Rig()
        _ = localPair(rig2)
        await rig2.startAndPlayFirst()
        let summary = try XCTUnwrap(rig2.controller.planSummary)
        XCTAssertTrue(summary.contains("EQ blend"), summary)
        XCTAssertTrue(summary.contains("8A → 9A"), summary)
        XCTAssertTrue(summary.contains("128 → 126 BPM"), summary)
    }

    func testNonUnityOutgoingRateScalesFramesPerBeatAndStartFrame() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        rig.host.decks[.a]?.rate = 1.02
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertEqual(arm.rateOutgoing, 1.02)
        XCTAssertEqual(arm.framesPerBeat, 48000 * 60 / (128 * 1.02), accuracy: 1e-9)
        // Incoming matches the *effective* outgoing tempo: 128 * 1.02 / 126.
        XCTAssertEqual(arm.recipe.tempo.incomingRate, 128 * 1.02 / 126, accuracy: 1e-9)
        let finished = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        let beat0 = try XCTUnwrap(rig.host.beat0Records.first)
        let k = ((beat0.positionA - 0.2) / (32 * 60.0 / 128)).rounded()
        XCTAssertEqual(beat0.positionA, 0.2 + k * 32 * 60.0 / 128, accuracy: 1.5 / 48000 * 1.02)
    }

    // MARK: Queue and fallbacks

    func testLoadFailureSkipsTheItemAndPlansTheNext() async throws {
        let rig = Rig()
        let a = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let bad = rig.add("Broken", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let c = rig.add("Charlie", analysis: makeAnalysis(bpm: 128, key: "9A", firstPhrase: 32))
        rig.host.failingLoads = [bad.trackID]
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140

        var sawRecovery = false
        let done = await rig.run(timeout: 200) {
            if case .recovering(let reason) = rig.controller.phase, reason.contains("Broken") { sawRecovery = true }
            return rig.host.log.contains("scheduler finished")
        }
        XCTAssertTrue(done)
        XCTAssertTrue(sawRecovery, "the skip is reported through .recovering")
        XCTAssertTrue(rig.fakeQueue.played.contains(bad.id), "the unloadable item is skipped")
        XCTAssertEqual(rig.host.decks[.b]?.item?.id, c.id, "the following item takes its place")
        XCTAssertEqual(rig.host.armRecords.count, 1)
        _ = a
    }

    func testEndOfQueueWaitsForTracksAndResumesWhenOneIsAdded() async throws {
        let rig = Rig()
        let a = rig.add("Alpha", duration: 60, analysis: makeAnalysis(bpm: 128, duration: 60))
        await rig.startAndPlayFirst()
        XCTAssertEqual(rig.controller.phase, .playing(secondsToMix: nil))
        XCTAssertNil(rig.controller.nextItem)
        rig.host.decks[.a]?.position = 50
        let ended = await rig.run(timeout: 20) { !rig.host.isPlaying(.a) }
        XCTAssertTrue(ended)
        await rig.step(0.1)
        XCTAssertEqual(rig.controller.phase, .waitingForTracks)
        XCTAssertTrue(rig.controller.isEnabled)
        XCTAssertTrue(rig.host.armRecords.isEmpty, "nothing to mix into")

        // New material arrives: playback resumes on its own.
        let b = rig.add("Bravo", duration: 60, analysis: makeAnalysis(bpm: 128, duration: 60))
        await rig.step(0.1)
        await rig.step(0.1)
        XCTAssertTrue(rig.host.isPlaying(.b) || rig.host.isPlaying(.a))
        let playing: DeckID = rig.host.isPlaying(.b) ? .b : .a
        XCTAssertEqual(rig.host.decks[playing]?.item?.id, b.id)
        XCTAssertEqual(rig.fakeQueue.played, [a.id, b.id])
    }

    func testStopCancelsARunningTransitionAndHoldsValues() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let mixing = await rig.run(timeout: 100) {
            if case .transitioning(let beat, _) = rig.controller.phase { return beat > 4 }
            return false
        }
        XCTAssertTrue(mixing)
        let framesBefore = rig.host.frame
        rig.controller.stop()
        XCTAssertEqual(rig.controller.phase, .off)
        XCTAssertFalse(rig.controller.isEnabled)
        let log = rig.host.log
        let cancel = try XCTUnwrap(log.lastIndex(of: "cancelTransition"))
        let adopt = try XCTUnwrap(log.lastIndex(of: "adopt"))
        let restore = try XCTUnwrap(log.lastIndex(of: "restore"))
        XCTAssertLessThan(cancel, adopt, "the held values are adopted after the cancel")
        XCTAssertLessThan(adopt, restore)
        XCTAssertFalse(rig.host.transitionSnapshot().isActive)
        // Playback is untouched and the controller no longer acts.
        XCTAssertTrue(rig.host.isPlaying(.a) && rig.host.isPlaying(.b))
        let count = rig.host.log.count
        for _ in 0..<5 { await rig.step(0.1) }
        XCTAssertEqual(rig.host.log.count, count, "a stopped controller issues no commands")
        XCTAssertGreaterThan(rig.host.frame, framesBefore)
        XCTAssertNil(rig.controller.planSummary)
    }

    func testStopWhileOnlyArmedRestoresTheCurveWithoutAdoptingStaleState() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        guard case .armed = rig.controller.phase else { return XCTFail("expected .armed, got \(rig.controller.phase)") }
        rig.controller.stop()
        XCTAssertFalse(rig.host.log.suffix(3).contains("adopt"), "a transition that never started has no final state to adopt")
        XCTAssertEqual(rig.host.log.last, "restore")
        XCTAssertFalse(rig.host.transitionSnapshot().isActive)
    }

    func testSkipToNextPlansTheNearestPhraseAndAShortBlend() async throws {
        var settings = AutopilotSettings()
        settings.preferredLengthBeats = 32
        let rig = Rig(settings: settings)
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 20
        for _ in 0..<3 { await rig.step(0.1) }
        XCTAssertTrue(rig.host.armRecords.isEmpty, "nothing is due yet")

        let skipFrame = rig.host.frame
        let skipPosition = rig.host.positionAt(.a)
        rig.controller.skipToNext()
        await rig.pump()
        let armed = await rig.run(timeout: 40) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "skip must arm quickly (log: \(rig.host.log.suffix(6)))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertLessThanOrEqual(arm.recipe.lengthBeats, 16, "skip shortens the blend to 16 beats")
        let spb = 60.0 / 128
        let positionAtStart = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000
        let phrase = (positionAtStart - 0.2) / (32 * spb)
        XCTAssertEqual(phrase, phrase.rounded(), accuracy: 2e-5, "the skip transition still starts on a phrase boundary")
        XCTAssertGreaterThan(positionAtStart, skipPosition, "it starts in the future")
        XCTAssertLessThan(positionAtStart - skipPosition, 32 * spb * 1.0 + 4 + 8, "and at the NEAREST upcoming phrase")
        XCTAssertGreaterThan(Double(arm.startFrame) - Double(skipFrame), 0)
    }

    func testUserPauseHoldsAutopilotUntilPlaybackResumes() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 100
        for _ in 0..<5 { await rig.step(0.1) }
        rig.host.decks[.a]?.playing = false          // the user hits pause
        await rig.step(0.1)
        XCTAssertEqual(rig.controller.phase, .recovering(reason: "paused by user"))
        XCTAssertTrue(rig.controller.isEnabled, "autopilot stays enabled")
        let loadsBefore = rig.host.log.filter { $0.hasPrefix("load") }.count
        // Time passes on the audio clock; nothing is loaded, armed or started.
        for _ in 0..<80 { await rig.step(0.25) }
        XCTAssertEqual(rig.host.log.filter { $0.hasPrefix("load") }.count, loadsBefore)
        XCTAssertTrue(rig.host.armRecords.isEmpty)
        XCTAssertEqual(rig.controller.phase, .recovering(reason: "paused by user"))
        XCTAssertFalse(rig.host.isPlaying(.b))

        rig.host.decks[.a]?.playing = true
        await rig.step(0.1)
        XCTAssertNotEqual(rig.controller.phase, .recovering(reason: "paused by user"))
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "after resuming it carries on and mixes")
    }

    func testSettingsChangeReplansBeforeAndAfterArming() async throws {
        var settings = AutopilotSettings()
        settings.style = .smart
        let rig = Rig(settings: settings)
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        let before = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(before.hasPrefix("32-beat EQ blend"), before)

        rig.controller.settings.preferredLengthBeats = 16
        await rig.step(0.1)
        let after = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(after.hasPrefix("16-beat EQ blend"), "the plan follows the new setting: \(after)")

        // Armed but not yet running: a change cancels the arm and re-arms with the new recipe.
        rig.controller.settings.preferredLengthBeats = 32
        await rig.step(0.1)
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        XCTAssertEqual(rig.host.armRecords.last?.recipe.lengthBeats, 32)
        rig.controller.settings.preferredLengthBeats = 16
        await rig.step(0.1)
        XCTAssertEqual(rig.host.log.filter { $0 == "cancelTransition" }.count, 1, "armed-but-not-started is cancelled")
        let rearmed = await rig.run(timeout: 60) { rig.host.armRecords.count == 2 }
        XCTAssertTrue(rearmed, "and armed again (log: \(rig.host.log.suffix(8)))")
        XCTAssertEqual(rig.host.armRecords.last?.recipe.lengthBeats, 16)
        let finished = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        XCTAssertEqual(rig.host.beat0Records.count, 1, "only the re-armed transition ran")
    }

    // MARK: R10: fail musical, never silent

    func testEmergencyWhenTheNextTracksAnalysisNeverArrivesStillMixesBeforeTheEnd() async throws {
        let rig = Rig()
        let a = rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
        let b = rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"), computable: true)
        rig.provider.hanging = [b.trackID]                    // analyze() never returns
        await rig.startAndPlayFirst()
        XCTAssertEqual(rig.host.decks[.a]?.item?.id, a.id)
        rig.host.decks[.a]?.position = 150
        for _ in 0..<30 { await rig.step(0.1) }
        XCTAssertTrue(rig.host.armRecords.isEmpty, "still waiting for the analysis")
        rig.host.decks[.a]?.position = 178                    // inside the 20 s emergency window (22 s left at 1x)
        let armed = await rig.run(timeout: 30) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "R10: arm a grid-less fallback instead of letting the track run out")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertTrue(arm.recipe.kind == .echoOut || arm.recipe.kind == .quickCut, "\(arm.recipe.kind)")
        XCTAssertFalse(arm.recipe.requiresBeatMatch)

        // Dead air check: the outgoing is still audible until the incoming plays.
        var deadAir = false
        var incomingPlaying = false
        let done = await rig.run(timeout: 60, step: 0.05) {
            if rig.host.isPlaying(.b) { incomingPlaying = true }
            if !rig.host.isPlaying(.a) && !rig.host.isPlaying(.b) && !incomingPlaying { deadAir = true }
            return rig.host.log.contains("scheduler finished")
        }
        XCTAssertTrue(done)
        XCTAssertFalse(deadAir, "never silent")
        XCTAssertTrue(incomingPlaying)
        XCTAssertTrue(rig.host.isPlaying(.b))
    }

    func testJoiningLateRetimesToTheNextPhraseInsteadOfStartingInThePast() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        // Jump well past the planned mix (planned beat 0 is around 165 s): 172 s into a 200 s track.
        rig.host.decks[.a]?.position = 172
        let armed = await rig.run(timeout: 30) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertGreaterThanOrEqual(Int64(arm.startFrame), Int64(arm.frame), "never armed in the past")
        let finished = await rig.run(timeout: 120) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        XCTAssertTrue(rig.host.isPlaying(.b), "the incoming is up before the outgoing ran out")
    }

    func testEngineBusyIsRetriedNotFatal() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        rig.host.rejectStart = true
        var sawBusy = false
        _ = await rig.run(timeout: 60) {
            if case .recovering(let r) = rig.controller.phase, r.contains("engine busy") { sawBusy = true }
            return sawBusy
        }
        XCTAssertTrue(sawBusy, "phase \(rig.controller.phase) log \(rig.host.log.suffix(8))")
        rig.host.rejectStart = false
        let armed = await rig.run(timeout: 20) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
    }

    // MARK: Streaming incoming

    private func streamSetup(_ rig: Rig, bAnalysis: TrackAnalysis?) -> (QueueItem, QueueItem) {
        let a = rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
        let b = rig.add("Bravo", local: false, duration: 200, analysis: bAnalysis)
        rig.host.streamGrids[.b] = (bpm: 126, first: 0.31)
        return (a, b)
    }

    func testStreamingIncomingGetsTempoRateAndPhaseLockCommands() async throws {
        let rig = Rig()
        // The stream's cached analysis has a 64-beat intro so there is room to lead (>12 s of audio).
        _ = streamSetup(rig, bAnalysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64))
        rig.host.streamPhaseOffsetBeats[.b] = 0.12            // the stream is audibly late/early by 0.12 beat
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "log: \(rig.host.log.suffix(8))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertTrue(arm.recipe.requiresBeatMatch)
        let incomingRate = arm.recipe.tempo.incomingRate
        XCTAssertEqual(incomingRate, 128.0 / 126.0, accuracy: 1e-9)

        // The stream was loaded earlier than the planned start so live beat tracking can lock.
        let loadLine = try XCTUnwrap(rig.host.log.first { $0.contains("load Bravo on B") })
        let loadedAt = Double(loadLine.components(separatedBy: " at ").last!)!
        let gridB = BeatGrid(bpm: 126, firstBeatSeconds: 0.31, confidence: 0.9)
        let plannedStart = gridB.time(ofBeat: 64 - 8)
        XCTAssertEqual(loadedAt, plannedStart - 12, accuracy: 1e-3, "12 s lead before the pre-roll start")

        let finished = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        let bRates = rig.host.setRateLog.filter { $0.deck == .b }
        XCTAssertFalse(bRates.isEmpty, "the controller sets the stream's rate")
        XCTAssertEqual(bRates.first?.rate ?? 0, incomingRate, accuracy: 1e-9, "first the planned tempo rate")
        XCTAssertGreaterThan(bRates.count, 3, "phase-lock commands are issued")
        let playB = try XCTUnwrap(rig.host.setPlayingLog.first { $0.deck == .b && $0.playing })
        // Played about `latency + lead` ahead of the incoming start so it arrives on its position.
        let startFrameOfIncoming = Int64(arm.startFrame) - Int64(8 * arm.framesPerBeat)
        XCTAssertLessThan(Int64(playB.frame), startFrameOfIncoming)
        // Corrections stay inside the clamps (±1.5% pre-roll, ±0.6% audible) around the tempo rate.
        let beat0Frame = arm.startFrame
        for r in bRates.dropFirst() {
            let rel = r.rate / incomingRate - 1
            if r.frame >= beat0Frame { XCTAssertLessThanOrEqual(abs(rel), 0.0061, "audible clamp, rate \(r.rate)") }
            else { XCTAssertLessThanOrEqual(abs(rel), 0.0151, "pre-roll clamp, rate \(r.rate)") }
        }
        // The stream was ahead (positive offset): the controller slowed it first.
        let firstCorrection = try XCTUnwrap(bRates.dropFirst().first)
        XCTAssertLessThan(firstCorrection.rate, incomingRate, "incoming ahead -> slow it down")
        XCTAssertEqual(rig.host.decks[.b]?.item?.title, "Bravo")
        XCTAssertTrue(rig.host.isPlaying(.b))
    }

    func testStreamingPhaseErrorShrinksUnderControl() async throws {
        let rig = Rig()
        _ = streamSetup(rig, bAnalysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64))
        rig.host.streamPhaseOffsetBeats[.b] = 0.1
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        var errors: [Double] = []
        let gridA = BeatGrid(bpm: 128, firstBeatSeconds: 0.2, confidence: 0.9)
        func error() -> Double? {
            guard let live = rig.host.liveBeat(.b) else { return nil }
            let pa = gridA.beatIndex(at: rig.host.positionAt(.a))
            let heard = pa - pa.rounded(.down)
            let sr = 48000.0
            let beats = (Double(rig.host.frame) - Double(live.beatEngineFrame)) / (sr * 60 / live.bpm)
            let pb = beats - beats.rounded(.down)
            return PhaseLockController.wrappedBeatError(pb - heard) * 60 / 128 * 1000   // ms, + = incoming ahead
        }
        let done = await rig.run(timeout: 200, step: 0.1) {
            if rig.host.isPlaying(.b), rig.host.isPlaying(.a), let e = error() { errors.append(e) }
            return rig.host.log.contains("scheduler finished")
        }
        XCTAssertTrue(done)
        let first = try XCTUnwrap(errors.first)
        let last = try XCTUnwrap(errors.last)
        XCTAssertGreaterThan(abs(first), 40, "started clearly off (\(first) ms)")
        XCTAssertLessThan(abs(last), abs(first) * 0.5, "the lock pulls it in: \(first) ms -> \(last) ms")
    }

    func testStreamWithoutAGridGetsAGridlessTransitionStartedOnTime() async throws {
        let rig = Rig()
        rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
        rig.add("Bravo", local: false, duration: 200, analysis: nil)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 80) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertFalse(arm.recipe.requiresBeatMatch)
        let finished = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        // Played `latency` before its start beat (0.12 s default) so audio is up on the beat.
        let playB = try XCTUnwrap(rig.host.setPlayingLog.first { $0.deck == .b && $0.playing })
        let incomingStart = Int64(arm.startFrame) + Int64((arm.recipe.incomingStartBeat * arm.framesPerBeat).rounded())
        let leadFrames = incomingStart - Int64(playB.frame)
        XCTAssertEqual(Double(leadFrames) / 48000, rig.controller.streamStartLatencySeconds, accuracy: 0.11)
        XCTAssertGreaterThanOrEqual(leadFrames, 0)
        XCTAssertTrue(rig.host.setRateLog.contains { $0.deck == .b })
    }

    func testStalledStreamCancelsKeepsOutgoingPlayingRetriesThenSkips() async throws {
        let rig = Rig()
        let (_, b) = streamSetup(rig, bAnalysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64))
        let c = rig.add("Charlie", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140

        // Wait for the stream to be started, then stall it.
        let started = await rig.run(timeout: 80) { rig.host.isPlaying(.b) }
        XCTAssertTrue(started)
        rig.host.decks[.b]?.stalled = true
        let before = rig.host.frame
        var recoveringStalled = false
        let cancelled = await rig.run(timeout: 10) {
            if case .recovering(let r) = rig.controller.phase, r.contains("stalled") { recoveringStalled = true }
            return rig.host.log.contains("cancelTransition")
        }
        XCTAssertTrue(cancelled, "a stall cancels the transition")
        let waited = Double(rig.host.frame - before) / 48000
        XCTAssertGreaterThanOrEqual(waited, 2.9, "after ~3 s of no progress, not before")
        XCTAssertLessThan(waited, 4.5)
        await rig.pump()
        XCTAssertTrue(recoveringStalled || { if case .recovering = rig.controller.phase { return true } else { return false } }())
        XCTAssertTrue(rig.host.isPlaying(.a), "the outgoing keeps playing")
        XCTAssertFalse(rig.host.isPlaying(.b), "the stalled stream is dropped")
        XCTAssertTrue(rig.host.log.contains("prepare A"), "mixer is normalised for the outgoing deck")
        XCTAssertEqual(rig.host.log.last(where: { $0 == "restore" || $0 == "adopt" }), "restore")
        XCTAssertFalse(rig.fakeQueue.played.contains(b.id), "first stall: retry, not skip")

        // The retry stalls too: the item is skipped and the next one is used.
        rig.host.decks[.b]?.stalled = false
        rig.host.decks[.a]?.position = 140
        var stalledAgain = false
        let second = await rig.run(timeout: 80) {
            if rig.host.isPlaying(.b), rig.host.decks[.b]?.item?.id == b.id, !stalledAgain {
                rig.host.decks[.b]?.stalled = true
                stalledAgain = true
            }
            return rig.fakeQueue.played.contains(b.id)
        }
        XCTAssertTrue(second, "second stall skips the item (log: \(rig.host.log.suffix(6)))")
        rig.host.decks[.b]?.stalled = false
        rig.host.decks[.a]?.position = 140
        let next = await rig.run(timeout: 80) { rig.host.decks[.b]?.item?.id == c.id }
        XCTAssertTrue(next, "and the controller moves on to \(c.title)")
    }

    // MARK: Variety memory and the real queue

    func testVarietyMemoryAcrossFiveTracksNeverRepeatsKindAndLengthThreeTimes() async throws {
        var settings = AutopilotSettings()
        settings.style = .variety
        settings.prerollSeconds = 30
        let rig = Rig(settings: settings)
        for i in 0..<6 {
            rig.add("Track\(i)", duration: 170, analysis: makeAnalysis(bpm: 126 + Double(i % 3), key: ["8A", "9A", "8B", "9A", "10A", "9B"][i],
                                                                         duration: 170, firstPhrase: 32))
        }
        await rig.startAndPlayFirst()
        var count = 0
        while count < 5 {
            let deck = rig.host.isPlaying(.a) ? DeckID.a : .b
            rig.host.decks[deck]?.position = 100
            let before = rig.host.armRecords.count
            let ok = await rig.run(timeout: 150) { rig.host.armRecords.count > before && rig.host.log.last == "scheduler finished" ||
                (rig.host.armRecords.count > before && !rig.host.transitionSnapshot().isActive) }
            XCTAssertTrue(ok, "transition \(count) completes (log \(rig.host.log.suffix(5)))")
            if !ok { break }
            await rig.step(0.2)
            count += 1
        }
        let signatures = rig.host.armRecords.map { "\($0.recipe.kind.rawValue)-\(Int($0.recipe.lengthBeats))" }
        XCTAssertGreaterThanOrEqual(signatures.count, 5)
        for i in 2..<signatures.count {
            XCTAssertFalse(signatures[i] == signatures[i - 1] && signatures[i] == signatures[i - 2],
                           "R9: \(signatures)")
        }
    }

    func testRealQueueModelDrivesTheController() async throws {
        // Skips itself while QueueModel is still the scaffold stub.
        let queue = QueueModel()
        let probe = QueueItem(source: .local(path: "/probe.wav"), title: "probe", artist: "x")
        queue.append([probe])
        try XCTSkipIf(queue.upcoming.isEmpty, "QueueModel is not implemented in this tree yet (B2)")
        queue.clear()

        let host = FakeHost()
        let provider = FakeAnalysis()
        let controller = AutopilotController(queue: queue)
        controller.host = host
        controller.analysis = provider
        let a = QueueItem(source: .local(path: "/music/A.wav"), title: "A", artist: "a", durationSeconds: 200)
        let b = QueueItem(source: .local(path: "/music/B.wav"), title: "B", artist: "b", durationSeconds: 200)
        provider.cache[a.trackID] = makeAnalysis(bpm: 128, key: "8A")
        provider.cache[b.trackID] = makeAnalysis(bpm: 128, key: "9A", firstPhrase: 32)
        queue.append([a, b])
        controller.start()
        for _ in 0..<8 { await Task.yield() }
        host.advance(seconds: 0.1)
        controller.tick()
        for _ in 0..<8 { await Task.yield() }
        XCTAssertTrue(host.isPlaying(.a))
        XCTAssertEqual(queue.playedIDs, [a.id])
        XCTAssertEqual(controller.nextItem?.id, b.id)
        controller.stop()
    }
}
