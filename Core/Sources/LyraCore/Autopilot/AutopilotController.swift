import Foundation
#if canImport(Combine)
import Combine
#endif

// B3: the musical brain at runtime.
//
// The controller is a state machine driven by `tick()` (10 Hz timer while enabled, called
// directly by tests). Its time base is the HOST'S AUDIO CLOCK (`engineFrame / sampleRate`),
// never `Date()`, so it is deterministic against a fake host.
//
// Flow per tick (see `tick()`):
//   playing -> plan (TransitionSelector) -> preroll (load idle deck) -> arm (startTransition on
//   the engine scheduler) -> transitioning -> finished (adopt final state, swap decks).
// with the R10 fallbacks (load failure, end-of-track emergency, stalled stream, user pause).
// End-of-song rule (`TransitionDeadline`, `enforceEndRule`): every Autopilot / AI DJ transition finishes while at least
// `endGuardSeconds` (15 s) of the outgoing song remain, re-checked every tick (a seek, a late load or a duration that
// becomes known late), with an immediate short transition as the safety net inside the last 15 s.
//
// Timing conventions:
// - Track time is source seconds at 1.0x; the outgoing deck advances `rate` track-seconds per
//   wall (audio-clock) second.
// - The transition beat axis is the audio clock at the outgoing deck's start tempo
//   (`framesPerBeat = sampleRate * 60 / (gridBPM * outgoingRate)`), constant for the transition.
// - `startFrame = engineFrame + (outgoingStartSeconds - currentTrackSeconds) / rate * sampleRate`.
//
// Mix now (M3): `mixLoadedNow` runs ONE planned transition from the playing deck into the track loaded on the
// idle deck with the same planner / arm / scheduler path, but without the queue and without ever turning the
// autopilot on (`phase` stays `.off`; progress is published as `mixNowPhase`). When it ends, state is clean again.

// MARK: - Queue access seam

/// What the controller needs from the queue. `QueueModel` conforms; tests inject a fake.
@MainActor
protocol AutopilotQueueAccess: AnyObject {
    /// First unplayed item in set order.
    func nextUnplayed() -> QueueItem?
    func markPlayed(_ id: UUID)
}

extension QueueModel: AutopilotQueueAccess {
    func nextUnplayed() -> QueueItem? { nextItem(after: nil) }
}

// MARK: - Mix now

/// How a one-shot "Mix now" ended.
public enum MixNowOutcome: Sendable, Equatable {
    /// The incoming track is playing and the outgoing deck is parked.
    case completed
    /// Nothing (or only part) happened; the reason is human-readable.
    case failed(reason: String)
    /// Stopped from outside (`cancelMixNow`, Autopilot started, shutdown).
    case cancelled
}

// MARK: - Controller

/// Plays the queue unattended: prepares the next track, plans and arms beat-matched,
/// phrase-aligned transitions, and recovers musically when something fails.
@MainActor
public final class AutopilotController: ObservableObject {
    @Published public private(set) var phase: AutopilotPhase = .off
    @Published public var settings: AutopilotSettings
    /// Human-readable summary of the planned or running transition,
    /// e.g. "32-beat EQ blend · 8A → 9A · 124 → 126 BPM".
    @Published public private(set) var planSummary: String?
    /// The item the autopilot will play next.
    @Published public private(set) var nextItem: QueueItem?
    /// Progress of a running one-shot Mix now (`mixLoadedNow`); nil when none runs. `phase` stays `.off`.
    @Published public private(set) var mixNowPhase: AutopilotPhase?

    /// Where the coming song is first heard in the planned or running mix: its own seconds there, and the beats of the
    /// mix that have gone by then. The song often starts a few silent beats earlier, so it may wait before this place.
    /// nil without a plan.
    public var plannedEntry: (seconds: Double, beat: Double)? {
        (active?.plan ?? prep?.plan).map { ($0.mixPoint.incomingSeconds, $0.layout.audibleEntryBeat) }
    }

    /// How far before its place the song on `deck` stands, ready for the mix: the silent beats it starts early, in its own
    /// seconds. 0 while it is not ready.
    public func runUpSeconds(on deck: DeckID) -> Double {
        guard let l = loaded, l.deck == deck, let entry = l.entry else { return 0 }
        return max(0, entry - l.startAt)
    }

    public weak var host: AutopilotDeckHost?
    public weak var analysis: AutopilotAnalysisProviding?
    public let queue: QueueModel

    /// How long before its mix the next song loads: the user's preroll, or the longer pre-scan preroll for a stream.
    public nonisolated static func prerollSeconds(base: Double, streamIncoming: Bool, streamScanPreroll: Double?) -> Double {
        guard streamIncoming, let scan = streamScanPreroll, scan.isFinite else { return base }
        return max(base, scan)
    }

    // MARK: Tunables (public so the app and tests can adjust them)

    /// Seconds a stream (YouTube) deck needs between `setPlaying(true)` and audible audio.
    public var streamStartLatencySeconds: Double = 0.12
    /// How long a streaming incoming deck plays muted before its start beat, so live beat
    /// tracking can lock (limited by the audio before the incoming start position).
    public var streamLeadSeconds: Double = 12
    /// With less than this left on the outgoing deck and nothing armed, fall back (R10). The Autopilot also counts it
    /// back from the end-of-song deadline (`endGuardSeconds` before the song's end).
    public var emergencyWindowSeconds: Double = 20
    /// End-of-song rule (`TransitionDeadline`): every Autopilot / AI DJ transition finishes while at least this many
    /// seconds of the outgoing song remain (measured from its audible end when a silent tail is known). Not applied
    /// to a one-shot Mix now (the user mixes by hand).
    public var endGuardSeconds: Double = TransitionDeadline.guardSeconds
    /// Extra lead the end-of-song rule allows for loading the incoming deck when it is not loaded yet.
    public var deadlineLoadAllowanceSeconds: Double = 2
    /// Preroll for a streaming incoming song while the silent pre-scan is on: the next stream is loaded this long
    /// before its mix (instead of `prerollSeconds`), so the idle deck has time to scan it at 2x and learn its full
    /// waveform, beat grid and key before the transition. Nil turns it off (the app sets it from Settings).
    public var streamScanPrerollSeconds: Double? = nil
    /// A song that plays this long (audio clock) without ever reporting a length (a live stream) stops blocking the
    /// plan: it is then treated as `unknownLengthAssumedSeconds` long, counted from where it was when first seen.
    public var unknownLengthPlanAfterSeconds: Double = 20
    /// The length assumed for a song that never reports one (see `unknownLengthPlanAfterSeconds`): the mix finishes
    /// `endGuardSeconds` before that, about five minutes in. A skip (the user's or the AI DJ's) mixes sooner.
    public var unknownLengthAssumedSeconds: Double = 300
    /// A streaming deck whose position does not advance for this long is considered stalled.
    public var stallTimeoutSeconds: Double = 3
    /// Seconds of audio-clock time the controller aims to leave between a skip request and the
    /// start of the skip transition (time to load the incoming deck).
    public var skipLeadSeconds: Double = 4
    /// A load that has not returned after this long is abandoned and the item skipped (R10).
    /// (Longer than the host's own 25 s wait for a deck whose helper has to switch streaming service.)
    public var loadTimeoutSeconds: Double = 30
    /// The same for a song from a streaming site. A host that lets the adverts before it run out needs longer.
    public var streamLoadTimeoutSeconds: Double = 30
    /// Phase-lock trim limits: wider while the incoming deck is inaudible (review decision).
    public var inaudibleLockTrim: Double = 0.03
    public var audibleLockTrim: Double = 0.006
    /// Beat-matched blends INTO a streaming (YouTube) deck. Off by default: a stream's audio only exists
    /// as it plays (WebKit start delay is unpredictable) and its live beat tracker can't lock on a beatless
    /// intro, so in live tests the incoming entered anywhere from -0.5 to +0.5 beat out of phase. With it
    /// off, streams come in with transitions that don't depend on their phase. Local incoming tracks
    /// (exact grid and position) and streaming OUTGOING decks (long-locked tracker) still beat-match.
    public var beatMatchStreamingIncoming = false
    /// AI DJ (M8): optional advisor consulted synchronously in `makePlan`. nil = today's behaviour.
    public weak var transitionAdvisor: (any AutopilotTransitionAdvisor)?
    /// Shortest interval between rate commands to a streaming incoming deck (seconds).
    public var streamRateUpdateInterval: Double = 0.5
    /// Mix now: how long to wait for a local track's analysis before planning without it.
    public var mixNowAnalysisWaitSeconds: Double = 2
    /// Mix now: gives up (nothing armed) after this long.
    public var mixNowGiveUpSeconds: Double = 90

    // MARK: Internal state

    private let queueAccess: AutopilotQueueAccess
    nonisolated(unsafe) private var timer: Timer?
    /// Bumped whenever in-flight async work must be discarded (stop, replan).
    private var generation = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]

    // The track that is playing.
    private var currentDeck: DeckID?
    private var currentItem: QueueItem?
    /// True once we have seen the current deck playing (distinguishes a user pause from "never started").
    private var wasPlaying = false

    // The upcoming transition (before it is armed).
    private var prep: Prep?
    private var loaded: LoadedIncoming?
    private var loading = false
    private var firstLoading = false
    private var startupBusy = false
    private var skipRequested = false
    /// Identifies the load in flight; a load that times out is orphaned by clearing it.
    private var loadToken: UUID?
    private var loadingItem: (item: QueueItem, deck: DeckID)?
    private var loadStartedAt = 0.0

    // Analyses obtained through `analysis.analyze` (when the provider has no cached copy).
    private var analysisResults: [String: TrackAnalysis] = [:]
    private var analysisAttempted: Set<String> = []
    private var analysisCompleted: Set<String> = []

    // An armed or running transition.
    private var active: Active?
    private var curvePrepared = false
    /// Last trim sent per deck, so a steady value is not re-sent every tick.
    private var appliedTrim: [DeckID: Float] = [:]
    private var holdOffUntil: Double = 0
    private var history: [TransitionSignature] = []
    /// Track IDs the Autopilot has already played or loaded itself, per deck. A loaded track that is not here
    /// was put there by the user, and it plays before anything from the queue (the user's pick has priority).
    private var consumedDeckTracks: [DeckID: String] = [:]
    /// The user's pick on the idle deck, reused while the same track stays loaded (a stable item ID keeps the plan).
    private var userPickItem: (deck: DeckID, item: QueueItem)?
    private var failedAttempts: [UUID: Int] = [:]
    private var recovering: (text: String, until: Double)?
    private var tail: (deck: DeckID, until: Double)?
    /// A running one-shot Mix now.
    private var oneShot: OneShot?
    /// The stored analysis an idle streaming song is planned on while the deck's live analysis is provisional (a
    /// silent pre-scan still learning it): taken once when that starts, so the plan does not follow the scan's
    /// half-learned grid. Dropped when it ends, which re-plans once on what the scan saved.
    private var provisionalHold: (deck: DeckID, trackID: String, analysis: TrackAnalysis?)?
    /// When the current song was first seen playing without a known length, and where it was then
    /// (`unknownLengthPlanAfterSeconds`).
    private var unknownLengthSince: (itemID: UUID, at: Double, position: Double)?

    public init(queue: QueueModel, settings: AutopilotSettings = AutopilotSettings()) {
        self.queue = queue
        self.settings = settings
        self.queueAccess = queue
    }

    /// Test seam: same controller, queue access replaced by `queueAccess`.
    init(queue: QueueModel, settings: AutopilotSettings = AutopilotSettings(), queueAccess: AutopilotQueueAccess) {
        self.queue = queue
        self.settings = settings
        self.queueAccess = queueAccess
    }

    deinit { timer?.invalidate() }

    public var isEnabled: Bool { phase != .off }
    /// True while a one-shot Mix now runs (the autopilot itself is off).
    public var isMixingOnce: Bool { oneShot != nil }

    // MARK: - Public API

    /// Turns autopilot on (starts playing the queue if nothing is playing).
    /// - Parameter ignoringLoadedTracks: treat the tracks already on the decks as played, so the queue plays
    ///   first (an AI DJ set starts with its own picks, not with whatever was left cued). Tracks loaded later
    ///   still have priority.
    public func start(ignoringLoadedTracks: Bool = false) {
        guard !isEnabled else { return }
        if oneShot != nil { cancelMixNow() }
        resetRuntimeState()
        if ignoringLoadedTracks, let host {
            for deck in DeckID.allCases {
                if let item = host.loadedItem(deck) { consumedDeckTracks[deck] = item.trackID }
            }
        }
        phase = .waitingForTracks
        startTimer()
        if settings.smartOrderOnStart, let provider = analysis {
            startupBusy = true
            let arc = settings.arc
            let gen = generation
            spawn { me in
                await me.queue.smartOrder(using: provider, arc: arc)
                if gen == me.generation { me.startupBusy = false }
            }
        }
        tick()
    }

    /// Turns autopilot off; a running transition is cancelled cleanly (values held, no jump).
    public func stop() {
        if oneShot != nil { cancelMixNow() }
        guard isEnabled else { return }
        timer?.invalidate()
        timer = nil
        tearDownRunningWork()
        phase = .off
        planSummary = nil
        nextItem = nil
    }

    /// Clears all runtime state; a running transition is cancelled cleanly (values held, no jump).
    private func tearDownRunningWork() {
        let running = active
        let hadPreparedCurve = curvePrepared
        resetRuntimeState()
        curvePrepared = false
        if let host {
            if let a = running {
                let snap = host.transitionSnapshot()
                let started = snap.beat >= a.activationBeat || snap.finished
                host.cancelTransition()
                if a.streamStarted, !started {   // muted, nobody would hear it
                    host.setPlaying(a.incoming, false)
                    resumeOutgoingPausedByUs(a, host: host)
                }
                finalizeCancel(outgoing: a.outgoing, started: started, normalize: false)
            } else if hadPreparedCurve {
                host.restoreAfterTransition()
            }
        }
    }

    // MARK: Mix now (one-shot)

    /// Whether `mixLoadedNow` can start: the autopilot is off, nothing is mixing, exactly one deck is playing
    /// and the other holds a loaded track.
    public var canMixLoadedNow: Bool {
        guard let host else { return false }
        return mixNowSetup(host) != nil
    }

    /// Runs ONE planned transition from the playing deck into the track loaded on the idle deck, with the
    /// selected style, beat-matching when possible, the no-overlap rule for exclusive services and the
    /// loudness trim. The queue is not touched and the autopilot stays off; when it ends everything is back to
    /// off, the outgoing deck parked and the user's crossfader curve restored.
    /// - Returns: false (and never calls `completion`) when it could not start.
    @discardableResult
    public func mixLoadedNow(completion: @escaping @MainActor (MixNowOutcome) -> Void = { _ in }) -> Bool {
        guard let host, let setup = mixNowSetup(host) else { return false }
        let now = Double(host.engineFrame) / max(1, host.sampleRate)
        let incoming = other(setup.outgoing)
        oneShot = OneShot(outgoing: setup.outgoing, incoming: incoming,
                          outgoingItem: setup.outgoingItem, incomingItem: setup.incomingItem,
                          startedAt: now, analysisDeadline: now + max(0, mixNowAnalysisWaitSeconds),
                          completion: completion)
        mixNowPhase = .playing(secondsToMix: nil)
        currentDeck = setup.outgoing
        currentItem = setup.outgoingItem
        wasPlaying = true
        skipRequested = true   // "now": the next phrase, shortened to 16 beats (same as a skip)
        prep = nil
        // The incoming deck is already loaded: the preroll step only seeks it to the planned start.
        loaded = LoadedIncoming(itemID: setup.incomingItem.id, deck: incoming, startAt: host.position(incoming).current)
        if timer == nil { startTimer() }
        tick()
        return true
    }

    /// Stops a running Mix now cleanly (values held, no jump) and reports `.cancelled`.
    public func cancelMixNow() {
        guard oneShot != nil else { return }
        timer?.invalidate()
        timer = nil
        tearDownRunningWork()
        finishOneShot(.cancelled)
    }

    private func mixNowSetup(_ host: AutopilotDeckHost) -> (outgoing: DeckID, outgoingItem: QueueItem, incomingItem: QueueItem)? {
        guard !isEnabled, oneShot == nil else { return nil }
        let aPlaying = host.isPlaying(.a)
        let bPlaying = host.isPlaying(.b)
        guard aPlaying != bPlaying else { return nil }
        let outgoing: DeckID = aPlaying ? .a : .b
        let incoming = other(outgoing)
        guard host.isLoaded(outgoing), host.isLoaded(incoming),
              let outItem = host.loadedItem(outgoing), let inItem = host.loadedItem(incoming),
              !host.transitionSnapshot().isActive else { return nil }
        return (outgoing, outItem, inItem)
    }

    /// Ends the one-shot: back to a clean idle controller, then reports. Idempotent.
    private func finishOneShot(_ outcome: MixNowOutcome) {
        guard let shot = oneShot else { return }
        oneShot = nil
        mixNowPhase = nil
        active = nil
        prep = nil
        loaded = nil
        skipRequested = false
        currentDeck = nil
        currentItem = nil
        wasPlaying = false
        recovering = nil
        holdOffUntil = 0
        loading = false
        firstLoading = false
        loadToken = nil
        loadingItem = nil
        appliedTrim.removeAll()
        setSummary(nil)
        if !isEnabled, tail == nil {
            timer?.invalidate()
            timer = nil
        }
        shot.completion(outcome)
    }

    private func failOneShot(_ reason: String) {
        finishOneShot(.failed(reason: reason))
    }

    /// One tick of a one-shot: the same planner / preroll / arm path as the autopilot, on the two loaded decks.
    private func tickOneShot(_ host: AutopilotDeckHost) {
        guard let shot = oneShot else { return }
        let now = Double(host.engineFrame) / max(1, host.sampleRate)
        forwardTailRate(host, now: now)
        if active != nil {
            tickActive(host, now: now)
            return
        }
        // Nothing is armed yet: the user may have changed their mind.
        if host.loadedItem(shot.outgoing)?.trackID != shot.outgoingItem.trackID
            || host.loadedItem(shot.incoming)?.trackID != shot.incomingItem.trackID {
            failOneShot("a deck changed track")
            return
        }
        if host.isPlaying(shot.incoming) {
            failOneShot("both decks playing (manual mix)")
            return
        }
        if !host.isPlaying(shot.outgoing) {
            let pos = host.position(shot.outgoing)
            if pos.duration > 0, pos.current >= pos.duration - 0.5 {
                // The outgoing track ended first: never leave dead air, the incoming simply starts.
                host.setRate(shot.incoming, 1.0)
                host.prepareForTransition(outgoing: shot.incoming)
                host.restoreAfterTransition()
                host.setPlaying(shot.incoming, true)
                finishOneShot(.completed)
            } else {
                failOneShot("the outgoing deck was paused")
            }
            return
        }
        if now - shot.startedAt > mixNowGiveUpSeconds {
            failOneShot("could not arm the transition in time")
            return
        }
        currentDeck = shot.outgoing
        currentItem = shot.outgoingItem
        wasPlaying = true
        // Loudness: the outgoing deck is already on air, so its trim is never touched (that would jump the
        // master level). Only the incoming deck is matched, by the normal load path (like the Autopilot).
        tickPlaying(host, deck: shot.outgoing, now: now)
    }

    private func markPlayed(_ id: UUID) {
        guard oneShot == nil else { return }   // Mix now never touches the queue
        queueAccess.markPlayed(id)
    }

    /// Starts the next transition as soon as musically possible (next phrase, shortened to 16 beats).
    /// The engine's audio clock stopped and restarted (the output device was reset, e.g. a monitor
    /// waking from sleep). Timing armed on engine frames before the gap is meaningless (stream decks
    /// kept playing in real time), so cancel any armed or running transition and plan again from the
    /// decks' current positions.
    public func audioClockInterrupted() {
        guard isEnabled || oneShot != nil, let host else { return }
        let now = Double(host.engineFrame) / max(1, host.sampleRate)
        let reason = "audio device reset"
        if let a = active {
            let snap = host.transitionSnapshot()
            if snap.beat >= a.activationBeat, !snap.finished {
                host.cancelTransition()
                abortTransition(a, host: host, started: true, reason: reason, normalize: true, now: now)
            } else if !snap.finished {
                abortArmed(a, host: host, reason: reason, now: now)
            }
        } else {
            prep = nil
        }
    }

    public func skipToNext() {
        guard isEnabled, let host else { return }
        if let a = active {
            // Already mixing: nothing to skip. Armed but not started: re-plan as a skip.
            let snap = host.transitionSnapshot()
            guard snap.beat < a.activationBeat, !snap.finished else { return }
            cancelArmed(a, host: host)
        }
        guard host.isPlaying(.a) || host.isPlaying(.b), queueAccess.nextUnplayed() != nil else { return }
        skipRequested = true
        prep = nil
        tick()
    }

    /// Advances the state machine. Driven by the controller's own ~10 Hz timer while
    /// enabled; exposed so tests can step it deterministically.
    public func tick() {
        guard let host else { return }
        if oneShot != nil {
            tickOneShot(host)
            return
        }
        guard isEnabled, !startupBusy else {
            if !isEnabled { windDownAfterMixNow(host) }
            return
        }
        let now = Double(host.engineFrame) / max(1, host.sampleRate)

        forwardTailRate(host, now: now)
        abandonStuckLoad(now: now)
        if active != nil {
            tickActive(host, now: now)
            return
        }

        let aPlaying = host.isPlaying(.a)
        let bPlaying = host.isPlaying(.b)
        if aPlaying && bPlaying {
            // Both decks running with no transition of ours: the user is mixing by hand.
            discardPrep()
            publish(.recovering(reason: "both decks playing (manual mix)"), now: now, sticky: false)
            return
        }
        if aPlaying || bPlaying {
            let deck: DeckID = aPlaying ? .a : .b
            adopt(deck, host: host)
            tickPlaying(host, deck: deck, now: now)
        } else {
            tickNothingPlaying(host, now: now)
        }
    }

    /// After a Mix now: keep forwarding the new deck's return-to-native glide to a streaming player, then stop
    /// the timer. A no-op when no timer runs.
    private func windDownAfterMixNow(_ host: AutopilotDeckHost) {
        guard timer != nil else { return }
        let now = Double(host.engineFrame) / max(1, host.sampleRate)
        forwardTailRate(host, now: now)
        if tail == nil {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Awaits every in-flight load / analysis task. For tests.
    func settle() async {
        while !tasks.isEmpty {
            let pending = Array(tasks.values)
            for task in pending { await task.value }
            await Task.yield()
        }
    }

    // MARK: - Types

    private struct AKey: Equatable {
        var present = false
        var source: AnalysisSource?
        var bpm10 = 0
        var confidence20 = 0
        var firstBeat10ms = 0
        var phraseCount = 0
        var duration = 0
        /// The user's mix points (M7), in centiseconds (-1 = none).
        var mixIn10ms = -1
        var mixOut10ms = -1
    }

    private struct PlanKey: Equatable {
        var outgoingID: UUID
        var incomingID: UUID
        var out: AKey
        var inc: AKey
        /// The outgoing song's duration the plan was made against, in whole seconds (0 = unknown). A stream's length
        /// that becomes known after a plan was made against the assumed one must re-plan; sub-second jitter must not.
        var outDuration: Int
        var rate: Int
        var style: TransitionStyle
        var arc: EnergyArc
        var length: Double
        var sync: Double
        var tempoMode: AutopilotTempoMode
        var strip: Bool
        var skip: Bool
        var historyCount: Int
        /// AI DJ (M8): advice that arrives after a plan was cached must re-plan it (before it is armed).
        var advice: TransitionAdvice?
    }

    private struct SettingsKey: Equatable {
        var style: TransitionStyle
        var arc: EnergyArc
        var length: Double
        var sync: Double
        var tempoMode: AutopilotTempoMode
    }

    private struct Prep {
        var outgoing: DeckID
        var incoming: DeckID
        var outgoingItem: QueueItem
        var incomingItem: QueueItem
        var plan: TransitionPlan
        var key: PlanKey
        var outgoingAnalysis: TrackAnalysis?
        var incomingAnalysis: TrackAnalysis?
        var skip: Bool
        /// Track seconds per transition beat on the outgoing deck at 1.0x.
        var trackSecondsPerBeat: Double
        var settingsKey: SettingsKey
        /// The end-of-song safety net built this plan to start at once (short and safe); it is kept as is.
        var immediate = false
    }

    private struct OneShot {
        var outgoing: DeckID
        var incoming: DeckID
        var outgoingItem: QueueItem
        var incomingItem: QueueItem
        var startedAt: Double
        var analysisDeadline: Double
        var completion: @MainActor (MixNowOutcome) -> Void
    }

    private struct LoadedIncoming {
        var itemID: UUID
        var deck: DeckID
        var startAt: Double
        /// Where it is first heard, once it stands ready at `startAt`.
        var entry: Double?
    }

    private struct Active {
        var outgoing: DeckID
        var incoming: DeckID
        var outgoingItem: QueueItem
        var incomingItem: QueueItem
        var plan: TransitionPlan
        var startFrame: UInt64
        var framesPerBeat: Double
        var activationBeat: Double
        var settingsKey: SettingsKey
        var outgoingGridBPM: Double?
        var incomingGridBPM: Double?
        var outgoingAnalysis: TrackAnalysis?
        var incomingAnalysis: TrackAnalysis?
        var incomingStartAt: Double
        var streamIncoming: Bool
        var streamStarted = false
        var streamPlayAt = 0.0
        var streamStartedAt: Double?
        /// Plan §4: outgoing and incoming share a one-stream-per-account service. The outgoing is paused
        /// by us at the moment the incoming starts (never overlapped).
        var noOverlap = false
        /// True once WE paused the outgoing deck for a no-overlap transition. It is not a user pause and
        /// must be resumed if the transition is torn down before the incoming is audible.
        var outgoingPausedByUs = false
        var phaseLock: PhaseLockController?
        var lastPhaseLockTime: Double?
        var lastIncomingRate: Double?
        var lastIncomingRateAt: Double = -.infinity
        var stall: (position: Double, since: Double)?
    }

    // MARK: - Lifecycle helpers

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func resetRuntimeState() {
        generation += 1
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        currentDeck = nil
        currentItem = nil
        wasPlaying = false
        prep = nil
        loaded = nil
        loading = false
        firstLoading = false
        loadToken = nil
        loadingItem = nil
        startupBusy = false
        skipRequested = false
        analysisResults.removeAll()
        analysisAttempted.removeAll()
        analysisCompleted.removeAll()
        active = nil
        holdOffUntil = 0
        history.removeAll()
        failedAttempts.removeAll()
        recovering = nil
        tail = nil
        appliedTrim.removeAll()
        consumedDeckTracks.removeAll()
        userPickItem = nil
        provisionalHold = nil
        unknownLengthSince = nil
    }

    private func spawn(_ work: @escaping @MainActor (AutopilotController) async -> Void) {
        let id = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.tasks[id] = nil
        }
        tasks[id] = task
    }

    private func other(_ deck: DeckID) -> DeckID { deck == .a ? .b : .a }

    private func publish(_ new: AutopilotPhase, now: Double, sticky: Bool = true) {
        if oneShot != nil {   // a Mix now never moves `phase` (the autopilot stays off)
            if mixNowPhase != new { mixNowPhase = new }
            return
        }
        var value = new
        if sticky, let r = recovering {
            if now < r.until {
                switch new {
                case .armed, .transitioning: break
                default: value = .recovering(reason: r.text)
                }
            } else {
                recovering = nil
            }
        }
        if phase != value { phase = value }
    }

    private func recover(_ reason: String, now: Double, hold: Double = 2.5) {
        if oneShot != nil {
            mixNowPhase = .recovering(reason: reason)
            return
        }
        recovering = (reason, now + hold)
        if phase != .recovering(reason: reason) { phase = .recovering(reason: reason) }
    }

    private func setNext(_ item: QueueItem?) {
        if nextItem != item { nextItem = item }
    }

    private func setSummary(_ text: String?) {
        if planSummary != text { planSummary = text }
    }

    private func discardPrep() {
        prep = nil
        setSummary(nil)
    }

    // MARK: - Current deck

    private func adopt(_ deck: DeckID, host: AutopilotDeckHost) {
        wasPlaying = true
        let item = host.loadedItem(deck)
        if let item { consumedDeckTracks[deck] = item.trackID }
        if userPickItem?.deck == deck { userPickItem = nil }
        if currentDeck != deck || (item != nil && currentItem?.id != item?.id) {
            let changedDeck = currentDeck != deck
            currentDeck = deck
            currentItem = item ?? syntheticItem(for: deck, host: host)
            if changedDeck {
                prep = nil
                loaded = nil
            }
            if let it = item { markPlayed(it.id) }
        }
    }

    /// A track the user loaded on `deck` (paused, not one the Autopilot played or loaded, and not finished):
    /// it plays next, before the queue.
    private func userPick(on deck: DeckID, host: AutopilotDeckHost) -> QueueItem? {
        // While the Autopilot is loading a deck itself, what that deck reports is its own load, not a pick
        // (unless it is reloading the pick itself, cued at the mix point).
        let reloadingPick = loading && loadingItem != nil && loadingItem?.item.id == userPickItem?.item.id
        guard reloadingPick || (!loading && !firstLoading), host.isLoaded(deck), !host.isPlaying(deck),
              let item = host.loadedItem(deck),
              item.trackID != consumedDeckTracks[deck] else {
            if userPickItem?.deck == deck { userPickItem = nil }
            return nil
        }
        let pos = host.position(deck)
        guard pos.duration <= 0 || pos.current < pos.duration - 10 else { return nil }
        if let cached = userPickItem, cached.deck == deck, cached.item.trackID == item.trackID { return cached.item }
        userPickItem = (deck, item)
        return item
    }

    private func syntheticItem(for deck: DeckID, host: AutopilotDeckHost) -> QueueItem {
        let source: QueueSource = host.isLocal(deck) ? .local(path: "deck-\(deck.rawValue)") : .youtube(videoID: "deck-\(deck.rawValue)")
        return QueueItem(id: currentItem?.id ?? UUID(), source: source, title: "Deck \(deck.rawValue)", artist: "",
                         durationSeconds: host.position(deck).duration)
    }

    // MARK: - Nothing playing

    private func tickNothingPlaying(_ host: AutopilotDeckHost, now: Double) {
        if let deck = currentDeck, host.isLoaded(deck) {
            let pos = host.position(deck)
            if wasPlaying, pos.duration > 0, pos.current < pos.duration - 0.5 {
                // Paused by the user: stay enabled, do nothing until playback resumes.
                publish(.recovering(reason: "paused by user"), now: now, sticky: false)
                return
            }
        }
        // The track ended (or nothing was ever playing).
        if currentDeck != nil {
            currentDeck = nil
            currentItem = nil
        }
        wasPlaying = false
        if firstLoading || loading { return }

        // A prepared incoming deck takes over immediately (never leave dead air).
        if let p = prep, let l = loaded, l.itemID == p.incomingItem.id, host.isLoaded(l.deck) {
            startPrepared(host, prep: p, loaded: l, now: now)
            return
        }
        // A track the user loaded plays before the queue.
        for deck in DeckID.allCases {
            if let pick = userPick(on: deck, host: host) {
                startUserPick(pick, on: deck, host: host, now: now)
                return
            }
        }
        guard let next = queueAccess.nextUnplayed() else {
            setNext(nil)
            discardPrep()
            publish(.waitingForTracks, now: now)
            return
        }
        setNext(next)
        let deck: DeckID = (prep?.outgoing).map(other) ?? .a
        loadFirst(next, on: deck, host: host, now: now)
    }

    /// `item` did not come on, so the set goes on without it. That it still stands on `deck` does not make it the user's pick.
    private func giveUp(_ item: QueueItem, on deck: DeckID) {
        consumedDeckTracks[deck] = item.trackID
        if userPickItem?.item.id == item.id { userPickItem = nil }
        failedAttempts[item.id, default: 0] += 1
        markPlayed(item.id)
    }

    /// R10: a load that never returns must not freeze the set. Orphan it, skip the item, move on.
    private func abandonStuckLoad(now: Double) {
        let stuck = loadingItem
        guard loadToken != nil,
              now - loadStartedAt > (stuck?.item.source.isLocal == false ? streamLoadTimeoutSeconds : loadTimeoutSeconds) else { return }
        loadToken = nil
        loadingItem = nil
        loading = false
        firstLoading = false
        loaded = nil
        prep = nil
        setSummary(nil)
        if let stuck {
            giveUp(stuck.item, on: stuck.deck)
            recover("loading \(stuck.item.title) timed out: skipping", now: now)
        }
    }

    private func startPrepared(_ host: AutopilotDeckHost, prep p: Prep, loaded l: LoadedIncoming, now: Double) {
        host.setRate(l.deck, 1.0)
        host.prepareForTransition(outgoing: l.deck)
        host.restoreAfterTransition()
        host.setPlaying(l.deck, true)
        markPlayed(p.incomingItem.id)
        currentDeck = l.deck
        currentItem = p.incomingItem
        wasPlaying = true
        prep = nil
        loaded = nil
        setSummary(nil)
        recover("outgoing ended before the mix: starting the next track", now: now)
    }

    /// Starts the user's loaded track where it is (nothing was playing).
    private func startUserPick(_ item: QueueItem, on deck: DeckID, host: AutopilotDeckHost, now: Double) {
        prep = nil
        loaded = nil
        setSummary(nil)
        host.setRate(deck, 1.0)
        host.prepareForTransition(outgoing: deck)
        host.restoreAfterTransition()
        host.setPlaying(deck, true)
        consumedDeckTracks[deck] = item.trackID
        userPickItem = nil
        markPlayed(item.id)
        currentDeck = deck
        currentItem = item
        wasPlaying = true
        publish(.playing(secondsToMix: nil), now: now)
    }

    private func loadFirst(_ item: QueueItem, on deck: DeckID, host: AutopilotDeckHost, now: Double) {
        firstLoading = true
        let gen = generation
        let token = UUID()
        loadToken = token
        loadingItem = (item, deck)
        loadStartedAt = now
        publish(.preparing(nextTitle: item.title), now: now)
        spawn { me in
            var info = me.cachedOrKnown(item)
            if info == nil, item.source.isLocal, let provider = me.analysis {
                me.analysisAttempted.insert(item.trackID)
                info = await provider.analyze(item)
                if let info { me.analysisResults[item.trackID] = info }
                me.analysisCompleted.insert(item.trackID)
            }
            guard gen == me.generation, token == me.loadToken, let host = me.host else { return }
            let ok = await host.load(item, on: deck, startAt: 0, autoPlay: false)
            guard gen == me.generation, token == me.loadToken else { return }
            me.firstLoading = false
            me.loadToken = nil
            me.loadingItem = nil
            let t = Double(host.engineFrame) / max(1, host.sampleRate)
            guard ok else {
                me.giveUp(item, on: deck)
                me.recover("could not load \(item.title): skipping", now: t)
                return
            }
            host.setRate(deck, 1.0)
            me.appliedTrim[deck] = nil
            me.applyTrim(host, deck: deck, analysis: info)
            // Normalise the mixer (fader up, crossfader on this side) without changing the user's curve.
            host.prepareForTransition(outgoing: deck)
            host.restoreAfterTransition()
            host.setPlaying(deck, true)
            me.consumedDeckTracks[deck] = item.trackID
            me.markPlayed(item.id)
            me.currentDeck = deck
            me.currentItem = item
            me.wasPlaying = true
            me.publish(.playing(secondsToMix: nil), now: t)
        }
    }

    // MARK: - Analysis lookup

    private func cachedOrKnown(_ item: QueueItem) -> TrackAnalysis? {
        analysis?.cachedAnalysis(for: item) ?? analysisResults[item.trackID]
    }

    /// Best analysis now for `item`, using live analysis for a streaming item that sits on a deck.
    private func currentAnalysis(for item: QueueItem, on deck: DeckID?, host: AutopilotDeckHost) -> TrackAnalysis? {
        let stored = cachedOrKnown(item)
        guard !item.source.isLocal, let deck, host.isLoaded(deck), let provider = analysis else { return stored }
        if host.analysisIsProvisional(deck) {
            // A silent pre-scan is learning this deck at 2x: plan on what was stored when it began, not on its
            // half-learned live grid (a plan that follows it keeps moving the cue, and a moved cue costs the scan).
            if let held = provisionalHold, held.deck == deck, held.trackID == item.trackID { return held.analysis }
            provisionalHold = (deck, item.trackID, stored)
            return stored
        }
        if provisionalHold?.deck == deck { provisionalHold = nil }
        return provider.liveAnalysis(for: item, on: deck) ?? stored
    }

    private func requestAnalysis(_ item: QueueItem) {
        guard item.source.isLocal, let provider = analysis,
              provider.cachedAnalysis(for: item) == nil,
              !analysisAttempted.contains(item.trackID) else { return }
        analysisAttempted.insert(item.trackID)
        let gen = generation
        spawn { me in
            let result = await provider.analyze(item)
            guard gen == me.generation else { return }
            if let result { me.analysisResults[item.trackID] = result }
            me.analysisCompleted.insert(item.trackID)
        }
    }

    /// An item's analysis is "known" when we have one, or it can't be obtained ahead of time
    /// (streams) or the attempt finished.
    private func analysisKnown(_ item: QueueItem) -> Bool {
        if analysis == nil { return true }
        if cachedOrKnown(item) != nil { return true }
        if !item.source.isLocal { return true }
        return analysisCompleted.contains(item.trackID)
    }

    // MARK: - Playing: plan, preroll, arm

    private func tickPlaying(_ host: AutopilotDeckHost, deck: DeckID, now: Double) {
        guard let item = currentItem else { return }
        let idle = other(deck)
        let pos = host.position(deck)
        let rate = max(0.1, host.playbackRate(deck))
        let sr = max(1, host.sampleRate)
        let remaining = pos.duration > 0 ? max(0, (pos.duration - pos.current) / rate) : .infinity

        let next: QueueItem
        if let shot = oneShot {
            next = shot.incomingItem   // Mix now: the track on the idle deck, not the queue's next
        } else if let pick = userPick(on: idle, host: host) {
            // The user loaded the idle deck: mix into that track before anything from the queue.
            next = pick
            setNext(pick)
            // A local file is used as loaded (seeking it is instant). A streaming song is reloaded by the
            // Autopilot itself, cued at the mix point, exactly like a queue song: a user-loaded stream sits cued
            // at its start, and seeking a cued web player just before starting it can leave it silent.
            if pick.source.isLocal, loaded?.itemID != pick.id || loaded?.deck != idle {
                loaded = LoadedIncoming(itemID: pick.id, deck: idle, startAt: host.position(idle).current)
            }
        } else {
            guard let queued = queueAccess.nextUnplayed() else {
                setNext(nil)
                discardPrep()
                publish(.playing(secondsToMix: nil), now: now)
                return
            }
            next = queued
            setNext(next)
        }
        requestAnalysis(item)
        requestAnalysis(next)

        // End-of-song rule (Autopilot / AI DJ only): where the outgoing song's audio ends, and how far away that is.
        let outAnalysis = currentAnalysis(for: item, on: deck, host: host)
        let endRule = oneShot == nil
        var outEnd = Self.outgoingEnd(item: item, analysis: outAnalysis, deckDuration: pos.duration)
        if outEnd.end == nil, let assumed = assumedLength(item: item, position: pos.current, now: now) {
            // A live stream that never reports a length: plan against an assumed one rather than never mixing.
            outEnd = OutgoingEnd(duration: assumed, audibleEnd: nil)
        } else if outEnd.end != nil {
            unknownLengthSince = nil
        }
        // The length the planner works with: the deck's, else the assumed one.
        let outDuration = pos.duration > 0 ? pos.duration : outEnd.duration
        let toEnd = outEnd.end.map { max(0, ($0 - pos.current) / rate) } ?? .infinity
        if endRule, outEnd.end == nil, !skipRequested {
            // A stream that has not reported its length: nothing can be placed against its end yet (a plan now
            // would start at once). Planning begins as soon as the duration is known, or after
            // `unknownLengthPlanAfterSeconds` against an assumed length.
            discardPrep()
            publish(.playing(secondsToMix: nil), now: now)
            return
        }

        let emergencyWindow = remaining <= emergencyWindowSeconds
            || (endRule && toEnd <= emergencyWindowSeconds + max(0, endGuardSeconds))
        // Mix now plans at once when both analyses are known, else after a short wait for the local ones.
        let ready = (skipRequested && oneShot == nil) || emergencyWindow || (analysisKnown(item) && analysisKnown(next))
            || (oneShot.map { now >= $0.analysisDeadline } ?? false)
        guard ready else {
            publish(.playing(secondsToMix: nil), now: now)
            return
        }

        // Inputs for the planner.
        let incLoadedHere = loaded?.itemID == next.id && loaded?.deck == idle
        // The user's own song has its place before it is loaded again for the mix.
        let incStandsHere = incLoadedHere || (userPickItem?.deck == idle && userPickItem?.item.id == next.id)
        let incAnalysis = Self.entering(currentAnalysis(for: next, on: incLoadedHere ? idle : nil, host: host),
                                        at: incStandsHere ? host.chosenStart(idle) : nil)
        let bothLocal = item.source.isLocal && next.source.isLocal
        // Without knowledge of one side near the end, plan a grid-less fallback (tempo kept for FX timing).
        let strip = emergencyWindow && !(analysisKnown(item) && analysisKnown(next))
        let planOut = strip ? Self.gridless(outAnalysis) : outAnalysis
        let planInc: TrackAnalysis? = strip ? Self.mixPointsOnly(incAnalysis) : incAnalysis
        let key = makeKey(out: item, inc: next, outA: planOut, incA: planInc,
                          rate: rate, outDuration: outDuration, bothLocal: bothLocal, strip: strip, skip: skipRequested)

        if prep == nil || prep?.key != key || prep?.outgoing != deck,
           !keepPlanDespiteAnalysisJitter(newKey: key, deck: deck, positionSeconds: pos.current, rate: rate, sampleRate: sr) {
            let plan = makePlan(out: item, inc: next, outA: planOut, incA: planInc,
                                outDuration: outDuration, incDuration: next.durationSeconds ?? incAnalysis?.durationSeconds ?? 0,
                                rate: rate, bothLocal: bothLocal)
            let spb = 60.0 / max(1, planOut?.grid?.bpm(around: plan.outgoingEntrySeconds) ?? 120)
            var p = Prep(outgoing: deck, incoming: idle, outgoingItem: item, incomingItem: next, plan: plan, key: key,
                         outgoingAnalysis: planOut, incomingAnalysis: planInc,
                         skip: skipRequested, trackSecondsPerBeat: spb, settingsKey: settingsKey())
            if skipRequested {
                // A streaming incoming deck also needs its muted run-up before the start beat.
                p = retimedPrep(p, host: host, positionSeconds: pos.current, rate: rate,
                                leadWall: skipLeadSeconds + streamLeadWall(p),
                                duration: outDuration, pullEarlier: true)
            }
            prep = p
            setSummary(summaryText(p))
        }
        guard var p = prep else { return }

        // Geometry in wall (audio-clock) seconds.
        var geometry = computeGeometry(p, positionSeconds: pos.current, rate: rate, sampleRate: sr)

        // Planned start already passed (joined late, user seek, slow load): shift to the next phrase.
        if geometry.toActivation < -0.25 {
            p = retimedPrep(p, host: host, positionSeconds: pos.current, rate: rate,
                            leadWall: max(geometry.armLead, 1.0) + 0.5, duration: outDuration)
            prep = p
            setSummary(summaryText(p))
            geometry = computeGeometry(p, positionSeconds: pos.current, rate: rate, sampleRate: sr)
        }

        let streamIncoming = !next.source.isLocal
        // End-of-song rule: finish at least `endGuardSeconds` before the outgoing song's (audible) end. Pulls a late
        // plan earlier, shortens it when it no longer fits, and starts a short one at once inside the last seconds.
        if endRule, let end = outEnd.end {
            let incomingReady = loaded?.itemID == next.id && loaded?.deck == idle && !loading
            let allowance = 0.3 + (incomingReady ? 0 : max(0, deadlineLoadAllowanceSeconds))
            // Each candidate plan needs its own run-up: a gridless or immediate plan has no muted stream lead, while
            // the plan it replaces may have had one (beat-matched into a stream with a known grid).
            let leadFor: (Prep) -> Double = { [unowned self] q in
                computeGeometry(q, positionSeconds: pos.current, rate: rate, sampleRate: sr)
                    .triggerLead(streamLead: streamLeadWall(q), latency: streamStartLatencySeconds, stream: streamIncoming)
                    + allowance
            }
            let enforced = enforceEndRule(p, positionSeconds: pos.current, rate: rate, end: end,
                                          duration: outEnd.duration, leadWall: leadFor)
            if enforced.plan != p.plan || enforced.immediate != p.immediate {
                p = enforced
                prep = p
                setSummary(summaryText(p))
                geometry = computeGeometry(p, positionSeconds: pos.current, rate: rate, sampleRate: sr)
            }
        }

        // Preroll: load the next track on the idle deck.
        let trigger = geometry.triggerLead(streamLead: streamLeadWall(p), latency: streamStartLatencySeconds, stream: streamIncoming)
        // The early pre-scan preroll is pointless when the on-air song is of the same one-stream-per-account service
        // (Spotify to Spotify, Apple Music to Apple Music): the idle deck can't play beside it, so no scan can run.
        let preroll = Self.prerollSeconds(base: settings.prerollSeconds,
                                          streamIncoming: streamIncoming && !Self.isNoOverlapPair(item, next),
                                          streamScanPreroll: streamScanPrerollSeconds)
        let shouldLoad = geometry.toActivation <= max(preroll, trigger + 3) || p.skip || emergencyWindow
        if shouldLoad, !loading {
            if let l = loaded, l.itemID == next.id, l.deck == idle {
                let wanted = loadStartSeconds(p)
                if !host.isBeingMoved(idle) {
                    if abs(wanted - l.startAt) > 0.001 || standsElsewhere(idle, than: wanted, host: host) {
                        host.recue(idle, to: wanted)   // not a user seek: a pre-scan on the deck carries on
                    }
                    loaded?.startAt = wanted
                    loaded?.entry = p.plan.mixPoint.incomingSeconds
                }
                applyTrim(host, deck: idle, analysis: incAnalysis)
            } else {
                startLoad(host, prep: p, now: now)
            }
        }

        let isLoaded = loaded?.itemID == next.id && loaded?.deck == idle && !loading
        if isLoaded, holdOffUntil <= now, geometry.toActivation <= trigger, !host.isBeingMoved(idle) {
            // The previous transition is still gliding this deck back to native tempo. A rate that changes
            // after arming would drift the beat grid under the blend, so freeze it where it is first
            // (cancelling with no transition running only stops the glide) and arm on a later tick.
            if let t = tail, t.deck == deck, now < t.until {
                host.cancelTransition()
                tail = nil
                holdOffUntil = now + 0.3
                publish(.playing(secondsToMix: (max(0, geometry.toBeatZero) * 10).rounded() / 10), now: now)
                return
            }
            arm(host, prep: p, positionSeconds: pos.current, rate: rate, now: now)
            return
        }

        if loading || (shouldLoad && !isLoaded) {
            publish(.preparing(nextTitle: next.title), now: now)
        } else {
            let seconds = (max(0, geometry.toBeatZero) * 10).rounded() / 10
            publish(.playing(secondsToMix: seconds), now: now)
        }
    }

    /// A file comes in from where it stands, so the user may have left it anywhere but there. (A stream is put on its place
    /// when it starts.)
    private func standsElsewhere(_ deck: DeckID, than seconds: Double, host: AutopilotDeckHost) -> Bool {
        guard host.isLocal(deck), !host.isPlaying(deck) else { return false }
        let at = host.position(deck)
        return abs(at.current - (at.duration > 0 ? min(seconds, at.duration) : seconds)) > 0.02
    }

    /// Wall seconds before activation inside which a plan is no longer rebuilt just because the analysis moved.
    private static let analysisFreezeSeconds: Double = 15

    /// A streaming deck's live analysis wobbles (tenths of a BPM, confidence, beat phase) on every tick.
    /// Close to the mix, rebuilding the plan for that would retime it, and a skip retimed inside its lead
    /// jumps to the next phrase, again and again. Keep the plan when only the analysis numbers changed
    /// (same tracks, settings and mode, analysis neither appearing nor disappearing) and the mix is near.
    /// Beat alignment at arm time comes from the live beat, so the frozen plan stays accurate. A mix place the user moved
    /// is no jitter: it counts at once.
    private func keepPlanDespiteAnalysisJitter(newKey: PlanKey, deck: DeckID, positionSeconds: Double,
                                               rate: Double, sampleRate: Double) -> Bool {
        guard let p = prep, p.outgoing == deck else { return false }
        var old = p.key
        guard old.out.present == newKey.out.present, old.out.source == newKey.out.source,
              old.inc.present == newKey.inc.present, old.inc.source == newKey.inc.source,
              old.out.mixOut10ms == newKey.out.mixOut10ms, old.inc.mixIn10ms == newKey.inc.mixIn10ms else { return false }
        old.out = newKey.out
        old.inc = newKey.inc
        guard old == newKey else { return false }
        let g = computeGeometry(p, positionSeconds: positionSeconds, rate: rate, sampleRate: sampleRate)
        return g.toActivation > -0.25 && g.toActivation <= Self.analysisFreezeSeconds
    }

    private struct Geometry {
        /// Wall seconds until transition beat 0.
        var toBeatZero: Double
        /// Wall seconds until the earliest thing the recipe does.
        var toActivation: Double
        /// Wall seconds per transition beat.
        var beatWall: Double
        /// Wall seconds from activation to the incoming start.
        var activationToIncomingStart: Double
        var armLead: Double

        func triggerLead(streamLead: Double, latency: Double, stream: Bool) -> Double {
            var lead = armLead
            if stream { lead = max(lead, streamLead + latency + 0.5 - activationToIncomingStart) }
            return lead
        }
    }

    private func computeGeometry(_ p: Prep, positionSeconds: Double, rate: Double, sampleRate: Double) -> Geometry {
        let toBeat0 = (p.plan.outgoingStartSeconds - positionSeconds) / rate
        let act = Self.activationBeat(of: p.plan.recipe)
        let beatWall = p.trackSecondsPerBeat / rate
        return Geometry(toBeatZero: toBeat0, toActivation: toBeat0 + act * beatWall, beatWall: beatWall,
                        activationToIncomingStart: (p.plan.recipe.incomingStartBeat - act) * beatWall,
                        armLead: max(2 * beatWall, 1.0))
    }

    /// Wall seconds the streaming incoming deck plays before its start position (0 when it can't lead).
    private func streamLeadWall(_ p: Prep) -> Double {
        guard !p.incomingItem.source.isLocal else { return 0 }
        let rate = max(0.1, p.plan.recipe.tempo.incomingRate)
        return streamLeadTrackSeconds(p) / rate
    }

    private func streamLeadTrackSeconds(_ p: Prep) -> Double {
        // No overlap: the incoming can't be pre-rolled audibly (or inaudibly) next to the outgoing stream, so it
        // starts exactly at its start beat.
        guard !p.incomingItem.source.isLocal, !Self.isNoOverlapPair(p.outgoingItem, p.incomingItem),
              p.plan.recipe.requiresBeatMatch, p.plan.mixPoint.isBeatMatched else { return 0 }
        return max(0, min(streamLeadSeconds, p.plan.incomingStartSeconds))
    }

    private func loadStartSeconds(_ p: Prep) -> Double {
        max(0, p.plan.incomingStartSeconds - streamLeadTrackSeconds(p))
    }

    // MARK: Plan construction

    private func settingsKey() -> SettingsKey {
        SettingsKey(style: settings.style, arc: settings.arc, length: settings.preferredLengthBeats, sync: settings.localSyncRange,
                    tempoMode: settings.tempoMode)
    }

    private func aKey(_ a: TrackAnalysis?) -> AKey {
        guard let a else { return AKey() }
        return AKey(present: true, source: a.source,
                    bpm10: Int(((a.grid?.bpm ?? 0) * 10).rounded()),
                    confidence20: Int(((a.grid?.confidence ?? 0) * 20).rounded()),
                    firstBeat10ms: Int(((a.grid?.firstBeatSeconds ?? 0) * 100).rounded()),
                    phraseCount: a.phrases?.phraseStartBeats.count ?? 0,
                    duration: Int(a.durationSeconds.rounded()),
                    mixIn10ms: a.songRange?.mixInSeconds.map { Int(($0 * 100).rounded()) } ?? -1,
                    mixOut10ms: a.songRange?.mixOutSeconds.map { Int(($0 * 100).rounded()) } ?? -1)
    }

    private func makeKey(out: QueueItem, inc: QueueItem, outA: TrackAnalysis?, incA: TrackAnalysis?, rate: Double,
                         outDuration: Double, bothLocal: Bool, strip: Bool, skip: Bool) -> PlanKey {
        PlanKey(outgoingID: out.id, incomingID: inc.id, out: aKey(outA), inc: aKey(incA),
                outDuration: outDuration.isFinite && outDuration > 0 ? Int(min(outDuration, 1e7).rounded()) : 0,
                rate: Int((rate * 1000).rounded()), style: settings.style, arc: settings.arc,
                length: settings.preferredLengthBeats, sync: bothLocal ? settings.localSyncRange : 0.08,
                tempoMode: settings.tempoMode, strip: strip, skip: skip, historyCount: history.count,
                advice: transitionAdvice(out: out, inc: inc))
    }

    /// AI DJ (M8): the advisor's advice for the pair, with a vinyl brake swapped for an echo freeze when the
    /// outgoing deck is a stream (streams can't be braked, as with spinbacks).
    private func transitionAdvice(out: QueueItem, inc: QueueItem) -> TransitionAdvice? {
        transitionAdvisor?.advice(outgoing: out, incoming: inc)?.substitutingUnavailableMoments(outgoingIsLocal: out.source.isLocal)
    }

    private func plannerTrack(_ item: QueueItem, analysis a: TrackAnalysis?, duration: Double) -> PlannerTrack {
        let d = duration > 0 ? duration : (item.durationSeconds ?? a?.durationSeconds ?? 0)
        // Live (YouTube) analyses are often stored before the stream reported its duration.
        var analysis = a
        if let current = analysis, current.durationSeconds <= 0, d > 0 { analysis?.durationSeconds = d }
        return PlannerTrack(id: item.trackID, title: item.title, artist: item.artist, durationSeconds: d, analysis: analysis)
    }

    /// - Parameter lengthCapBeats: the end-of-song rule's hard cap on the transition's length (nil = none).
    private func makePlan(out: QueueItem, inc: QueueItem, outA: TrackAnalysis?, incA: TrackAnalysis?,
                          outDuration: Double, incDuration: Double, rate: Double, bothLocal: Bool,
                          lengthCapBeats: Double? = nil) -> TransitionPlan {
        var constraints = TransitionConstraints()
        constraints.maxSyncRange = bothLocal ? settings.localSyncRange : 0.08
        // M7: the preference is 8...64 beats. An Autopilot skip ("move on, next phrase") never exceeds 16;
        // Mix now uses the chosen length (it starts now, but the user picked how long the blend lasts).
        let preferred = max(8, min(64, settings.preferredLengthBeats.isFinite ? settings.preferredLengthBeats : 32))
        constraints.maxLengthBeats = (skipRequested && oneShot == nil) ? min(16, preferred) : preferred
        if let cap = lengthCapBeats, cap.isFinite {
            constraints.maxLengthBeats = max(8, min(constraints.maxLengthBeats, cap))
            constraints.lengthCapBeats = max(4, cap)
        }
        constraints.tempoMode = settings.tempoMode
        // Plan §4: one stream per account (Spotify, Apple Music): the pair must never overlap. The selector then
        // allows only a quick cut or an echo out, with no pre-roll and no beat-matching into the stream.
        let noOverlap = Self.isNoOverlapPair(out, inc)
        constraints.noOverlap = noOverlap
        var incPlanned = incA
        if !inc.source.isLocal {
            if beatMatchStreamingIncoming && !noOverlap {
                // A stream entering at its very first phrase would start ~0 s before it is heard: no time for
                // its live beat tracker or the phase lock (live session: a steady 0.4-beat flam).
                constraints.minimumIncomingEntrySeconds = streamLeadSeconds
            } else {
                // Default: no beat-matched blend into a stream (see `beatMatchStreamingIncoming`). Its tempo,
                // key and energy still shape the choice (echo out, filter wash, cut on the one).
                incPlanned?.grid?.confidence = 0
            }
        }
        let from = plannerTrack(out, analysis: outA, duration: outDuration)
        let to = plannerTrack(inc, analysis: incPlanned, duration: incDuration)
        let advice = transitionAdvice(out: out, inc: inc)
        let plan = TransitionSelector.plan(from: from, to: to, style: settings.style, history: history, arc: settings.arc,
                                           constraints: constraints, outgoingPlaybackRate: rate, advice: advice)
        // Decision 4: a streaming outgoing deck can't be spun back. Re-plan without grids (an echo out).
        if plan.choice.kind == .spinback, !out.source.isLocal {
            return TransitionSelector.plan(from: plannerTrack(out, analysis: Self.gridless(outA), duration: outDuration),
                                           to: plannerTrack(inc, analysis: Self.mixPointsOnly(incA), duration: incDuration),
                                           style: settings.style, history: history, arc: settings.arc,
                                           constraints: constraints, outgoingPlaybackRate: rate, advice: advice)
        }
        return plan
    }

    /// Plan §4: both items come from the same streaming service and that service allows one stream per account.
    static func isNoOverlapPair(_ out: QueueItem, _ inc: QueueItem) -> Bool {
        guard let service = out.source.service, service == inc.source.service else { return false }
        return service.exclusiveStreaming
    }

    private func summaryText(_ p: Prep) -> String {
        var parts = [p.plan.recipe.summary]
        if let ok = p.outgoingAnalysis?.key, let ik = p.incomingAnalysis?.key {
            parts.append("\(ok.camelot) → \(ik.camelot)")
        }
        if let ob = p.plan.choice.features.outgoingBPM, let ib = p.plan.choice.features.incomingBPM {
            parts.append(String(format: "%.0f → %.0f BPM", ob, ib))
        }
        return parts.joined(separator: " · ")
    }

    /// The earliest beat at which the recipe does anything (<= 0).
    static func activationBeat(of recipe: TransitionRecipe) -> Double {
        var m = min(0, recipe.incomingStartBeat)
        for lane in recipe.lanes {
            if let first = lane.points.first { m = min(m, first.beat) }
        }
        for event in recipe.fxEvents { m = min(m, event.beat) }
        return m
    }

    // MARK: Retiming (skip, late start, emergency)

    /// Moves the plan so it starts no earlier than `leadWall` seconds from now: the nearest upcoming
    /// phrase of the outgoing track when beat-matched, otherwise (or when no phrase fits) a
    /// grid-less fallback that starts at once. Never returns a plan that starts in the past.
    private func retimedPrep(_ p: Prep, host: AutopilotDeckHost, positionSeconds: Double, rate: Double,
                             leadWall: Double, duration: Double, pullEarlier: Bool = false) -> Prep {
        var q = p
        q.immediate = false
        let earliest = positionSeconds + leadWall * rate
        if let shifted = Self.retimeToPhrase(p.plan, out: p.outgoingAnalysis, earliestTrackSeconds: earliest, duration: duration) {
            q.plan = shifted
            return q
        }
        // Fall back to a plan without grids, then start it at the earliest moment.
        return gridlessPrep(p, earliestTrackSeconds: earliest, duration: duration, rate: rate, exactly: pullEarlier)
    }

    /// `p` re-planned without grids (the user's mix points kept) and started no earlier than `earliestTrackSeconds`
    /// (exactly then with `exactly`). `duration` is where the outgoing audio ends.
    private func gridlessPrep(_ p: Prep, earliestTrackSeconds earliest: Double, duration: Double, rate: Double,
                              lengthCapBeats: Double? = nil, exactly: Bool) -> Prep {
        var q = p
        q.immediate = false
        let bothLocal = p.outgoingItem.source.isLocal && p.incomingItem.source.isLocal
        let gridlessOut = Self.gridless(p.outgoingAnalysis)
        let incomingMixPoints = Self.mixPointsOnly(p.incomingAnalysis)
        var fallback = makePlan(out: p.outgoingItem, inc: p.incomingItem, outA: gridlessOut, incA: incomingMixPoints,
                                outDuration: duration, incDuration: p.incomingItem.durationSeconds ?? 0,
                                rate: rate, bothLocal: bothLocal, lengthCapBeats: lengthCapBeats)
        q.outgoingAnalysis = gridlessOut
        q.incomingAnalysis = incomingMixPoints
        fallback = Self.startNoEarlier(fallback, earliestTrackSeconds: earliest, secondsPerBeat: q.trackSecondsPerBeat,
                                       duration: duration, exactly: exactly)
        q.plan = fallback
        return q
    }

    // MARK: End-of-song rule

    /// Where the outgoing song ends: its duration (the deck's, else the queue item's or the analysis's; 0 = unknown)
    /// and its measured audible end (a silent tail), when the analysis has one.
    struct OutgoingEnd: Equatable {
        var duration: Double
        var audibleEnd: Double?
        var end: Double? { TransitionDeadline.effectiveEnd(duration: duration, audibleEnd: audibleEnd) }
    }

    nonisolated static func outgoingEnd(item: QueueItem, analysis: TrackAnalysis?, deckDuration: Double) -> OutgoingEnd {
        var duration = deckDuration.isFinite && deckDuration > 0 ? deckDuration : 0
        if duration <= 0, let d = item.durationSeconds, d.isFinite, d > 0 { duration = d }
        if duration <= 0, let d = analysis?.durationSeconds, d.isFinite, d > 0 { duration = d }
        return OutgoingEnd(duration: duration, audibleEnd: analysis?.loudness?.audibleEndSeconds)
    }

    /// The length assumed for `item` when it never reported one: nil until it has played `unknownLengthPlanAfterSeconds`
    /// (audio clock) with no length, then where it was first seen plus `unknownLengthAssumedSeconds` (a live stream has
    /// no end of its own; mixing out after a few minutes is the safe default). A skip does not wait for it.
    private func assumedLength(item: QueueItem, position: Double, now: Double) -> Double? {
        if unknownLengthSince?.itemID != item.id {
            unknownLengthSince = (item.id, now, position.isFinite ? max(0, position) : 0)
        }
        guard let since = unknownLengthSince, now - since.at >= max(0, unknownLengthPlanAfterSeconds) else { return nil }
        return since.position + max(60, unknownLengthAssumedSeconds)
    }

    /// Applies `TransitionDeadline` to the upcoming transition (Autopilot / AI DJ runs). A plan that already ends
    /// `endGuardSeconds` before `end` is returned untouched (an earlier phrase, mix-out or outro stays). A later one is
    /// pulled back to the latest start that fits (bar or phrase aligned on a confident grid). When even that is
    /// sooner than the controller can arm (`leadWall` wall seconds from now), the transition is re-planned shorter,
    /// down to two bars. When nothing fits, or the song is already inside its last `endGuardSeconds`, a short, safe
    /// transition (a quick blend, or an echo out / cut where nothing may overlap) starts as soon as possible.
    /// - Parameters:
    ///   - end: the outgoing song's effective end (audible end or duration), track seconds.
    ///   - duration: the outgoing song's duration (for re-planning).
    private func enforceEndRule(_ p: Prep, positionSeconds position: Double, rate: Double, end: Double,
                                duration: Double, leadWall: (Prep) -> Double) -> Prep {
        let guardSeconds = max(0, endGuardSeconds)
        /// The earliest track second `q` can activate: each candidate with its own run-up (`leadWall`).
        func earliestActivation(_ q: Prep) -> Double { position + max(0, leadWall(q)) * rate }
        /// The safety net's plan, placed on its own run-up (a gridless plan has no stream lead; its shape does not
        /// depend on where it starts, so a first build tells the run-up).
        func immediate() -> Prep {
            let probe = immediatePrep(p, earliestTrackSeconds: position, end: end, rate: rate)
            return immediatePrep(p, earliestTrackSeconds: earliestActivation(probe), end: end, rate: rate)
        }
        func activation(_ q: Prep) -> Double {
            q.plan.outgoingStartSeconds + Self.activationBeat(of: q.plan.recipe) * q.trackSecondsPerBeat
        }
        func length(_ q: Prep) -> Double { q.plan.recipe.lengthBeats * q.trackSecondsPerBeat }
        func fits(_ q: Prep) -> Bool {
            TransitionDeadline.fits(start: q.plan.outgoingStartSeconds, length: length(q), duration: end, audibleEnd: nil,
                                    guardSeconds: guardSeconds)
        }

        // Safety net: inside the last seconds with nothing running. An immediate plan already made is kept.
        if TransitionDeadline.mustStartNow(position: position, duration: end, audibleEnd: nil, transitionRunning: false,
                                           guardSeconds: guardSeconds) {
            return p.immediate ? p : immediate()
        }
        if p.immediate || fits(p) { return p }

        /// `q` moved to the latest start that fits it (snapped, else the plain deadline), unless that is too soon.
        func movedToDeadline(_ q: Prep) -> Prep? {
            let grid = Self.confidentGrid(q.outgoingAnalysis)
            let phrases = q.outgoingAnalysis?.phrases?.phraseStartBeats ?? []
            var starts: [Double] = []
            if let snapped = TransitionDeadline.latestStart(duration: end, audibleEnd: nil, length: length(q), grid: grid,
                                                            phraseStartBeats: phrases,
                                                            entryOffsetBeats: q.plan.layout.audibleEntryBeat,
                                                            guardSeconds: guardSeconds) {
                starts.append(snapped)
            }
            if let raw = TransitionDeadline.deadline(duration: end, audibleEnd: nil, length: length(q), guardSeconds: guardSeconds),
               grid == nil || grid.map({ $0.beatIndex(at: raw).rounded(.down) >= 0 }) == true {
                // On a grid, the latest whole beat (rounding to the nearest beat could land after the deadline).
                starts.append(grid.map { $0.time(ofBeat: $0.beatIndex(at: raw).rounded(.down)) } ?? raw)
            }
            for start in starts {
                var moved = q
                moved.plan = Self.movedPlan(q.plan, toStartSeconds: start, grid: grid, secondsPerBeat: q.trackSecondsPerBeat,
                                            guardSeconds: guardSeconds)
                if activation(moved) >= earliestActivation(moved) - 1e-6, fits(moved) { return moved }
            }
            return nil
        }

        // 1. The same transition, earlier.
        if let moved = movedToDeadline(p) { return moved }

        // 2. Shorter: as many whole bars as fit between the earliest start and the deadline (two bars at least).
        let spb = max(0.01, p.trackSecondsPerBeat)
        let earliestStart = earliestActivation(p) - Self.activationBeat(of: p.plan.recipe) * spb
        if let available = TransitionDeadline.availableLength(from: earliestStart, duration: end, audibleEnd: nil,
                                                              guardSeconds: guardSeconds) {
            let fitBeats = (available / spb / 4).rounded(.down) * 4
            if fitBeats >= TransitionDeadline.minimumLengthBeats, fitBeats * spb >= TransitionDeadline.minimumLengthSeconds,
               fitBeats < p.plan.recipe.lengthBeats {
                var shorter = p
                let bothLocal = p.outgoingItem.source.isLocal && p.incomingItem.source.isLocal
                shorter.plan = makePlan(out: p.outgoingItem, inc: p.incomingItem, outA: p.outgoingAnalysis,
                                        incA: p.incomingAnalysis, outDuration: duration,
                                        incDuration: p.incomingItem.durationSeconds ?? 0, rate: rate, bothLocal: bothLocal,
                                        lengthCapBeats: fitBeats)
                if var moved = movedToDeadline(shorter) {
                    moved.plan.warnings.append("Shortened to \(Int(moved.plan.recipe.lengthBeats)) beats: the outgoing song is ending")
                    return moved
                }
            }
        }

        // 3. Nothing fits: start a short, safe transition as soon as possible.
        return immediate()
    }

    /// The end-of-song safety net's plan: without grids, at most two bars, starting at `earliestTrackSeconds`.
    private func immediatePrep(_ p: Prep, earliestTrackSeconds: Double, end: Double, rate: Double) -> Prep {
        var q = gridlessPrep(p, earliestTrackSeconds: earliestTrackSeconds, duration: end, rate: rate,
                             lengthCapBeats: TransitionDeadline.minimumLengthBeats, exactly: true)
        q.immediate = true
        q.plan.warnings.append("Started at once: the outgoing song is about to end")
        return q
    }

    /// The outgoing grid when it is trustworthy enough to place a transition on (bar and phrase snapping).
    nonisolated static func confidentGrid(_ a: TrackAnalysis?) -> BeatGrid? {
        guard let grid = a?.grid, grid.bpm > 0, grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch else { return nil }
        return grid
    }

    /// `plan` with transition beat 0 moved to `start` (track seconds; to the nearest grid beat when `grid` is given).
    /// Everything else (kind, length, recipe, incoming entry) is kept.
    nonisolated static func movedPlan(_ plan: TransitionPlan, toStartSeconds start: Double, grid: BeatGrid?,
                                      secondsPerBeat: Double, guardSeconds: Double) -> TransitionPlan {
        var q = plan
        let drop = plan.layout.audibleEntryBeat
        if let grid {
            let beat0 = grid.beatIndex(at: start).rounded()
            if plan.outgoingStartBeat != nil { q.outgoingStartBeat = beat0 }
            q.outgoingStartSeconds = grid.time(ofBeat: beat0)
            q.outgoingEntrySeconds = grid.time(ofBeat: beat0 + drop)
            switch plan.mixPoint {
            case .beatMatched(_, _, let inBeat, let inSeconds):
                q.mixPoint = .beatMatched(outgoingBeat: Int((beat0 + drop).rounded()), outgoingSeconds: q.outgoingEntrySeconds,
                                          incomingBeat: inBeat, incomingSeconds: inSeconds)
            case .nonBeatmatched(_, let inSeconds):
                q.mixPoint = .nonBeatmatched(outgoingSeconds: q.outgoingEntrySeconds, incomingSeconds: inSeconds)
            }
        } else {
            q.outgoingStartSeconds = start
            q.outgoingEntrySeconds = start + drop * secondsPerBeat
            switch plan.mixPoint {
            case .beatMatched(_, _, _, let inSeconds), .nonBeatmatched(_, let inSeconds):
                q.mixPoint = .nonBeatmatched(outgoingSeconds: q.outgoingEntrySeconds, incomingSeconds: inSeconds)
            }
        }
        q.warnings.append("Moved earlier: it ends at least \(Int(guardSeconds.rounded())) s before the outgoing song does")
        return q
    }

    /// The same track knowledge with the beat grid distrusted (confidence 0): tempo is kept so FX still
    /// lock to the outgoing track's beat length, but the planner will not beat-match.
    /// The user's mix points (song range) are kept.
    nonisolated static func gridless(_ a: TrackAnalysis?) -> TrackAnalysis? {
        guard let a, let g = a.grid, g.bpm > 0 else { return mixPointsOnly(a) }
        var result = TrackAnalysis(source: .manual, durationSeconds: a.durationSeconds,
                                   grid: BeatGrid(bpm: g.bpm, firstBeatSeconds: g.firstBeatSeconds, beatsPerBar: g.beatsPerBar,
                                                  downbeatPhase: g.downbeatPhase, confidence: 0))
        result.songRange = a.songRange
        return result
    }

    /// Where the user wants the mix to leave the one song and to start the other; nil where Lyra chooses.
    nonisolated private static func mixPlaces(_ outgoing: TrackAnalysis?, _ incoming: TrackAnalysis?) -> [Double?] {
        [outgoing?.songRange?.mixOutSeconds, incoming?.songRange?.mixInSeconds]
    }

    /// What is known about the waiting song, entered where the user put it, if they did.
    nonisolated static func entering(_ a: TrackAnalysis?, at seconds: Double?) -> TrackAnalysis? {
        guard let seconds else { return a }
        var result = a ?? TrackAnalysis(source: .manual, durationSeconds: 0)
        result.songRange = SongRange(mixInSeconds: seconds, mixOutSeconds: a?.songRange?.mixOutSeconds)
        return result
    }

    /// An incoming track's knowledge reduced to the user's mix points, for the grid-less re-plans (retime
    /// fallback, streaming spinback): nothing else is trusted, but a mix-in the user set still applies.
    /// nil when the user set none.
    nonisolated static func mixPointsOnly(_ a: TrackAnalysis?) -> TrackAnalysis? {
        guard let a, let range = a.songRange, !range.isEmpty else { return nil }
        var result = TrackAnalysis(source: .manual, durationSeconds: a.durationSeconds)
        result.songRange = range
        return result
    }

    static func retimeToPhrase(_ plan: TransitionPlan, out: TrackAnalysis?, earliestTrackSeconds: Double,
                               duration: Double) -> TransitionPlan? {
        guard var analysis = out, let grid = analysis.grid, grid.bpm > 0 else { return nil }
        // Beat-matched plans keep their incoming entry; non-beatmatched ones (low-confidence grids,
        // clash kinds) still land on the outgoing track's phrase structure, best effort.
        let beatMatchedIncoming: (beat: Int, seconds: Double)?
        let nonMatchedIncomingSeconds: Double
        switch plan.mixPoint {
        case .beatMatched(_, _, let inBeat, let inSeconds):
            beatMatchedIncoming = (inBeat, inSeconds)
            nonMatchedIncomingSeconds = inSeconds
        case .nonBeatmatched(_, let inSeconds):
            beatMatchedIncoming = nil
            nonMatchedIncomingSeconds = inSeconds
        }
        if analysis.durationSeconds <= 0 { analysis.durationSeconds = duration }
        let total = MixPointFinder.totalBeats(of: analysis, grid: grid)
        let drop = plan.layout.audibleEntryBeat
        let tail = plan.layout.outgoingSourceTailBeats
        let act = activationBeat(of: plan.recipe)

        var candidates: [Int]
        if let starts = analysis.phrases?.phraseStartBeats, !starts.isEmpty {
            candidates = starts.filter { $0 >= 0 }
        } else {
            candidates = []
            var b = grid.nextDownbeat(atOrAfter: 0)
            while b <= total { candidates.append(b); b += 32 }
        }
        for phrase in candidates {
            let beat0 = Double(phrase) - drop
            guard beat0 >= 0, Double(phrase) + tail <= Double(total) else { continue }
            if grid.time(ofBeat: beat0 + act) >= earliestTrackSeconds {
                var q = plan
                if let incoming = beatMatchedIncoming {
                    q.mixPoint = .beatMatched(outgoingBeat: phrase, outgoingSeconds: grid.time(ofBeat: Double(phrase)),
                                              incomingBeat: incoming.beat, incomingSeconds: incoming.seconds)
                } else {
                    q.mixPoint = .nonBeatmatched(outgoingSeconds: grid.time(ofBeat: Double(phrase)),
                                                 incomingSeconds: nonMatchedIncomingSeconds)
                }
                q.outgoingStartBeat = beat0
                q.outgoingStartSeconds = grid.time(ofBeat: beat0)
                q.outgoingEntrySeconds = grid.time(ofBeat: Double(phrase))
                return q
            }
        }
        return nil
    }

    /// Shifts a grid-less plan so its first action is no earlier than `earliestTrackSeconds`; when the
    /// drop would fall past the end of the outgoing track it becomes a quick cut.
    /// With `exactly` (a skip), the plan starts at the earliest moment even if it was planned later.
    private static func startNoEarlier(_ plan: TransitionPlan, earliestTrackSeconds: Double, secondsPerBeat: Double,
                                       duration: Double, exactly: Bool = false) -> TransitionPlan {
        var q = plan
        let act = activationBeat(of: q.recipe)
        let drop = q.layout.audibleEntryBeat
        let startForActivation = earliestTrackSeconds - act * secondsPerBeat
        if exactly || q.outgoingStartSeconds < startForActivation { q.outgoingStartSeconds = startForActivation }
        q.outgoingEntrySeconds = q.outgoingStartSeconds + drop * secondsPerBeat
        if duration > 0, q.outgoingEntrySeconds > duration - 0.25, q.choice.kind != .quickCut {
            q = quickCut(basedOn: q, earliestTrackSeconds: earliestTrackSeconds, secondsPerBeat: secondsPerBeat)
        } else if duration > 0, q.choice.kind == .crossfade {
            // A crossfade needs the outgoing source for its whole length: shorten it to what is left, else cut.
            let beatsLeft = ((duration - 0.25 - q.outgoingStartSeconds) / max(0.01, secondsPerBeat) / 4).rounded(.down) * 4
            if beatsLeft < q.layout.lengthBeats {
                q = beatsLeft >= 8
                    ? shortenedCrossfade(q, lengthBeats: beatsLeft)
                    : quickCut(basedOn: q, earliestTrackSeconds: earliestTrackSeconds, secondsPerBeat: secondsPerBeat)
            }
        }
        return q
    }

    private static func shortenedCrossfade(_ plan: TransitionPlan, lengthBeats: Double) -> TransitionPlan {
        var q = plan
        q.layout = RecipeFactory.layout(kind: .crossfade, lengthBeats: lengthBeats)
        q.recipe = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: lengthBeats))
        q.choice.lengthBeats = q.layout.lengthBeats
        q.issues = RecipeValidator.validate(q.recipe, outgoingBPM: nil, incomingBPM: nil)
        q.warnings.append("Shortened the crossfade to \(Int(q.layout.lengthBeats)) beats: the outgoing track is ending")
        return q
    }

    private static func quickCut(basedOn plan: TransitionPlan, earliestTrackSeconds: Double, secondsPerBeat: Double) -> TransitionPlan {
        let layout = RecipeFactory.layout(kind: .quickCut, lengthBeats: 4)
        let recipe = RecipeFactory.make(RecipeRequest(kind: .quickCut, lengthBeats: 4, preRollBeats: 0))
        let choice = TransitionChoice(kind: .quickCut, lengthBeats: 4, midsCut: false,
                                      reason: "fallback: too little of the outgoing track left", features: plan.choice.features)
        let act = activationBeat(of: recipe)
        let start = earliestTrackSeconds - act * secondsPerBeat
        let entry = max(0, plan.mixPoint.incomingSeconds)   // the user's own place; else the song's beginning (no grids here)
        return TransitionPlan(choice: choice, layout: layout,
                              mixPoint: .nonBeatmatched(outgoingSeconds: start, incomingSeconds: entry), recipe: recipe,
                              outgoingStartBeat: nil, outgoingStartSeconds: start, outgoingEntrySeconds: start,
                              incomingStartSeconds: entry,
                              issues: RecipeValidator.validate(recipe, outgoingBPM: nil, incomingBPM: nil),
                              warnings: plan.warnings + ["Cut on the one: the outgoing track is about to end"])
    }

    // MARK: Load

    private func startLoad(_ host: AutopilotDeckHost, prep p: Prep, now: Double) {
        loading = true
        loaded = nil
        let gen = generation
        let token = UUID()
        loadToken = token
        loadingItem = (p.incomingItem, p.incoming)
        loadStartedAt = now
        let item = p.incomingItem
        let deck = p.incoming
        let startAt = loadStartSeconds(p)
        let entry = p.plan.mixPoint.incomingSeconds
        publish(.preparing(nextTitle: item.title), now: now)
        spawn { me in
            if host.isPlaying(deck) { host.setPlaying(deck, false) }
            let ok = await host.load(item, on: deck, startAt: startAt, autoPlay: false)
            guard gen == me.generation, token == me.loadToken else { return }
            me.loading = false
            me.loadToken = nil
            me.loadingItem = nil
            let t = Double(host.engineFrame) / max(1, host.sampleRate)
            if ok {
                // The user's own pick, reloaded at the mix point, stays the user's pick.
                if me.userPickItem?.item.id != item.id { me.consumedDeckTracks[deck] = item.trackID }
                me.loaded = LoadedIncoming(itemID: item.id, deck: deck, startAt: startAt, entry: entry)
                me.appliedTrim[deck] = nil
                me.applyTrim(host, deck: deck, analysis: me.currentAnalysis(for: item, on: deck, host: host))
            } else {
                // Skip this item, try the next one (R10).
                me.giveUp(item, on: deck)
                me.prep = nil
                me.setSummary(nil)
                me.skipRequested = me.skipRequested && me.queueAccess.nextUnplayed() != nil
                me.recover("could not load \(item.title): skipping", now: t)
                if me.oneShot != nil { me.failOneShot("could not load \(item.title)") }
            }
        }
    }

    private func applyTrim(_ host: AutopilotDeckHost, deck: DeckID, analysis a: TrackAnalysis?) {
        guard let loudness = a?.loudness else { return }
        let trim = loudness.trimDB(toTarget: settings.targetLUFS)
        guard appliedTrim[deck] != trim else { return }
        appliedTrim[deck] = trim
        host.setTrim(deck, dB: trim)
    }

    // MARK: Arm

    private func arm(_ host: AutopilotDeckHost, prep p: Prep, positionSeconds: Double, rate: Double, now: Double) {
        let sr = max(1, host.sampleRate)
        let framesPerBeat = sr * p.trackSecondsPerBeat / rate
        // Exact frame at which the outgoing deck reaches beat 0 on its own clock.
        let delta = (p.plan.outgoingStartSeconds - positionSeconds) / rate * sr
        let target = (Double(host.engineFrame) + delta).rounded()
        let startFrame = target <= 0 ? 0 : UInt64(target)

        host.prepareForTransition(outgoing: p.outgoing)
        curvePrepared = true
        guard host.startTransition(p.plan.recipe, outgoing: p.outgoing, startFrame: startFrame, framesPerBeat: framesPerBeat) else {
            host.restoreAfterTransition()
            curvePrepared = false
            holdOffUntil = now + 1.0
            recover("engine busy: retrying the transition", now: now, hold: 1.0)
            return
        }
        let streamIncoming = !p.incomingItem.source.isLocal
        var a = Active(
            outgoing: p.outgoing, incoming: p.incoming, outgoingItem: p.outgoingItem, incomingItem: p.incomingItem,
            plan: p.plan, startFrame: startFrame, framesPerBeat: framesPerBeat,
            activationBeat: Self.activationBeat(of: p.plan.recipe), settingsKey: p.settingsKey,
            outgoingGridBPM: p.outgoingAnalysis?.grid?.bpm(around: p.plan.outgoingEntrySeconds),
            incomingGridBPM: p.incomingAnalysis?.grid?.bpm(around: p.plan.mixPoint.incomingSeconds),
            outgoingAnalysis: p.outgoingAnalysis, incomingAnalysis: p.incomingAnalysis,
            incomingStartAt: loaded?.startAt ?? p.plan.incomingStartSeconds, streamIncoming: streamIncoming)
        a.noOverlap = Self.isNoOverlapPair(p.outgoingItem, p.incomingItem)
        if streamIncoming {
            let incomingRate = max(0.1, p.plan.recipe.tempo.incomingRate)
            let startTime = (Double(startFrame) + p.plan.recipe.incomingStartBeat * framesPerBeat) / sr
            let leadWall = max(0, p.plan.incomingStartSeconds - a.incomingStartAt) / incomingRate
            a.streamPlayAt = startTime - streamStartLatencySeconds - leadWall
        }
        active = a
        prep = nil
        let secondsToStart = max(0, (Double(startFrame) - Double(host.engineFrame)) / sr)
        publish(.armed(secondsToStart: (secondsToStart * 10).rounded() / 10), now: now)
    }

    // MARK: - Active transition

    private func tickActive(_ host: AutopilotDeckHost, now: Double) {
        guard var a = active else { return }
        let sr = max(1, host.sampleRate)
        let snap = host.transitionSnapshot()

        if snap.finished {
            completeTransition(a, host: host, now: now)
            return
        }
        guard snap.isActive else {
            // Cancelled from outside (or the engine dropped it).
            let started = snap.beat >= a.activationBeat
            abortTransition(a, host: host, started: started, reason: "transition cancelled", normalize: true, now: now)
            return
        }

        let length = a.plan.recipe.lengthBeats
        let started = snap.beat >= a.activationBeat
        if snap.beat < 0 {
            let seconds = max(0, -snap.beat * a.framesPerBeat / sr)
            publish(.armed(secondsToStart: (seconds * 10).rounded() / 10), now: now)
        } else {
            publish(.transitioning(beat: min(snap.beat, length), lengthBeats: length), now: now)
        }

        if !started {
            // Armed but not yet running: the user may still change their mind.
            // (An outgoing deck we paused ourselves for a no-overlap start is not a user pause.)
            if !a.outgoingPausedByUs, !host.isPlaying(a.outgoing),
               host.position(a.outgoing).current < host.position(a.outgoing).duration - 0.5 {
                abortArmed(a, host: host, reason: "paused by user", now: now)
                return
            }
            if a.settingsKey != settingsKey() {
                cancelArmed(a, host: host)
                return
            }
            // Also about where the mix is to be.
            let incoming = Self.entering(currentAnalysis(for: a.incomingItem, on: a.incoming, host: host), at: host.chosenStart(a.incoming))
            let places = Self.mixPlaces(currentAnalysis(for: a.outgoingItem, on: a.outgoing, host: host), incoming)
            if places != Self.mixPlaces(a.outgoingAnalysis, a.incomingAnalysis), !host.isPlaying(a.incoming) {
                cancelArmed(a, host: host)
                return
            }
            if standsElsewhere(a.incoming, than: a.incomingStartAt, host: host) {   // the user has hold of it, or put it back
                cancelArmed(a, host: host)
                return
            }
        }

        // Rates the scheduler wants forwarded to tap decks.
        if !host.isLocal(a.outgoing), !a.outgoingPausedByUs, let r = snap.requestedOutgoingRate, abs(r - host.playbackRate(a.outgoing)) > 1e-4 {
            host.setRate(a.outgoing, r)
        }

        if a.streamIncoming {
            streamTick(&a, snap: snap, host: host, now: now)
            if active == nil { return }   // a stall tore the transition down
        }
        active = a
    }

    private func streamTick(_ a: inout Active, snap: AutopilotTransitionSnapshot, host: AutopilotDeckHost, now: Double) {
        let sr = max(1, host.sampleRate)
        let plan = a.plan
        let incomingRate = max(0.1, plan.recipe.tempo.incomingRate)

        // Start the stream so it reaches its start position at the incoming-start beat.
        if !a.streamStarted, now >= a.streamPlayAt {
            let startTime = (Double(a.startFrame) + plan.recipe.incomingStartBeat * a.framesPerBeat) / sr
            // No overlap: the incoming starts exactly at its start position, never earlier (no pre-roll).
            let wanted = a.noOverlap
                ? plan.incomingStartSeconds
                : min(plan.incomingStartSeconds,
                      max(0, plan.incomingStartSeconds - (startTime - now - streamStartLatencySeconds) * incomingRate))
            if a.noOverlap {
                // One stream per account: the outgoing stops at the moment the incoming starts (log order:
                // pause first). Lyra's own echo FX keeps ringing from the engine's delay line.
                // NOTE (unverified, orchestrator checks live): whether merely LOADING a paused track on the
                // second deck already pauses the first deck's stream on these services. If it does, the
                // outgoing is cut at load time and this policy needs a later load (see plan §4 live check).
                host.setPlaying(a.outgoing, false)
                a.outgoingPausedByUs = true
            }
            if abs(wanted - host.position(a.incoming).current) > 0.03 { host.seek(a.incoming, to: wanted) }
            host.setRate(a.incoming, incomingRate)
            a.lastIncomingRate = incomingRate
            a.lastIncomingRateAt = now
            host.setPlaying(a.incoming, true)
            a.streamStarted = true
            a.streamStartedAt = now
            a.stall = (host.position(a.incoming).current, now)
            if plan.recipe.requiresBeatMatch, a.outgoingGridBPM != nil, a.incomingGridBPM != nil {
                a.phaseLock = PhaseLockController(initialRate: incomingRate)
                a.lastPhaseLockTime = now
            }
            return
        }
        guard a.streamStarted else { return }

        // Stall detection: the stream should be advancing while it plays.
        let position = host.position(a.incoming).current
        if var s = a.stall {
            if position > s.position + 0.01 {
                s = (position, now)
            } else if now - s.since >= stallTimeoutSeconds {
                handleStall(a, host: host, now: now)
                return
            }
            a.stall = s
        } else {
            a.stall = (position, now)
        }

        // Phase lock (live beat on the streams, grid + position on local decks).
        var lockedRate: Double?
        if var pl = a.phaseLock, let outBPM = a.outgoingGridBPM, let inBPM = a.incomingGridBPM {
            let inaudible = snap.beat < plan.layout.audibleEntryBeat
            pl.configuration.maxTrim = inaudible ? inaudibleLockTrim : audibleLockTrim
            let dt = max(0, now - (a.lastPhaseLockTime ?? now))
            if dt > 0,
               let (outPhase, inPhase) = pairedPhases(host, a) {
                let effectiveOut = outBPM * host.playbackRate(a.outgoing)
                lockedRate = pl.update(outgoingPhase: outPhase, incomingPhase: inPhase / max(0.01, plan.recipe.tempo.incomingBeatRatio),
                                       outgoingBPM: effectiveOut, incomingBPM: inBPM, dt: dt)
                a.lastPhaseLockTime = now
            }
            a.phaseLock = pl
        }
        let desired = lockedRate ?? snap.requestedIncomingRate
        // YouTube's player stutters when its rate changes many times a second: at most every
        // `streamRateUpdateInterval` and only for a change of 0.1 % or more.
        if let rate = desired, let last = a.lastIncomingRate,
           abs(rate - last) >= 0.001, now - a.lastIncomingRateAt >= streamRateUpdateInterval {
            host.setRate(a.incoming, rate)
            a.lastIncomingRate = rate
            a.lastIncomingRateAt = now
        }
    }

    /// Beat phases (0..<1) of the outgoing and incoming decks for the phase lock: grid + exact position on
    /// local decks, the (tempo-checked) live beat on streams. A stream's reported position is too coarse to
    /// steer on (live session: the lock swung between its clamps and the stream stuttered), so a stream
    /// without a trustworthy live beat yields nil and the deck simply holds its tempo-matching rate.
    private func pairedPhases(_ host: AutopilotDeckHost, _ a: Active) -> (Double, Double)? {
        guard let o = livePhase(host, deck: a.outgoing, analysis: a.outgoingAnalysis),
              let i = livePhase(host, deck: a.incoming, analysis: a.incomingAnalysis) else { return nil }
        return (o, i)
    }

    /// Phase from the deck's beat grid and its (reported) track position.
    private func gridPhase(_ host: AutopilotDeckHost, deck: DeckID, analysis a: TrackAnalysis?) -> Double? {
        guard let grid = a?.grid, grid.bpm > 0, grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch else { return nil }
        let beats = grid.beatIndex(at: host.position(deck).current)
        return beats - beats.rounded(.down)
    }

    /// Phase from the live beat tracker, only while it is confident and its tempo agrees (±3 %) with what the
    /// deck should be playing. Beatless intros make the tracker guess wildly (live session: 120…179 BPM on a
    /// 130 BPM deck), and steering on those guesses throws the lock off by up to half a beat.
    private func livePhase(_ host: AutopilotDeckHost, deck: DeckID, analysis a: TrackAnalysis?) -> Double? {
        if host.isLocal(deck) { return gridPhase(host, deck: deck, analysis: a) }
        guard let live = host.liveBeat(deck), live.confidence >= 0.5, live.bpm > 0 else { return nil }
        if let grid = a?.grid, grid.bpm > 0 {
            let expected = grid.bpm(around: host.position(deck).current) * max(0.1, host.playbackRate(deck))
            guard abs(live.bpm / expected - 1) <= 0.03 else { return nil }
        }
        let sr = max(1, host.sampleRate)
        let elapsed = Double(host.engineFrame) - Double(live.beatEngineFrame)
        let beats = elapsed / (sr * 60.0 / live.bpm)
        return beats - beats.rounded(.down)
    }

    private func completeTransition(_ a: Active, host: AutopilotDeckHost, now: Double) {
        // Plan decision 6: adopt the scheduler's final state before the app's next params update.
        host.adoptTransitionFinalState()
        host.restoreAfterTransition()
        curvePrepared = false
        // A no-overlap outgoing was already paused by us when the incoming started: don't pause it twice,
        // and never restart it.
        if !a.outgoingPausedByUs { host.setPlaying(a.outgoing, false) }
        host.setRate(a.outgoing, 1.0)
        markPlayed(a.incomingItem.id)
        history.append(a.plan.choice.signature)
        if history.count > 6 { history.removeFirst(history.count - 6) }
        if a.plan.recipe.tempo.returnToNativeBeats > 0 {
            // The scheduler glides the new outgoing deck back to native tempo for a while.
            let seconds = a.plan.recipe.tempo.returnToNativeBeats * a.framesPerBeat / max(1, host.sampleRate)
            tail = (a.incoming, now + seconds + 0.5)
        }
        currentDeck = a.incoming
        currentItem = a.incomingItem
        wasPlaying = true
        active = nil
        prep = nil
        loaded = nil
        skipRequested = false
        setSummary(nil)
        if oneShot != nil {
            finishOneShot(.completed)
            return
        }
        setNext(queueAccess.nextUnplayed())
        publish(.playing(secondsToMix: nil), now: now)
    }

    /// Lets the return-to-native glide of a streaming deck keep reaching the player after the transition.
    private func forwardTailRate(_ host: AutopilotDeckHost, now: Double) {
        guard let t = tail else { return }
        if now >= t.until { tail = nil; return }
        guard !host.isLocal(t.deck) else { return }   // local decks are driven by the scheduler itself
        if let r = host.transitionSnapshot().requestedIncomingRate, abs(r - host.playbackRate(t.deck)) > 1e-4 {
            host.setRate(t.deck, r)
        }
    }

    // MARK: Cancel / abort

    /// Cancels an armed transition that has not started acting yet; the plan is rebuilt next tick.
    private func cancelArmed(_ a: Active, host: AutopilotDeckHost) {
        host.cancelTransition()
        finalizeCancel(outgoing: a.outgoing, started: false, normalize: false)
        if a.streamStarted {
            host.setPlaying(a.incoming, false)
            resumeOutgoingPausedByUs(a, host: host)
        }
        active = nil
        // A local incoming deck stays loaded (re-plan re-checks its position); a stream that already
        // started playing is reloaded.
        if a.streamStarted { loaded = nil }
        prep = nil
        setSummary(nil)
    }

    private func abortArmed(_ a: Active, host: AutopilotDeckHost, reason: String, now: Double) {
        cancelArmed(a, host: host)
        if oneShot != nil {
            failOneShot(reason)
            return
        }
        recover(reason, now: now, hold: 0.5)
        publish(.recovering(reason: reason), now: now, sticky: false)
    }

    private func abortTransition(_ a: Active, host: AutopilotDeckHost, started: Bool, reason: String, normalize: Bool, now: Double) {
        if started, host.isPlaying(a.incoming) { host.setPlaying(a.incoming, false) }
        resumeOutgoingPausedByUs(a, host: host)
        finalizeCancel(outgoing: a.outgoing, started: started, normalize: normalize)
        active = nil
        prep = nil
        loaded = nil
        holdOffUntil = now + 1.0
        setSummary(nil)
        recover(reason, now: now)
        if oneShot != nil { failOneShot(reason) }
    }

    /// R10: a stalled stream. Keep the outgoing deck playing at unity, drop the stream, retry once then skip.
    private func handleStall(_ a: Active, host: AutopilotDeckHost, now: Double) {
        let snap = host.transitionSnapshot()
        let started = snap.beat >= a.activationBeat
        host.cancelTransition()
        host.setPlaying(a.incoming, false)
        resumeOutgoingPausedByUs(a, host: host)
        finalizeCancel(outgoing: a.outgoing, started: started, normalize: true)
        var reason = "stream stalled: retrying \(a.incomingItem.title)"
        if failedAttempts[a.incomingItem.id, default: 0] >= 1 {
            giveUp(a.incomingItem, on: a.incoming)
            reason = "stream stalled: skipping \(a.incomingItem.title)"
        } else {
            failedAttempts[a.incomingItem.id] = 1
        }
        active = nil
        prep = nil
        loaded = nil
        skipRequested = false
        holdOffUntil = now + 1.5
        setSummary(nil)
        recover(reason, now: now)
        if oneShot != nil { failOneShot("the incoming stream stalled") }
    }

    /// A no-overlap transition paused the outgoing deck when the incoming started. When the transition is torn
    /// down instead of completing, the incoming is stopped and nobody would be left playing (and the outgoing
    /// would look "paused by user" forever), so the outgoing carries on from where we paused it.
    private func resumeOutgoingPausedByUs(_ a: Active, host: AutopilotDeckHost) {
        guard a.outgoingPausedByUs else { return }
        host.setPlaying(a.outgoing, true)
    }

    /// Completes a cancel once the render thread has processed it: adopt the held values,
    /// optionally re-normalise the mixer for the outgoing deck, restore the user's curve.
    private func finalizeCancel(outgoing: DeckID, started: Bool, normalize: Bool, attempt: Int = 0) {
        guard let host else { return }
        if host.transitionSnapshot().isActive, attempt < 40 {
            spawn { me in
                try? await Task.sleep(nanoseconds: 25_000_000)
                me.finalizeCancel(outgoing: outgoing, started: started, normalize: normalize, attempt: attempt + 1)
            }
            return
        }
        if started { host.adoptTransitionFinalState() }
        if normalize { host.prepareForTransition(outgoing: outgoing) }
        host.restoreAfterTransition()
        curvePrepared = false
    }
}
