// Copy of the shared autopilot fakes/builders defined at the top of LyraDSPTests/AutopilotControllerTests.swift
// (FakeHost, FakeAnalysis, FakeQueue, Rig, gridKey, makeAnalysis). LyraCoreTests cannot depend on LyraDSPTests,
// and AIDJPlannerTests / TransitionAdviceTests need them. Keep the two copies in sync.
import Foundation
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

