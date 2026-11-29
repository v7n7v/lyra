#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
@testable import LyraCore
@testable import LyraDSP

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

    /// Regression (found in the live app): with a key clash the planner picks a non-blend kind
    /// (echo out). Skipping must still pull that transition forward to the nearest phrase instead of
    /// leaving it at the end of the track.
    func testSkipPullsANonBlendTransitionForwardToTheNearestPhrase() async throws {
        let rig = Rig()
        // Grids below the beat-match threshold (as the live demo tracks measured): the plan is non-beatmatched.
        _ = rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 124, key: "8A", confidence: 0.5, loudness: -8))
        _ = rig.add("Clash", duration: 200, analysis: makeAnalysis(bpm: 126, key: "3A", firstBeat: 0.31, firstPhrase: 32,
                                                                   confidence: 0.5, loudness: -9))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 20
        for _ in 0..<3 { await rig.step(0.1) }
        XCTAssertTrue(rig.host.armRecords.isEmpty, "nothing is due yet")
        let summary = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertFalse(summary.contains("EQ blend"), "a key clash must not plan a long blend: \(summary)")

        let skipPosition = rig.host.positionAt(.a)
        rig.controller.skipToNext()
        await rig.pump()
        let armed = await rig.run(timeout: 40) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "skip must arm within one phrase plus load time (log: \(rig.host.log.suffix(6)))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        let spb = 60.0 / 124
        let positionAtStart = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000
        XCTAssertGreaterThan(positionAtStart, skipPosition, "it starts in the future")
        XCTAssertLessThan(positionAtStart - skipPosition, 32 * spb + 4 + 8, "and at the nearest upcoming phrase, not the outro")
        let beatsFromGrid = (positionAtStart - 0.2) / spb
        XCTAssertEqual(beatsFromGrid, beatsFromGrid.rounded(), accuracy: 1e-3, "on the outgoing beat grid")
    }

    /// Live session regression: a YouTube deck's live analysis jitters (tenths of a BPM, confidence, beat phase)
    /// on every tick. That must not re-plan a skip onto the next phrase over and over (it slipped ~75 s live).
    func testJitteringLiveAnalysisDoesNotKeepPushingASkipBack() async throws {
        let rig = Rig()
        let a = rig.add("StreamOut", local: false, duration: 246,
                        analysis: makeAnalysis(bpm: 107, key: nil, duration: 246, confidence: 0.9, source: .live))
        _ = rig.add("StreamIn", local: false, duration: 195,
                    analysis: makeAnalysis(bpm: 135, key: nil, duration: 195, confidence: 0.9, source: .live))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 30
        for _ in 0..<3 { await rig.step(0.1) }

        let skipPosition = rig.host.positionAt(.a)
        rig.controller.skipToNext()
        await rig.pump()
        var tick = 0
        let armed = await rig.run(timeout: 60) {
            tick += 1
            let wobble = Double(tick % 7) - 3                       // -3 … +3
            rig.provider.live[a.trackID] = makeAnalysis(bpm: 107 + wobble * 0.1, key: nil, duration: 246,
                                                        firstBeat: 0.2 + wobble * 0.004,
                                                        confidence: 0.85 + wobble * 0.02, source: .live)
            return !rig.host.armRecords.isEmpty
        }
        XCTAssertTrue(armed, "skip must arm despite live jitter (log: \(rig.host.log.suffix(6)))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        let positionAtStart = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000 * arm.rateOutgoing
        let phrase = 32 * 60.0 / 107
        XCTAssertLessThan(positionAtStart - skipPosition, phrase + 12,
                          "it mixes at the nearest phrase after the skip, not several phrases later")
    }

    /// The output device was reset (a monitor waking) and the engine clock paused: an armed transition is
    /// cancelled and the controller plans and arms again from the decks' current positions.
    func testAudioClockInterruptionCancelsTheArmAndReplans() async throws {
        let rig = Rig()
        _ = localPair(rig)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        XCTAssertFalse(rig.host.log.contains("scheduler finished"))
        let firstStart = try XCTUnwrap(rig.host.armRecords.first?.startFrame)

        rig.controller.audioClockInterrupted()
        XCTAssertEqual(rig.host.log.last(where: { $0 == "cancelTransition" }), "cancelTransition")
        XCTAssertEqual(rig.controller.phase, .recovering(reason: "audio device reset"))

        let rearmed = await rig.run(timeout: 60) { rig.host.armRecords.count >= 2 }
        XCTAssertTrue(rearmed, "it arms again after the interruption (log: \(rig.host.log.suffix(6)))")
        XCTAssertGreaterThan(try XCTUnwrap(rig.host.armRecords.last?.startFrame), firstStart - 1)
        let finished = await rig.run(timeout: 120) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished, "and the re-planned transition completes")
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
        XCTAssertTrue([.crossfade, .echoOut, .quickCut].contains(arm.recipe.kind), "\(arm.recipe.kind)")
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

    /// Default policy (live tests): no beat-matched blend into a stream; the transition doesn't depend on its phase.
    func testStreamingIncomingIsNotBeatMatchedByDefault() async throws {
        let rig = Rig()
        XCTAssertFalse(rig.controller.beatMatchStreamingIncoming)
        _ = streamSetup(rig, bAnalysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64, source: .live))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let recipe = try XCTUnwrap(rig.host.armRecords.first?.recipe)
        XCTAssertFalse(recipe.requiresBeatMatch, "\(recipe.kind) into a stream must not need beat-match")
        XCTAssertFalse(TransitionSelector.isBlend(recipe.kind), "no blend into a stream: \(recipe.summary)")
        XCTAssertEqual(recipe.tempo.incomingRate, 1, "the stream plays at its own tempo")
    }

    func testStreamingIncomingGetsTempoRateAndPhaseLockCommands() async throws {
        let rig = Rig()
        rig.controller.beatMatchStreamingIncoming = true      // the opt-in stream beat-match path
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
        // Corrections stay inside the clamps (pre-roll, audible) around the tempo rate.
        let beat0Frame = arm.startFrame
        for r in bRates.dropFirst() {
            let rel = r.rate / incomingRate - 1
            if r.frame >= beat0Frame {
                XCTAssertLessThanOrEqual(abs(rel), rig.controller.audibleLockTrim + 1e-4, "audible clamp, rate \(r.rate)")
            } else {
                XCTAssertLessThanOrEqual(abs(rel), rig.controller.inaudibleLockTrim + 1e-4, "pre-roll clamp, rate \(r.rate)")
            }
        }
        // The stream was ahead (positive offset): the controller slowed it first.
        let firstCorrection = try XCTUnwrap(bRates.dropFirst().first)
        XCTAssertLessThan(firstCorrection.rate, incomingRate, "incoming ahead -> slow it down")
        XCTAssertEqual(rig.host.decks[.b]?.item?.title, "Bravo")
        XCTAssertTrue(rig.host.isPlaying(.b))
    }

    func testStreamingPhaseErrorShrinksUnderControl() async throws {
        let rig = Rig()
        rig.controller.beatMatchStreamingIncoming = true      // the opt-in stream beat-match path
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
        rig.controller.beatMatchStreamingIncoming = true      // the opt-in stream beat-match path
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

    func testALoadThatNeverReturnsIsAbandonedAndTheItemSkipped() async throws {
        let rig = Rig()
        let a = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let stuck = rig.add("Stuck", analysis: makeAnalysis(bpm: 128, key: "8A"))
        rig.add("Charlie", analysis: makeAnalysis(bpm: 128, key: "9A", firstPhrase: 32))
        await rig.startAndPlayFirst()      // Alpha loads instantly; from then on loads hang
        XCTAssertEqual(rig.host.decks[.a]?.item?.id, a.id)
        rig.host.loadLatencyFrames = UInt64(1_000_000_000)
        rig.host.decks[.a]?.position = 140
        var sawTimeout = false
        let skipped = await rig.run(timeout: 80, step: 0.25) {
            if case .recovering(let r) = rig.controller.phase, r.contains("timed out") { sawTimeout = true }
            return rig.fakeQueue.played.contains(stuck.id)
        }
        XCTAssertTrue(skipped, "the hung load is given up on (phase \(rig.controller.phase))")
        XCTAssertTrue(sawTimeout)
        XCTAssertTrue(rig.host.isPlaying(.a), "the outgoing keeps playing meanwhile")
    }

    func testSkipDoesNothingWhileNothingIsPlaying() async throws {
        let rig = Rig()
        rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        rig.add("Bravo", analysis: makeAnalysis(bpm: 128, key: "9A"))
        rig.controller.start()
        rig.controller.skipToNext()      // nothing is playing yet
        await rig.pump()
        await rig.step(0.1)
        XCTAssertTrue(rig.host.isPlaying(.a))
        rig.host.decks[.a]?.position = 20
        for _ in 0..<60 { await rig.step(0.1) }
        XCTAssertTrue(rig.host.armRecords.isEmpty, "the early skip must not turn the first transition into a skip transition")
    }

    func testStreamingOutgoingNeverGetsASpinback() async throws {
        // A big tempo gap with falling energy: Smart now falls back to a plain crossfade (M4) instead of a
        // spinback, for local and streaming outgoing decks alike. Decision 4 still holds: never a spinback.
        func armKind(outgoingLocal: Bool) async throws -> TransitionKind {
            let rig = Rig()
            rig.add("Alpha", local: outgoingLocal, duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", energy: 9))
            rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 100, key: "8A", energy: 4))
            await rig.startAndPlayFirst()
            rig.host.decks[.a]?.position = 140
            let armed = await rig.run(timeout: 80) { !rig.host.armRecords.isEmpty }
            XCTAssertTrue(armed)
            return try XCTUnwrap(rig.host.armRecords.first).recipe.kind
        }
        let localKind = try await armKind(outgoingLocal: true)
        XCTAssertEqual(localKind, .crossfade, "control: a wide tempo gap is the honest crossfade")
        let streamKind = try await armKind(outgoingLocal: false)
        XCTAssertNotEqual(streamKind, .spinback, "decision 4: a stream can't be spun back")
        XCTAssertEqual(streamKind, .crossfade, "\(streamKind)")
    }

    // MARK: Tempo glide after a transition

    func testNextTransitionFreezesTheOutgoingsTempoGlideBeforeArming() async throws {
        let rig = Rig()
        rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
        rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstPhrase: 32))
        rig.add("Charlie", duration: 200, analysis: makeAnalysis(bpm: 127, key: "9A", firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let first = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(first)
        await rig.step(0.1)
        // 128 vs 126 BPM is a 1.6% change: the scheduler glides B back to native over 32 beats.
        let glide = try XCTUnwrap(rig.host.armRecords.first?.recipe.tempo.returnToNativeBeats)
        XCTAssertEqual(glide, 32)

        // The next mix comes up while that glide would still be running.
        rig.host.decks[.b]?.position = 153
        let armed = await rig.run(timeout: 60) { rig.host.armRecords.count == 2 }
        XCTAssertTrue(armed)
        let log = rig.host.log
        let secondStart = try XCTUnwrap(log.lastIndex { $0.hasPrefix("startTransition") })
        let freeze = try XCTUnwrap(log[..<secondStart].lastIndex(of: "cancelTransition"))
        let firstFinished = try XCTUnwrap(log.firstIndex(of: "scheduler finished"))
        XCTAssertGreaterThan(freeze, firstFinished, "the glide is stopped before the recipe is armed")
        // The frozen rate is what the plan assumed: the incoming rate matches the outgoing's rate at arm time.
        let arm = try XCTUnwrap(rig.host.armRecords.last)
        XCTAssertEqual(arm.recipe.tempo.incomingRate, 126 * arm.rateOutgoing / 127, accuracy: 1e-9)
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

// MARK: - Engine-backed end to end (stretch goal)

/// The real `DualDeckAudioEngine` behind the host protocol, rendered offline in 100 ms steps between
/// controller ticks. Mixer normalisation (decisions 2 and 5) is implemented here the way the app's
/// StudioViewModel conformance will.
@MainActor
final class EngineHost: AutopilotDeckHost {
    let engine = DualDeckAudioEngine()
    var items: [DeckID: QueueItem] = [:]
    var params: [DeckID: DeckChannelParams] = [.a: DeckChannelParams(channelFader: 1), .b: DeckChannelParams(channelFader: 0)]
    var master = MasterMixerParams(crossfader: -1, crossfaderCurve: .constantPower, masterVolume: 1)
    var userCurve: CrossfaderCurve = .constantPower
    var lastOutgoing: DeckID = .a
    var armed: [(startFrame: UInt64, framesPerBeat: Double, recipe: TransitionRecipe, outgoing: DeckID,
                 position: Double, frame: UInt64, rate: Double)] = []
    var left: [Float] = []
    var right: [Float] = []
    var events: [String] = []

    private func note(_ text: String) { events.append("\(left.count): \(text)") }

    init() { push() }

    private func push() {
        engine.updateDeckParams(.a, params[.a]!)
        engine.updateDeckParams(.b, params[.b]!)
        engine.updateMasterParams(master)
    }

    func render(seconds: Double) {
        let out = engine.renderOfflineForTesting(frames: max(1, Int((seconds * 48000 / 512).rounded())) * 512)   // whole callbacks, like a device
        left += out.left
        right += out.right
    }

    private func player(_ d: DeckID) -> LocalDeckPlayer { engine.localPlayer(for: d) }

    func isLoaded(_ deck: DeckID) -> Bool { player(deck).isLoaded }
    func isPlaying(_ deck: DeckID) -> Bool { player(deck).isPlaying }
    func isLocal(_ deck: DeckID) -> Bool { true }
    func loadedItem(_ deck: DeckID) -> QueueItem? { items[deck] }
    func position(_ deck: DeckID) -> (current: Double, duration: Double) { (player(deck).currentTime, player(deck).duration) }
    func playbackRate(_ deck: DeckID) -> Double { player(deck).playbackRate }

    func load(_ item: QueueItem, on deck: DeckID, startAt seconds: Double, autoPlay: Bool) async -> Bool {
        guard case .local(let path) = item.source, (try? engine.loadLocalTrack(deck: deck, url: URL(fileURLWithPath: path))) != nil else { return false }
        player(deck).playbackRate = 1
        player(deck).seek(to: seconds)
        player(deck).isPlaying = autoPlay
        items[deck] = item
        return true
    }
    func setPlaying(_ deck: DeckID, _ playing: Bool) { note("setPlaying \(deck.rawValue) \(playing)"); player(deck).isPlaying = playing }
    func seek(_ deck: DeckID, to seconds: Double) { player(deck).seek(to: seconds) }
    func setRate(_ deck: DeckID, _ rate: Double) { note("setRate \(deck.rawValue) \(rate)"); player(deck).playbackRate = rate }
    func setTrim(_ deck: DeckID, dB: Float) { params[deck]?.trimDB = dB; push() }

    func prepareForTransition(outgoing: DeckID) {
        note("prepare \(outgoing.rawValue)")
        let incoming: DeckID = outgoing == .a ? .b : .a
        for (deck, fader) in [(outgoing, Float(1)), (incoming, Float(0))] {
            var p = params[deck]!
            p.channelFader = fader
            p.eqLow = 1; p.eqMid = 1; p.eqHigh = 1
            p.killLow = false; p.killMid = false; p.killHigh = false
            p.filter = 0; p.fxWet = 0; p.fxEnabled = false
            params[deck] = p
        }
        master.crossfader = outgoing == .a ? -1 : 1
        master.crossfaderCurve = .sharpCut
        push()
    }
    func restoreAfterTransition() { note("restore"); master.crossfaderCurve = userCurve; push() }

    var engineFrame: UInt64 { engine.engineFrame }
    var sampleRate: Double { 48000 }

    func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64, framesPerBeat: Double) -> Bool {
        lastOutgoing = outgoing
        armed.append((startFrame, framesPerBeat, recipe, outgoing, player(outgoing).currentTime, engine.engineFrame,
                      player(outgoing).playbackRate))
        return engine.startTransition(recipe, outgoing: outgoing, startFrame: startFrame, framesPerBeat: framesPerBeat)
    }
    func cancelTransition() { engine.cancelTransition() }
    func transitionSnapshot() -> AutopilotTransitionSnapshot {
        let s = engine.transitionStatus()
        return AutopilotTransitionSnapshot(isActive: s.isActive, beat: s.beat, finished: s.finished,
                                           requestedOutgoingRate: s.requestedRates.outgoing,
                                           requestedIncomingRate: s.requestedRates.incoming)
    }
    func adoptTransitionFinalState() {
        guard let f = engine.transitionStatus().finalParams else { return }
        note("adopt \(f)")
        let incoming: DeckID = lastOutgoing == .a ? .b : .a
        params[lastOutgoing] = f.outgoing
        params[incoming] = f.incoming
        master.crossfader = f.crossfader
        push()
    }
    func liveBeat(_ deck: DeckID) -> AutopilotLiveBeat? { nil }
}

@MainActor
final class AutopilotEngineEndToEndTests: XCTestCase {
    private let sr = 48000.0
    private let accent: (phrase: Float, bar: Float, beat: Float) = (0.8, 0.5, 0.3)

    /// A track of tone bursts, one per beat (louder on bar and phrase downbeats), over a quiet bass tone.
    /// Each track has its own marker frequency so decks can be told apart in the mixed output.
    private func writeTrack(bpm: Double, firstBeat: Double, seconds: Double, markerHz: Double, bassHz: Double) throws -> URL {
        let frames = Int(seconds * sr)
        var l = [Float](repeating: 0, count: frames)
        for i in 0..<frames { l[i] = 0.12 * Float(sin(2 * Double.pi * bassHz * Double(i) / sr)) }
        let spb = 60 / bpm
        var n = 0
        while true {
            let start = Int(((firstBeat + Double(n) * spb) * sr).rounded())
            if start + 800 >= frames { break }
            let level = n % 32 == 0 ? accent.phrase : (n % 4 == 0 ? accent.bar : accent.beat)
            for k in 0..<720 {                            // 15 ms
                let t = Double(k) / sr
                let attack = min(1, t / 0.0005)
                let decay = t < 0.012 ? 1 : max(0, 1 - (t - 0.012) / 0.003)
                l[start + k] += level * Float(attack * decay * sin(2 * Double.pi * markerHz * t))
            }
            n += 1
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 2, interleaved: false)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b3-\(UUID().uuidString).wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<2 { for i in 0..<frames { buffer.floatChannelData![ch][i] = l[i] } }
        try file.write(from: buffer)
        return url
    }

    /// Amplitude of `hz` in a 5 ms window starting at each sample (demodulation + boxcar).
    private func amplitude(_ x: [Float], hz: Double) -> [Float] {
        let n = x.count
        var pi = [Double](repeating: 0, count: n + 1), pq = pi
        for i in 0..<n {
            let ph = 2 * Double.pi * hz * Double(i) / sr
            pi[i + 1] = pi[i] + Double(x[i]) * cos(ph)
            pq[i + 1] = pq[i] + Double(x[i]) * sin(ph)
        }
        let w = 240
        var out = [Float](repeating: 0, count: n)
        if n > w { for i in 0..<(n - w) { out[i] = Float(2 / Double(w) * hypot(pi[i + w] - pi[i], pq[i + w] - pq[i])) } }
        return out
    }

    /// Peak amplitude and onset frame (first crossing of half the peak, +bias of the 5 ms window) of the burst
    /// nearest `center` within +-`radius` frames.
    private func burst(_ amp: [Float], near center: Int, radius: Int) -> (peak: Float, onset: Int)? {
        let lo = max(0, center - radius), hi = min(amp.count - 1, center + radius)
        guard lo < hi else { return nil }
        var peak: Float = 0
        for i in lo...hi { peak = max(peak, amp[i]) }
        guard peak > 0.02 else { return nil }
        for i in lo...hi where amp[i] >= peak * 0.5 { return (peak, i) }
        return nil
    }

    func testThreeTrackLocalSetOnTheRealEngineMeetsR1R3R8() async throws {
        let sec = 70.0
        let markers = [1000.0, 2500.0, 4500.0]
        let specs: [(bpm: Double, first: Double, key: String)] = [(128, 0.20, "8A"), (126, 0.31, "9A"), (127, 0.12, "9A")]
        let host = EngineHost()
        let provider = FakeAnalysis()
        let fakeQueue = FakeQueue()
        var settings = AutopilotSettings()
        settings.style = .classic
        settings.prerollSeconds = 10
        let controller = AutopilotController(queue: QueueModel(), settings: settings, queueAccess: fakeQueue)
        controller.host = host
        controller.analysis = provider
        for (i, spec) in specs.enumerated() {
            let url = try writeTrack(bpm: spec.bpm, firstBeat: spec.first, seconds: sec, markerHz: markers[i], bassHz: 50 + 6 * Double(i))
            let item = QueueItem(source: .local(path: url.path), title: "T\(i)", artist: "A\(i)", durationSeconds: sec)
            fakeQueue.items.append(item)
            provider.cache[item.trackID] = makeAnalysis(bpm: spec.bpm, key: spec.key, duration: sec, firstBeat: spec.first)
        }

        func step() async {
            host.render(seconds: 0.1)
            controller.tick()
            for _ in 0..<6 { await Task.yield() }
        }
        controller.start()
        for _ in 0..<6 { await Task.yield() }
        await step()
        XCTAssertTrue(host.isPlaying(.a))

        // Transition 1 (A -> B): jump near the mix point so the test only renders what it measures.
        host.engine.localPlayer(for: .a).seek(to: 38)
        var guardSteps = 0
        while host.armed.count < 1 && guardSteps < 600 { await step(); guardSteps += 1 }
        XCTAssertEqual(host.armed.count, 1, "armed (phase \(controller.phase))")
        guardSteps = 0
        while !(host.isPlaying(.b) && !host.isPlaying(.a) && !host.engine.transitionStatus().isActive) && guardSteps < 600 {
            await step(); guardSteps += 1
        }
        XCTAssertTrue(host.isPlaying(.b) && !host.isPlaying(.a), "B took over; phase \(controller.phase)")
        await step()

        // Transition 2 (B -> C).
        host.engine.localPlayer(for: .b).seek(to: 41)
        guardSteps = 0
        while host.armed.count < 2 && guardSteps < 600 { await step(); guardSteps += 1 }
        XCTAssertEqual(host.armed.count, 2)
        guardSteps = 0
        while !(host.isPlaying(.a) && !host.isPlaying(.b) && !host.engine.transitionStatus().isActive) && guardSteps < 600 {
            await step(); guardSteps += 1
        }
        XCTAssertTrue(host.isPlaying(.a) && !host.isPlaying(.b))
        for _ in 0..<15 { await step() }
        XCTAssertEqual(fakeQueue.played.count, 3, "all three tracks played")

        // ---- Measurements on the rendered master output ----
        let out = host.left
        let amps = markers.map { amplitude(out, hz: $0) }
        var worstAlignmentMs = 0.0
        var worstPhraseMs = 0.0
        var report: [String] = []
        for (t, arm) in host.armed.enumerated() {
            let outTrack = t, inTrack = t + 1
            XCTAssertEqual(arm.recipe.kind, .eqBlend)
            XCTAssertEqual(arm.recipe.lengthBeats, 16)
            let spbOut = 60 / specs[outTrack].bpm
            let idx0 = (arm.position + Double(Int64(arm.startFrame) - Int64(arm.frame)) / sr * arm.rate - specs[outTrack].first) / spbOut
            // R1: the outgoing downbeat at the start frame is a phrase boundary (multiple of 32 beats).
            XCTAssertEqual(idx0, idx0.rounded(), accuracy: 2e-4, "transition \(t) starts on a beat")
            XCTAssertEqual(Int(idx0.rounded()) % 32, 0, "R1: transition \(t) starts on a phrase boundary (beat \(idx0))")
            let fpb = arm.framesPerBeat
            let start = Int(arm.startFrame)
            // The phrase accent of the outgoing deck is where the transition starts (not a neighbouring beat).
            let a0 = try XCTUnwrap(burst(amps[outTrack], near: start, radius: Int(fpb / 2)), "outgoing burst at beat 0")
            let aPrev = try XCTUnwrap(burst(amps[outTrack], near: start - Int(fpb), radius: Int(fpb / 2)))
            XCTAssertGreaterThan(a0.peak, aPrev.peak * 1.4, "the burst at beat 0 is the phrase accent")
            worstPhraseMs = max(worstPhraseMs, abs(Double(a0.onset - start)) / sr * 1000)

            // R3: the two decks' beats coincide while both are at full level (beats 4...7 of a 16-beat blend).
            for k in 4..<8 {
                let expected = start + Int((Double(k) * fpb).rounded())
                let a = try XCTUnwrap(burst(amps[outTrack], near: expected, radius: Int(fpb / 2)), "A beat \(k)")
                let b = try XCTUnwrap(burst(amps[inTrack], near: expected, radius: Int(fpb / 2)), "B beat \(k)")
                let ms = abs(Double(b.onset - a.onset)) / sr * 1000
                worstAlignmentMs = max(worstAlignmentMs, ms)
                report.append(String(format: "t%d k%d dA=%.2fms dB=%.2fms", t, k, Double(a.onset - expected) / sr * 1000, Double(b.onset - expected) / sr * 1000))
                // R2: downbeat on downbeat: beat 4 carries the bar accent on both decks, beat 5 does not.
                if k == 4 {
                    let a5 = try XCTUnwrap(burst(amps[outTrack], near: expected + Int(fpb), radius: Int(fpb / 2)))
                    let b5 = try XCTUnwrap(burst(amps[inTrack], near: expected + Int(fpb), radius: Int(fpb / 2)))
                    XCTAssertGreaterThan(a.peak, a5.peak * 1.3, "A downbeat")
                    XCTAssertGreaterThan(b.peak, b5.peak * 1.3, "B downbeat lands on A's downbeat (R2)")
                }
            }
        }
        print("B3 e2e: worst beat misalignment \(worstAlignmentMs) ms, worst phrase-start offset \(worstPhraseMs) ms\n" + report.joined(separator: "\n"))
        XCTAssertLessThanOrEqual(worstAlignmentMs, 10, "R3: local<->local beat alignment <= 10 ms")

        // R8: no clicks. Outside the burst windows the output is just bass tones: max sample step stays tiny.
        var masked = [Bool](repeating: false, count: out.count)
        for a in amps {
            for i in 0..<out.count where a[i] > 0.015 {
                for j in max(0, i - 96)...min(out.count - 1, i + 1200) { masked[j] = true }
            }
        }
        var maxStep: Float = 0
        var maxAt = 0
        var unmasked = 0
        for i in 1..<out.count where !masked[i] && !masked[i - 1] {
            unmasked += 1
            let d = abs(out[i] - out[i - 1])
            if d > maxStep { maxStep = d; maxAt = i }
        }
        print("B3 e2e: max unmasked sample step \(maxStep) at \(Double(maxAt) / sr) s over \(unmasked) samples")
        XCTAssertGreaterThan(unmasked, out.count / 3, "the click check must cover most of the render")
        XCTAssertLessThan(maxStep, 0.01, "R8: no steps in the sustained content (bass tones step <= 0.003)")
        controller.stop()
    }
}

// MARK: - Phase D: streaming services (no-overlap policy, queue)

extension Rig {
    /// Adds a track of a streaming service (`.stream`, or `.youtube` for YouTube Music) to the fake queue.
    @discardableResult
    func addStream(_ title: String, service: StreamingService, trackID: String, duration: Double = 200,
                   analysis: TrackAnalysis? = nil) -> QueueItem {
        let item = QueueItem(source: .streaming(service, trackID: trackID), title: title, artist: "Artist \(title)",
                             durationSeconds: duration)
        fakeQueue.items.append(item)
        if let analysis { provider.cache[item.trackID] = analysis }
        return item
    }
}

@MainActor
extension AutopilotControllerTests {
    private static let spotifyA = "4uLU6hMCjMI75M1A2tKUQC"
    private static let spotifyB = "5ChkMS8OtdzJeqyybCc9R5"
    private static let appleB = "1440857781"

    private func isUserPause(_ phase: AutopilotPhase) -> Bool {
        if case .recovering(let reason) = phase { return reason.contains("paused by user") }
        return false
    }

    private func firstIndex(_ log: [String], _ line: String, after start: Int = 0) -> Int? {
        log.indices.first { $0 >= start && log[$0] == line }
    }

    /// Two streams of one one-stream-per-account service, played until the transition has completed.
    /// Returns the arm record and whether the controller ever mistook our own pause for the user's.
    private func runSamePairTransition(_ rig: Rig, energyA: Double = 4, energyB: Double = 4) async throws
        -> (arm: FakeHost.ArmRecord, sawUserPause: Bool, a: QueueItem, b: QueueItem) {
        let a = rig.addStream("SpotOut", service: .spotify, trackID: Self.spotifyA, duration: 200,
                              analysis: makeAnalysis(bpm: 128, key: "8A", energy: energyA, source: .live))
        let b = rig.addStream("SpotIn", service: .spotify, trackID: Self.spotifyB, duration: 200,
                              analysis: makeAnalysis(bpm: 126, key: "9A", energy: energyB, firstBeat: 0.31, firstPhrase: 64, source: .live))
        rig.host.streamGrids[.a] = (bpm: 128, first: 0.2)
        rig.host.streamGrids[.b] = (bpm: 126, first: 0.31)
        await rig.startAndPlayFirst()
        XCTAssertEqual(rig.host.decks[.a]?.item?.id, a.id)
        XCTAssertTrue(rig.host.isPlaying(.a))
        rig.host.decks[.a]?.position = 140

        var sawUserPause = false
        let armed = await rig.run(timeout: 80) {
            if isUserPause(rig.controller.phase) { sawUserPause = true }
            return !rig.host.armRecords.isEmpty
        }
        XCTAssertTrue(armed, "a transition must be armed (log: \(rig.host.log.suffix(8)))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        let finished = await rig.run(timeout: 200) {
            if isUserPause(rig.controller.phase) { sawUserPause = true }
            return rig.host.log.contains("scheduler finished")
        }
        XCTAssertTrue(finished, "the transition completes (log: \(rig.host.log.suffix(8)))")
        await rig.pump()
        rig.controller.tick()
        await rig.pump()
        return (arm, sawUserPause, a, b)
    }

    private func checkNoOverlapRun(_ rig: Rig, arm: FakeHost.ArmRecord, sawUserPause: Bool, b: QueueItem,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        // Restricted to the two kinds whose outgoing source can stop at the incoming start; no beat-match.
        XCTAssertTrue([.quickCut, .echoOut].contains(arm.recipe.kind), "armed \(arm.recipe.kind)", file: file, line: line)
        XCTAssertFalse(arm.recipe.requiresBeatMatch, file: file, line: line)

        // Log order: the outgoing is paused at (or before) the moment the incoming is started, never after.
        let log = rig.host.log
        let pauseA = try XCTUnwrap(firstIndex(log, "setPlaying A false"), "outgoing is paused: \(log.suffix(10))", file: file, line: line)
        let playB = try XCTUnwrap(firstIndex(log, "setPlaying B true"), "incoming is started: \(log.suffix(10))", file: file, line: line)
        XCTAssertLessThan(pauseA, playB, "the outgoing is paused before the incoming starts", file: file, line: line)
        XCTAssertEqual(log.filter { $0 == "setPlaying A false" }.count, 1,
                       "paused once; completing the transition does not pause it again", file: file, line: line)
        let pauseFrame = try XCTUnwrap(rig.host.setPlayingLog.first { $0.deck == .a && !$0.playing }).frame
        let playFrame = try XCTUnwrap(rig.host.setPlayingLog.first { $0.deck == .b && $0.playing }).frame
        XCTAssertEqual(pauseFrame, playFrame, "both happen on the same tick", file: file, line: line)

        // The incoming never starts before its start beat. The stream is started `streamStartLatencySeconds`
        // ahead so its audio arrives on the beat; nothing earlier than that (no pre-roll).
        let sr = 48000.0
        let incomingStartFrame = Double(arm.startFrame) + arm.recipe.incomingStartBeat * arm.framesPerBeat
        let latencyFrames = rig.controller.streamStartLatencySeconds * sr
        XCTAssertGreaterThanOrEqual(Double(playFrame), incomingStartFrame - latencyFrames - 1,
                                    "never earlier than its start beat (less the stream latency)", file: file, line: line)
        XCTAssertLessThanOrEqual(Double(playFrame), incomingStartFrame + 0.2 * sr, "and on time", file: file, line: line)
        XCTAssertGreaterThanOrEqual(arm.recipe.incomingStartBeat, 0, "no pre-roll beats before transition beat 0", file: file, line: line)
        XCTAssertFalse(log.contains { $0.hasPrefix("seek B") }, "the incoming starts exactly where it was loaded", file: file, line: line)
        let loadLine = try XCTUnwrap(log.first { $0.contains("on B at") }, file: file, line: line)
        XCTAssertTrue(loadLine.hasSuffix("at 0.000"), "loaded at its start, no lead-in: \(loadLine)", file: file, line: line)

        // The pause is ours, not the user's; the transition completes with B playing and A parked.
        XCTAssertFalse(sawUserPause, "an outgoing deck we paused is not a user pause", file: file, line: line)
        XCTAssertTrue(rig.host.isPlaying(.b), file: file, line: line)
        XCTAssertFalse(rig.host.isPlaying(.a), "A is parked, not restarted", file: file, line: line)
        XCTAssertLessThan(rig.host.positionAt(.a), 200, "A was paused before its end, not run out", file: file, line: line)
        XCTAssertTrue(rig.fakeQueue.played.contains(b.id), file: file, line: line)
        XCTAssertFalse(log[pauseA...].contains("setPlaying A true"), "A is never restarted", file: file, line: line)
        if case .playing = rig.controller.phase {} else { XCTFail("phase \(rig.controller.phase)", file: file, line: line) }
    }

    // MARK: Same exclusive service: never overlap

    func testTwoSpotifyStreamsUseAnEchoOutWithTheOutgoingPausedAtTheIncomingStart() async throws {
        let rig = Rig()
        let run = try await runSamePairTransition(rig)
        XCTAssertEqual(run.arm.recipe.kind, .echoOut, "flat energy on unknown grids: echo out")
        try checkNoOverlapRun(rig, arm: run.arm, sawUserPause: run.sawUserPause, b: run.b)
    }

    func testTwoSpotifyStreamsUseAQuickCutWhenEnergyJumps() async throws {
        let rig = Rig()
        let run = try await runSamePairTransition(rig, energyA: 4, energyB: 8)
        XCTAssertEqual(run.arm.recipe.kind, .quickCut)
        // A quick cut starts everything on beat 0: our pause lands before the scheduler's activation, which must
        // not read as a user pause while the transition is only armed.
        try checkNoOverlapRun(rig, arm: run.arm, sawUserPause: run.sawUserPause, b: run.b)
    }

    func testNoOverlapHoldsEvenWithBeatMatchedStreamingIncomingEnabled() async throws {
        let rig = Rig()
        rig.controller.beatMatchStreamingIncoming = true      // the opt-in path must not override the policy
        let run = try await runSamePairTransition(rig)
        try checkNoOverlapRun(rig, arm: run.arm, sawUserPause: run.sawUserPause, b: run.b)
    }

    func testTwoAppleMusicStreamsNeverOverlapEither() async throws {
        let rig = Rig()
        rig.addStream("AppleOut", service: .appleMusic, trackID: "1440857780", duration: 200,
                      analysis: makeAnalysis(bpm: 128, key: "8A", source: .live))
        let b = rig.addStream("AppleIn", service: .appleMusic, trackID: Self.appleB, duration: 200,
                              analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64, source: .live))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let done = await rig.run(timeout: 300) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(done)
        XCTAssertTrue([.quickCut, .echoOut].contains(rig.host.armRecords.first?.recipe.kind ?? .eqBlend))
        let pauseA = try XCTUnwrap(firstIndex(rig.host.log, "setPlaying A false"))
        let playB = try XCTUnwrap(firstIndex(rig.host.log, "setPlaying B true"))
        XCTAssertLessThan(pauseA, playB)
        XCTAssertEqual(rig.host.decks[.b]?.item?.id, b.id)
    }

    func testAStalledNoOverlapIncomingResumesTheOutgoingInsteadOfLeavingDeadAir() async throws {
        let rig = Rig()
        rig.addStream("SpotOut", service: .spotify, trackID: Self.spotifyA, duration: 200,
                      analysis: makeAnalysis(bpm: 128, key: "8A", source: .live))
        rig.addStream("SpotIn", service: .spotify, trackID: Self.spotifyB, duration: 200,
                      analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64, source: .live))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let started = await rig.run(timeout: 80) { rig.host.isPlaying(.b) }
        XCTAssertTrue(started)
        XCTAssertFalse(rig.host.isPlaying(.a), "the outgoing was paused for the no-overlap start")
        rig.host.decks[.b]?.stalled = true
        var sawUserPause = false
        let cancelled = await rig.run(timeout: 10) {
            if isUserPause(rig.controller.phase) { sawUserPause = true }
            return rig.host.log.contains("cancelTransition")
        }
        XCTAssertTrue(cancelled, "a stall cancels the transition")
        await rig.pump()
        XCTAssertTrue(rig.host.isPlaying(.a), "the outgoing carries on from where we paused it")
        XCTAssertFalse(rig.host.isPlaying(.b), "the stalled stream is dropped")
        XCTAssertFalse(sawUserPause)
        // And the controller is not stuck waiting for a "user" to press play.
        for _ in 0..<5 { await rig.step(0.1) }
        XCTAssertFalse(isUserPause(rig.controller.phase), "phase \(rig.controller.phase)")
    }

    func testStopBeforeTheNoOverlapIncomingIsHeardResumesTheOutgoing() async throws {
        let rig = Rig()
        rig.addStream("SpotOut", service: .spotify, trackID: Self.spotifyA, duration: 200,
                      analysis: makeAnalysis(bpm: 128, key: "8A", energy: 4, source: .live))
        rig.addStream("SpotIn", service: .spotify, trackID: Self.spotifyB, duration: 200,
                      analysis: makeAnalysis(bpm: 126, key: "9A", energy: 8, firstBeat: 0.31, source: .live))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        // Quick cut: the stream is started (and the outgoing paused) just before the scheduler activates.
        let paused = await rig.run(timeout: 80, step: 0.02) { rig.host.log.contains("setPlaying A false") }
        XCTAssertTrue(paused, "log: \(rig.host.log.suffix(8))")
        let snap = rig.host.transitionSnapshot()
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        let notYetActing = snap.beat < AutopilotController.activationBeat(of: arm.recipe)
        rig.controller.stop()
        if notYetActing {
            XCTAssertTrue(rig.host.isPlaying(.a), "stopping while nothing is audible yet leaves the outgoing playing")
            XCTAssertFalse(rig.host.isPlaying(.b), "and drops the muted incoming")
        } else {
            XCTAssertTrue(rig.host.isPlaying(.b), "the transition already acts: the incoming keeps playing")
        }
    }

    // MARK: Other pairs keep the normal policy

    private func runBlendPair(_ rig: Rig, outgoing: (Rig) -> Void) async throws -> FakeHost.ArmRecord {
        rig.controller.beatMatchStreamingIncoming = true      // the opt-in path; a restricted pair would ignore it
        outgoing(rig)
        rig.host.streamGrids[.a] = (bpm: 128, first: 0.2)
        rig.host.streamGrids[.b] = (bpm: 126, first: 0.31)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 80) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "log: \(rig.host.log.suffix(8))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        let finished = await rig.run(timeout: 300) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        // Not restricted: a beat-matched blend with both decks playing together, the outgoing stopped only after.
        XCTAssertTrue(arm.recipe.requiresBeatMatch, "\(arm.recipe.kind)")
        XCTAssertTrue(TransitionSelector.isBlend(arm.recipe.kind), "\(arm.recipe.kind)")
        let playB = try XCTUnwrap(firstIndex(rig.host.log, "setPlaying B true"))
        let pauseA = try XCTUnwrap(firstIndex(rig.host.log, "setPlaying A false"))
        XCTAssertLessThan(playB, pauseA, "the outgoing keeps playing while the incoming comes in")
        return arm
    }

    func testSpotifyToAppleMusicUsesTheNormalPolicy() async throws {
        let rig = Rig()
        _ = try await runBlendPair(rig) { rig in
            rig.addStream("SpotOut", service: .spotify, trackID: Self.spotifyA, duration: 200,
                          analysis: makeAnalysis(bpm: 128, key: "8A"))
            rig.addStream("AppleIn", service: .appleMusic, trackID: Self.appleB, duration: 200,
                          analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64))
        }
    }

    func testYouTubeToYouTubeIsNotRestricted() async throws {
        let rig = Rig()
        _ = try await runBlendPair(rig) { rig in
            rig.add("YtOut", local: false, duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
            rig.add("YtIn", local: false, duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64))
        }
    }

    func testNoOverlapPairRule() {
        func item(_ source: QueueSource) -> QueueItem { QueueItem(source: source, title: "t", artist: "a") }
        let sp1 = item(.stream(service: .spotify, trackID: Self.spotifyA))
        let sp2 = item(.stream(service: .spotify, trackID: Self.spotifyB))
        let am = item(.stream(service: .appleMusic, trackID: Self.appleB))
        let am2 = item(.stream(service: .appleMusic, trackID: "1440857780"))
        let yt1 = item(.youtube(videoID: "dQw4w9WgXcQ"))
        let yt2 = item(.youtube(videoID: "abcdefghijk"))
        let local = item(.local(path: "/music/a.wav"))
        XCTAssertTrue(AutopilotController.isNoOverlapPair(sp1, sp2))
        XCTAssertTrue(AutopilotController.isNoOverlapPair(am, am2))
        XCTAssertFalse(AutopilotController.isNoOverlapPair(sp1, am), "different services")
        XCTAssertFalse(AutopilotController.isNoOverlapPair(yt1, yt2), "YouTube allows concurrent streams")
        XCTAssertFalse(AutopilotController.isNoOverlapPair(local, sp1))
        XCTAssertFalse(AutopilotController.isNoOverlapPair(sp1, local))
        XCTAssertFalse(AutopilotController.isNoOverlapPair(local, local))
    }

    // MARK: Queue: .stream items

    #if os(Windows)
    func testStreamItemsPersistAndReloadWithTheirServiceAndPrefixedKeys() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-queue-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QueueModel(storageURL: url)
        let sp = QueueItem(source: .stream(service: .spotify, trackID: Self.spotifyA), title: "Spot", artist: "S",
                           durationSeconds: 201, artworkURL: nil, pinned: true)
        let am = QueueItem(source: .stream(service: .appleMusic, trackID: Self.appleB), title: "Apple", artist: "A", durationSeconds: 180)
        let yt = QueueItem(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Tube", artist: "Y")
        model.append([sp, am, yt])
        model.markPlayed(am.id)
        model.flush()

        let restored = QueueModel(storageURL: url)
        XCTAssertEqual(restored.items, model.items)
        XCTAssertEqual(restored.items[0].source, .stream(service: .spotify, trackID: Self.spotifyA))
        XCTAssertEqual(restored.items[1].source.service, .appleMusic)
        XCTAssertEqual(restored.items[2].source, .youtube(videoID: "dQw4w9WgXcQ"), "YouTube keeps its own case")
        XCTAssertEqual(restored.items.map(\.trackID), ["sp:" + Self.spotifyA, "am:" + Self.appleB, "dQw4w9WgXcQ"])
        XCTAssertTrue(restored.items[0].pinned)
        XCTAssertEqual(restored.playedIDs, [am.id])
        XCTAssertEqual(restored.upcoming.map(\.title), ["Spot", "Tube"])
        XCTAssertTrue(restored.isUpcoming(trackID: "sp:" + Self.spotifyA), "keyed by the prefixed ID")
        XCTAssertFalse(restored.isUpcoming(trackID: Self.spotifyA), "the bare Spotify ID is not a queue key")
        XCTAssertFalse(restored.isUpcoming(trackID: "am:" + Self.appleB), "played items are not upcoming")
    }
    #else
    func testStreamItemsPersistAndReloadWithTheirServiceAndPrefixedKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-queue-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QueueModel(storageURL: url)
        let sp = QueueItem(source: .stream(service: .spotify, trackID: Self.spotifyA), title: "Spot", artist: "S",
                           durationSeconds: 201, artworkURL: nil, pinned: true)
        let am = QueueItem(source: .stream(service: .appleMusic, trackID: Self.appleB), title: "Apple", artist: "A", durationSeconds: 180)
        let yt = QueueItem(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Tube", artist: "Y")
        model.append([sp, am, yt])
        model.markPlayed(am.id)
        model.flush()

        let restored = QueueModel(storageURL: url)
        XCTAssertEqual(restored.items, model.items)
        XCTAssertEqual(restored.items[0].source, .stream(service: .spotify, trackID: Self.spotifyA))
        XCTAssertEqual(restored.items[1].source.service, .appleMusic)
        XCTAssertEqual(restored.items[2].source, .youtube(videoID: "dQw4w9WgXcQ"), "YouTube keeps its own case")
        XCTAssertEqual(restored.items.map(\.trackID), ["sp:" + Self.spotifyA, "am:" + Self.appleB, "dQw4w9WgXcQ"])
        XCTAssertTrue(restored.items[0].pinned)
        XCTAssertEqual(restored.playedIDs, [am.id])
        XCTAssertEqual(restored.upcoming.map(\.title), ["Spot", "Tube"])
        XCTAssertTrue(restored.isUpcoming(trackID: "sp:" + Self.spotifyA), "keyed by the prefixed ID")
        XCTAssertFalse(restored.isUpcoming(trackID: Self.spotifyA), "the bare Spotify ID is not a queue key")
        XCTAssertFalse(restored.isUpcoming(trackID: "am:" + Self.appleB), "played items are not upcoming")
    }
    #endif

    #if os(Windows)
    func testAVersionOneQueueFileStillLoadsAlongsideStreamItems() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-queue-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id1 = UUID(), id2 = UUID()
        let fixture = """
        {"version":1,"playedIDs":["\(id1.uuidString)"],"items":[
          {"id":"\(id1.uuidString)","pinned":false,"title":"Old Tube","artist":"A","durationSeconds":200,
           "source":{"youtube":{"videoID":"dQw4w9WgXcQ"}}},
          {"id":"\(id2.uuidString)","pinned":true,"title":"Old Local","artist":"B",
           "source":{"local":{"path":"/music/old.mp3"}}}]}
        """
        try Data(fixture.utf8).write(to: url)
        let model = QueueModel(storageURL: url)
        XCTAssertEqual(model.items.map(\.title), ["Old Tube", "Old Local"])
        XCTAssertEqual(model.items[0].source, .youtube(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(model.playedIDs, [id1])
        // New items append and the file is rewritten in a form that reloads.
        model.append([QueueItem(source: .stream(service: .spotify, trackID: Self.spotifyB), title: "New", artist: "C")])
        model.flush()
        let again = QueueModel(storageURL: url)
        XCTAssertEqual(again.items.map(\.title), ["Old Tube", "Old Local", "New"])
        XCTAssertEqual(again.items[2].source.service, .spotify)
    }
    #else
    func testAVersionOneQueueFileStillLoadsAlongsideStreamItems() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-queue-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id1 = UUID(), id2 = UUID()
        let fixture = """
        {"version":1,"playedIDs":["\(id1.uuidString)"],"items":[
          {"id":"\(id1.uuidString)","pinned":false,"title":"Old Tube","artist":"A","durationSeconds":200,
           "source":{"youtube":{"videoID":"dQw4w9WgXcQ"}}},
          {"id":"\(id2.uuidString)","pinned":true,"title":"Old Local","artist":"B",
           "source":{"local":{"path":"/music/old.mp3"}}}]}
        """
        try Data(fixture.utf8).write(to: url)
        let model = QueueModel(storageURL: url)
        XCTAssertEqual(model.items.map(\.title), ["Old Tube", "Old Local"])
        XCTAssertEqual(model.items[0].source, .youtube(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(model.playedIDs, [id1])
        // New items append and the file is rewritten in a form that reloads.
        model.append([QueueItem(source: .stream(service: .spotify, trackID: Self.spotifyB), title: "New", artist: "C")])
        model.flush()
        let again = QueueModel(storageURL: url)
        XCTAssertEqual(again.items.map(\.title), ["Old Tube", "Old Local", "New"])
        XCTAssertEqual(again.items[2].source.service, .spotify)
    }
    #endif

    func testSmartOrderHandlesStreamItemsWithoutAnalyzingThem() async {
        let queue = QueueModel()
        let provider = FakeAnalysis()
        let ids = ["4uLU6hMCjMI75M1A2tKUQC", "5ChkMS8OtdzJeqyybCc9R5", "7qiZfU4dY1lWllzX7mPBI3", "0VjIjW4GlUZAMYd2vXMi3b"]
        var items: [QueueItem] = []
        for (i, id) in ids.enumerated() {
            let source: QueueSource = i % 2 == 0 ? .stream(service: .spotify, trackID: id)
                                                 : .stream(service: .appleMusic, trackID: "14408577\(80 + i)")
            let item = QueueItem(source: source, title: "T\(i)", artist: "x", durationSeconds: 200, pinned: i == 0)
            provider.cache[item.trackID] = makeAnalysis(bpm: 120 + Double(i * 4), key: ["8A", "3B", "9A", "12A"][i], energy: Double(3 + i * 2),
                                                        source: .live)
            items.append(item)
        }
        queue.append(items)
        await queue.smartOrder(using: provider, arc: .build)
        XCTAssertEqual(Set(queue.items.map(\.id)), Set(items.map(\.id)), "a permutation: nothing lost or duplicated")
        XCTAssertEqual(queue.items.first?.id, items[0].id, "the pinned item keeps its slot")
        XCTAssertTrue(provider.analyzeCalls.isEmpty, "streaming items are never analyzed offline")
    }
}

// MARK: - The user's loaded deck has priority over the queue

@MainActor
final class AutopilotUserPickTests: XCTestCase {
    private func userItem(_ rig: Rig, _ title: String, firstPhrase: Int = 32) -> QueueItem {
        let item = QueueItem(source: .local(path: "/music/\(title).wav"), title: title, artist: "Me", durationSeconds: 200)
        rig.provider.cache[item.trackID] = makeAnalysis(bpm: 127, key: "8A", firstBeat: 0.25, firstPhrase: firstPhrase)
        return item
    }

    func testATrackTheUserLoadsOnTheIdleDeckIsMixedIntoBeforeTheQueue() async throws {
        let rig = Rig()
        let a = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let b = rig.add("Bravo", analysis: makeAnalysis(bpm: 126, key: "9A", firstPhrase: 32))
        await rig.startAndPlayFirst()
        XCTAssertEqual(rig.host.decks[.a]?.item?.id, a.id)

        let mine = userItem(rig, "Mine")
        rig.host.put(mine, on: .b)
        await rig.step(0.1)
        XCTAssertEqual(rig.controller.nextItem?.id, mine.id, "the loaded track is next, not the queue's")

        rig.host.decks[.a]?.position = 140
        let done = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(done, "a real transition into the user's track (log: \(rig.host.log.suffix(6)))")
        await rig.step(0.1)
        XCTAssertFalse(rig.host.log.contains { $0.hasPrefix("load Bravo on B") }, "the queue never overwrote the user's deck")
        XCTAssertTrue(rig.host.isPlaying(.b))
        XCTAssertEqual(rig.host.decks[.b]?.item?.id, mine.id)
        XCTAssertFalse(rig.fakeQueue.played.contains(b.id), "the queue song is still waiting")
        XCTAssertEqual(rig.controller.nextItem?.id, b.id, "then the queue continues, on the other deck")
    }

    func testWithNothingPlayingTheUsersLoadedTrackStartsBeforeTheQueue() async {
        let rig = Rig()
        let a = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let mine = userItem(rig, "Mine")
        rig.host.put(mine, on: .b)
        await rig.startAndPlayFirst()
        XCTAssertTrue(rig.host.isPlaying(.b), "the user's track plays")
        XCTAssertFalse(rig.host.isPlaying(.a))
        XCTAssertFalse(rig.host.log.contains { $0.hasPrefix("load Alpha") }, "nothing from the queue was loaded first")
        await rig.step(0.1)
        XCTAssertEqual(rig.controller.nextItem?.id, a.id, "the queue follows the user's track")
    }

    func testAStreamingSongTheUserLoadsIsReloadedCuedAndMixedInto() async throws {
        let rig = Rig()
        let a = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let b = rig.add("Bravo", analysis: makeAnalysis(bpm: 126, key: "9A", firstPhrase: 32))
        await rig.startAndPlayFirst()
        XCTAssertEqual(rig.host.decks[.a]?.item?.id, a.id)

        let mine = QueueItem(source: .youtube(videoID: "userSong001"), title: "Mine", artist: "Me", durationSeconds: 200)
        rig.host.put(mine, on: .b)
        await rig.step(0.1)
        XCTAssertEqual(rig.controller.nextItem?.id, mine.id, "the user's stream is next")

        rig.host.decks[.a]?.position = 140
        let done = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(done, "a transition into the user's stream (log: \(rig.host.log.suffix(6)))")
        XCTAssertTrue(rig.host.log.contains { $0.hasPrefix("load Mine on B") },
                      "the stream was reloaded by Autopilot, cued at the mix point, like a queue song")
        XCTAssertFalse(rig.host.log.contains { $0.hasPrefix("load Bravo on B") }, "the queue never took the user's deck")
        await rig.step(0.1)
        XCTAssertTrue(rig.host.isPlaying(.b))
        XCTAssertEqual(rig.host.decks[.b]?.item?.trackID, mine.trackID)
        XCTAssertFalse(rig.fakeQueue.played.contains(b.id))
        XCTAssertEqual(rig.controller.nextItem?.id, b.id, "then the queue continues")
    }

    func testStartingIgnoringLoadedTracksPlaysTheQueueFirst() async {
        let rig = Rig()
        let a = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let leftover = userItem(rig, "Leftover")
        rig.host.put(leftover, on: .b)
        rig.controller.start(ignoringLoadedTracks: true)
        await rig.pump()
        await rig.step(0.1)
        XCTAssertFalse(rig.host.isPlaying(.b), "the track left cued from before is not played")
        let playing: DeckID? = rig.host.isPlaying(.a) ? .a : (rig.host.isPlaying(.b) ? .b : nil)
        XCTAssertNotNil(playing)
        XCTAssertEqual(playing.flatMap { rig.host.decks[$0]?.item?.id }, a.id, "the queue (the AI DJ's pick) plays first")
    }

    func testAFinishedTrackOnTheIdleDeckIsNotAPick() async {
        let rig = Rig()
        _ = rig.add("Alpha", analysis: makeAnalysis(bpm: 128, key: "8A"))
        let b = rig.add("Bravo", analysis: makeAnalysis(bpm: 126, key: "9A", firstPhrase: 32))
        await rig.startAndPlayFirst()
        let old = userItem(rig, "Old")
        rig.host.put(old, on: .b, position: 195, duration: 200)
        await rig.step(0.1)
        XCTAssertEqual(rig.controller.nextItem?.id, b.id, "a track sitting at its end is not something to play next")
    }
}
