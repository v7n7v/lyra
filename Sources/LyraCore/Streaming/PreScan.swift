import Foundation

// Silent pre-scan of an upcoming stream (feature/prescan).
//
// A stream has no waveform, beat grid or key until it has been heard. When a streaming song sits loaded on a deck
// that is not on air, the deck's own helper plays it from the start at 2x (pitch preserved, so the spectrum stays
// true) while an engine gate keeps that deck's audio out of master, cue and recording. The tap still feeds the
// learners, which map what they hear by SONG time (the helper's reported currentTime), so 2x lands correctly.
// When the scan ends the helper goes back to 1x, seeks back to where the deck was cued and pauses; the gate lifts
// only once the helper reports that (paused at the cue), and a deck that should play is sent play only after that,
// so its first note is heard and nothing of the scan leaks through.
//
// This file holds the decisions only (pure value types, no I/O, no clocks of their own): `PreScanPolicy` decides
// whether a scan may start or must stop, `PreScanRateCheck` verifies the rate the page really plays at, and
// `PreScanSession` is the state machine that turns helper reports and ticks into commands. The app
// (`StudioViewModel+PreScan.swift`) carries the commands out.

// MARK: - Reasons and outcomes

/// Why a scan stopped before the end of the song.
public enum PreScanAbortReason: String, Sendable, Equatable, CaseIterable {
    case play, seek, cue, load, tempo, fader, crossfader, aiDJTransition
    case settingOff, tapLost, onAir, budget, deckPlaying, otherDeckExclusive
    case stalled, interrupted, rateUnstable, trackChanged, helperRestarted, shutdown
}

public enum PreScanOutcome: Equatable, Sendable {
    case finished
    case aborted(PreScanAbortReason)
}

/// What the app must do for a scan. Applied in order.
public enum PreScanCommand: Equatable, Sendable {
    /// Engine gate for the deck: `true` forces its contribution to master, cue and recording to zero.
    case gate(Bool)
    /// Pin `preservesPitch` on in the helper (frequencies stay true at 2x).
    case pinPitch
    /// Put the deck's key lock back to the user's setting.
    case restorePitch
    case setRate(Double)
    case seek(Double)
    case play
    case pause
    /// Restart the time-based learners (beat tracker, waveform capture) with this ratio of song time to tap time.
    case setTimeScale(Double)
    /// Save what was learned (waveform, grid, key, energy) as a fully played song would be saved.
    case persist
    /// Ask the helper to report its state now (it otherwise reports only when something changed).
    case requestReport
    /// Drop the audio still queued between the tap and the deck (scan audio must not leak when the gate lifts).
    case discardTapBacklog
    /// Restart the beat tracker and the key/energy analyser (an ad played inside the song: what they heard of it
    /// must not shape the grid or the key). The time scale stays.
    case restartAnalysers
}

// MARK: - Start and stop rules

/// The AI DJ's relation to the deck being considered.
public enum PreScanAutopilot: Equatable, Sendable {
    /// The AI DJ is off, or it is not about to mix into this deck.
    case notMixingIntoDeck
    /// The AI DJ will mix into this deck; `secondsToMix` is the planned mix start (nil: not planned yet).
    case mixIn(secondsToMix: Double?)
    /// The AI DJ is loading, armed or transitioning into this deck.
    case busy
}

/// Everything the start and stop rules look at, sampled by the app.
public struct PreScanConditions: Equatable, Sendable {
    public var enabled: Bool
    public var isStreamingDeck: Bool
    public var hasTrack: Bool
    public var durationSeconds: Double
    /// The helper reported this load (with a duration) and the load's cue guard is over.
    public var loadSettled: Bool
    /// The deck plays to the audience (as the UI shows it).
    public var isPlaying: Bool
    public var agentConnected: Bool
    /// The deck's process tap is running (its `mutedWhenTapped` keeps the helper off the device).
    public var tapActive: Bool
    /// Crossfader gain times channel fader, 0...1, for this deck and the other one.
    public var ownGain: Double
    public var otherGain: Double
    public var otherPlaying: Bool
    /// The other deck is playing a song of the same one-stream-per-account service (playing ours would cut it).
    public var otherPlayingSameExclusiveService: Bool
    /// Waveform, grid and key are already known for the song.
    public var learnedInFull: Bool
    /// A scan was already tried for this load.
    public var alreadyAttempted: Bool
    public var autopilot: PreScanAutopilot

    public init(enabled: Bool = true, isStreamingDeck: Bool = true, hasTrack: Bool = true, durationSeconds: Double = 200,
                loadSettled: Bool = true, isPlaying: Bool = false, agentConnected: Bool = true, tapActive: Bool = true,
                ownGain: Double = 0, otherGain: Double = 1, otherPlaying: Bool = true,
                otherPlayingSameExclusiveService: Bool = false, learnedInFull: Bool = false,
                alreadyAttempted: Bool = false, autopilot: PreScanAutopilot = .notMixingIntoDeck) {
        self.enabled = enabled
        self.isStreamingDeck = isStreamingDeck
        self.hasTrack = hasTrack
        self.durationSeconds = durationSeconds
        self.loadSettled = loadSettled
        self.isPlaying = isPlaying
        self.agentConnected = agentConnected
        self.tapActive = tapActive
        self.ownGain = ownGain
        self.otherGain = otherGain
        self.otherPlaying = otherPlaying
        self.otherPlayingSameExclusiveService = otherPlayingSameExclusiveService
        self.learnedInFull = learnedInFull
        self.alreadyAttempted = alreadyAttempted
        self.autopilot = autopilot
    }
}

/// Why a scan does not start (yet).
public enum PreScanBlock: String, Sendable, Equatable {
    case disabled, notStreaming, noTrack, tooShort, loading, playing, noHelper, tapInactive, onAir
    case exclusiveService, learned, attempted, aiDJBusy, notEnoughTime
}

public enum PreScanStart: Equatable, Sendable {
    /// Start now; stop when `budgetSeconds` (wall seconds, nil: unlimited) have passed.
    case start(budgetSeconds: Double?)
    case blocked(PreScanBlock)
}

/// What a process-tap re-attach must do about a pre-scan on the deck (`PreScanPolicy.retapDecision`).
public enum PreScanRetap: Equatable, Sendable {
    /// Nothing audible can leak: re-attach now.
    case proceed
    /// A scan is playing the song: stop it first (`.tapLost`), then ask again.
    case stopScan
    /// The scan is restoring and the helper may still be playing: wait and ask again.
    case wait
}

public enum PreScanPolicy {
    /// Songs shorter than this are not worth a scan.
    public static let minimumDurationSeconds: Double = 20
    /// The scan always ends at least this long before the AI DJ starts its mix into the deck.
    public static let mixStartMarginSeconds: Double = 10
    /// Less wall time than this is not worth starting for.
    public static let minimumBudgetSeconds: Double = 15
    /// A deck whose gain is at most this is silent on the mixer.
    public static let silentGain: Double = 0.08
    /// With the other deck playing, its gain must beat ours by this much for the mixer to "favour" it.
    public static let favourMargin: Double = 0.3
    /// The crossfader / fader moving toward the deck by more than this stops the scan.
    public static let gainRiseAbort: Double = 0.1
    /// Learned-waveform coverage that counts as "heard in full" (silent passages never fill).
    public static let fullCoverage: Double = 0.9
    /// Grid confidence that counts as known (the live grid is stored from 0.75, `AnalysisService`).
    public static let knownGridConfidence: Double = 0.75

    /// True when the deck would be heard if it played: the mixer does not favour the playing other deck.
    /// With nothing else playing the deck is free to scan (the gate keeps it silent either way).
    public static func isOnAir(ownGain: Double, otherGain: Double, otherPlaying: Bool) -> Bool {
        guard otherPlaying else { return false }
        if ownGain <= silentGain { return false }
        return otherGain < ownGain + favourMargin
    }

    /// Wall seconds the scan may run before the AI DJ's mix needs the deck: the planned mix start, minus the
    /// muted run-up a streaming incoming deck gets before its start beat, minus a margin. nil when no mix is planned.
    public static func budget(secondsToMix: Double?, streamLeadSeconds: Double) -> Double? {
        guard let secondsToMix, secondsToMix.isFinite else { return nil }
        return secondsToMix - max(0, streamLeadSeconds) - mixStartMarginSeconds
    }

    /// Wall seconds a whole song takes at `rate`.
    public static func fullScanWallSeconds(duration: Double, rate: Double) -> Double {
        guard duration.isFinite, duration > 0, rate.isFinite, rate > 0 else { return 0 }
        return duration / rate
    }

    public static func startDecision(_ c: PreScanConditions, streamLeadSeconds: Double) -> PreScanStart {
        guard c.enabled else { return .blocked(.disabled) }
        guard c.isStreamingDeck else { return .blocked(.notStreaming) }
        guard c.hasTrack else { return .blocked(.noTrack) }
        guard c.durationSeconds.isFinite, c.durationSeconds >= minimumDurationSeconds else { return .blocked(.tooShort) }
        guard !c.alreadyAttempted else { return .blocked(.attempted) }
        guard !c.learnedInFull else { return .blocked(.learned) }
        guard c.agentConnected else { return .blocked(.noHelper) }
        guard c.loadSettled else { return .blocked(.loading) }
        guard !c.isPlaying else { return .blocked(.playing) }
        guard c.tapActive else { return .blocked(.tapInactive) }
        guard !c.otherPlayingSameExclusiveService else { return .blocked(.exclusiveService) }
        guard !isOnAir(ownGain: c.ownGain, otherGain: c.otherGain, otherPlaying: c.otherPlaying) else { return .blocked(.onAir) }
        switch c.autopilot {
        case .busy:
            return .blocked(.aiDJBusy)
        case .notMixingIntoDeck:
            return .start(budgetSeconds: nil)
        case .mixIn(let seconds):
            guard let budget = budget(secondsToMix: seconds, streamLeadSeconds: streamLeadSeconds) else {
                return .start(budgetSeconds: nil)
            }
            return budget >= minimumBudgetSeconds ? .start(budgetSeconds: budget) : .blocked(.notEnoughTime)
        }
    }

    /// A running scan must stop for this reason (nil: carry on). `ownGainAtStart` is the deck's gain when the scan
    /// began (a crossfader or fader moving toward the deck stops it). The time budget is checked by the session.
    public static func abortReason(_ c: PreScanConditions, ownGainAtStart: Double) -> PreScanAbortReason? {
        if !c.enabled { return .settingOff }
        if !c.hasTrack || !c.isStreamingDeck { return .trackChanged }
        if !c.agentConnected { return .helperRestarted }
        if c.isPlaying { return .deckPlaying }
        if !c.tapActive { return .tapLost }
        if c.otherPlayingSameExclusiveService { return .otherDeckExclusive }
        if c.ownGain > ownGainAtStart + gainRiseAbort { return .crossfader }
        if isOnAir(ownGain: c.ownGain, otherGain: c.otherGain, otherPlaying: c.otherPlaying) { return .onAir }
        if c.autopilot == .busy { return .aiDJTransition }
        return nil
    }

    /// Fraction of the song's columns a stored waveform holds (0 when unknown).
    public static func coverage(of waveform: WaveformData?, duration: Double) -> Double {
        guard let waveform, let level = waveform.levels.first, level.columnCount > 0 else { return 0 }
        let expected = max(level.columnCount, Int((max(duration, waveform.duration) * level.columnsPerSecond).rounded(.up)))
        guard expected > 0 else { return 0 }
        var heard = 0
        let bytes = level.bytes
        let stride = WaveformData.bytesPerColumn
        var o = 0
        while o + stride <= bytes.count {
            for k in 0..<stride where bytes[o + k] != 0 { heard += 1; break }
            o += stride
        }
        return Double(heard) / Double(expected)
    }

    /// Longest a re-tap of a deck waits for its scan to go quiet (the helper paused) before it goes ahead anyway.
    public static let retapMaximumWaitSeconds: Double = 10

    /// What a process-tap re-attach of a deck must do first. Re-attaching stops the old tap before the new one
    /// starts, and in that gap the tap's `mutedWhenTapped` does not hold: the helper's own output reaches the speakers.
    /// So a running scan is stopped first (its restore pauses the helper), and the re-tap waits until the helper
    /// reports it paused (or the scan has ended, or `retapMaximumWaitSeconds` have passed).
    /// - Parameters:
    ///   - phase: the deck's scan phase (nil: no scan).
    ///   - helperPaused: the helper reported itself paused since the scan began restoring.
    public static func retapDecision(phase: PreScanPhase?, helperPaused: Bool, waitedSeconds: Double) -> PreScanRetap {
        guard let phase else { return .proceed }
        switch phase {
        case .ended:
            return .proceed
        case .verifying, .rewinding, .scanning, .holding:
            return .stopScan
        case .restoring:
            if helperPaused { return .proceed }
            return waitedSeconds >= retapMaximumWaitSeconds ? .proceed : .wait
        }
    }

    /// True when the song needs no scan: its waveform was heard (nearly) in full and a grid and key are known.
    public static func isLearnedInFull(waveformCoverage: Double, analysis: TrackAnalysis?) -> Bool {
        guard waveformCoverage >= fullCoverage, let analysis else { return false }
        guard let grid = analysis.grid, grid.bpm > 0, grid.confidence >= knownGridConfidence else { return false }
        return analysis.key != nil
    }
}

// MARK: - Effective rate

/// Verifies the rate the page really plays at: the reported song time must advance about `requested` times as fast
/// as wall time. A jump back (a seek) or a stall restarts the measurement.
public struct PreScanRateCheck: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case measuring
        /// Plays at the requested rate.
        case honoured
        /// The page ignored the rate and plays at about 1x.
        case notHonoured(measured: Double)
        /// Neither: something odd (buffering in bursts, a page that skips).
        case unclear(measured: Double)
    }

    /// Wall seconds of steady advance needed before a verdict.
    public static let windowSeconds: Double = 3
    /// Relative tolerance around the requested rate.
    public static let tolerance: Double = 0.12
    /// Tolerance around 1x for "not honoured".
    public static let unityTolerance: Double = 0.15

    public let requested: Double
    private var first: Sample?
    private var last: Sample?

    private struct Sample: Equatable, Sendable { var wall: Double; var song: Double }

    public init(requested: Double) {
        self.requested = requested
    }

    public mutating func reset() {
        first = nil
        last = nil
    }

    /// Adds a report of song time `song` received at wall time `wall` (only while the page says it plays).
    public mutating func add(wall: Double, song: Double) {
        guard wall.isFinite, song.isFinite else { return }
        if let l = last, song < l.song - 0.25 || wall < l.wall {
            first = nil   // a seek or a clock oddity: start over from here
        }
        if first == nil { first = Sample(wall: wall, song: song) }
        last = Sample(wall: wall, song: song)
    }

    /// Song seconds per wall second over the samples so far (nil before half a second of samples).
    public var measuredRate: Double? {
        guard let first, let last, last.wall - first.wall >= 0.5 else { return nil }
        return (last.song - first.song) / (last.wall - first.wall)
    }

    public var verdict: Verdict {
        guard let first, let last, last.wall - first.wall >= Self.windowSeconds, let measured = measuredRate else {
            return .measuring
        }
        if requested > 0, abs(measured / requested - 1) <= Self.tolerance { return .honoured }
        if abs(measured - 1) <= Self.unityTolerance { return .notHonoured(measured: measured) }
        return .unclear(measured: measured)
    }
}

// MARK: - Session

public enum PreScanPhase: Equatable, Sendable {
    /// Playing from the start at the requested rate; the effective rate is being measured. Nothing is learned.
    case verifying
    /// The rate is known; a seek back to the start was sent and has not landed yet. Nothing is learned.
    case rewinding
    /// Learning: every column and onset maps to song time through the reported currentTime.
    case scanning
    /// Song time stopped (an ad, buffering, the page paused): nothing is learned, the gate stays on.
    case holding
    /// Rate, pitch, position and pause were sent back; the gate lifts once the helper reports them settled.
    case restoring
    case ended(PreScanOutcome)
}

/// Where the deck must be when the gate lifts.
public struct PreScanRestoreTarget: Equatable, Sendable {
    /// Song time the deck must be at (it plays on from there when `playing`).
    public var time: Double
    /// The deck should be playing (the user or the AI DJ pressed play) rather than paused.
    public var playing: Bool
    /// Rate the deck must be back at.
    public var rate: Double
    /// The deck is loading another song: the old media goes away, so a report of the new song (or a pause) settles it.
    public var load: Bool

    public init(time: Double, playing: Bool = false, rate: Double = 1, load: Bool = false) {
        self.time = time
        self.playing = playing
        self.rate = rate
        self.load = load
    }
}

/// The clock the learners map by while a scan learns.
public struct PreScanClock: Equatable, Sendable {
    /// Song time now (the last report moved forward by its age at the effective rate).
    public var songTime: Double
    /// Song seconds per wall second.
    public var rate: Double
    /// The ratio the learners were restarted with (`setTimeScale`): song seconds per second of tap audio.
    public var timeScale: Double
    public var duration: Double

    public init(songTime: Double, rate: Double, timeScale: Double, duration: Double) {
        self.songTime = songTime
        self.rate = rate
        self.timeScale = timeScale
        self.duration = duration
    }
}

/// One scan of one song on one deck. Feed it the helper's reports (`report`) and a regular `tick`, and apply the
/// commands each call returns in order. All times are seconds: `now` is any monotonic wall clock.
public struct PreScanSession: Equatable, Sendable {
    public static let requestedRate: Double = 2
    /// The scan counts as finished this close to the end of the song.
    public static let endMarginSeconds: Double = 1
    /// A report within this of the target counts as there.
    public static let settleTolerance: Double = 1
    /// The gate never lifts sooner than this after the restore was sent: a report already on its way from before the
    /// helper handled the restore can't lift it (the helper's own report after a pause comes ~80 ms later and wins).
    /// The tap ring's older audio is dropped as the gate lifts (`discardTapBacklog`), so no longer hold is needed.
    public static let restoreMinimumSeconds: Double = 0.12
    /// Playing with song time not moving for this long means an ad or buffering.
    public static let stallSeconds: Double = 1.2
    /// Learning resumes after a hold at least this long (an ad rather than a buffering hiccup), or after the song
    /// jumped back by itself: the beat tracker and key/energy analyser start over (`restartAnalysers`).
    public static let analyserRestartHoldSeconds: Double = 3
    /// A hold (ad, stall) longer than this gives up.
    public static let maximumHoldSeconds: Double = 90
    /// Paused by the page for this long: ask it to play once.
    public static let replaySeconds: Double = 2
    /// Paused by the page for this long: give up.
    public static let pausedGiveUpSeconds: Double = 12
    /// Verifying without a clear rate for this long gives up.
    public static let verifyGiveUpSeconds: Double = 12
    /// A rewind that has not landed after this long is sent again, and after twice this the scan gives up.
    public static let rewindRetrySeconds: Double = 5
    /// Restoring unsettled this long: send the restore again (and then every this long).
    public static let restoreRetrySeconds: Double = 6
    /// How often the pause is sent again while another song (YouTube autoplay) keeps playing during a restore.
    public static let otherSongPauseRetrySeconds: Double = 0.3
    /// Hard cap on a restore: after this long any paused report lifts the gate, off target or at another rate (a
    /// paused page is silent), so a page that seeks imprecisely can't keep the deck gated.
    public static let restoreHardCapSeconds: Double = 8
    /// A report older than this is not extrapolated.
    public static let maximumExtrapolationSeconds: Double = 1.5

    public let trackID: String
    public private(set) var phase: PreScanPhase = .verifying
    /// Where the deck goes back to: where it was cued when the scan began, or where the AI DJ re-cued it since
    /// (`retarget`).
    public private(set) var restoreTime: Double
    /// The deck's own rate before the scan (it goes back to it).
    public let baseRate: Double
    /// Song time the scan learns from.
    public let scanStart: Double
    public private(set) var duration: Double
    /// Song seconds per wall second while learning (the requested rate once verified, or 1x).
    public private(set) var effectiveRate: Double = PreScanSession.requestedRate
    /// The furthest song time learned.
    public private(set) var learnedUpTo: Double = 0
    /// Something was learned (a partial scan is kept).
    public private(set) var learnedSomething = false
    public private(set) var target: PreScanRestoreTarget?
    /// The learning clock at the moment the scan stopped learning (for the final save).
    public private(set) var endClock: PreScanClock?
    /// Wall seconds left when the scan started (nil: unlimited); counted down by `tick`.
    public private(set) var budgetDeadline: Double?

    private var rateCheck = PreScanRateCheck(requested: PreScanSession.requestedRate)
    private var lastSong: Double?
    private var lastWall: Double?
    private var lastPlaying = false
    private var lastRate: Double = 1
    private var lastTrackMatches = true
    private var lastAdvanceWall: Double = 0
    private var phaseEnteredWall: Double = 0
    private var holdStartedWall: Double?
    private var holdResumeSong: Double = 0
    /// The hold began with the song jumping back by itself (an ad from 0:00 on another service).
    private var holdFromJump = false
    private var pausedSinceWall: Double?
    private var replaySent = false
    private var rewindFrom: Double = 0
    private var rewindRetried = false
    /// When the restore target last changed (reports from before then are stale).
    private var targetSetWall: Double = 0
    private var lastRetryWall: Double = 0
    private var pendingOutcome: PreScanOutcome = .finished
    private var timeScale: Double = 1

    public init(trackID: String, duration: Double, restoreTime: Double, baseRate: Double, scanStart: Double = 0) {
        self.trackID = trackID
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.restoreTime = restoreTime.isFinite ? max(0, restoreTime) : 0
        self.baseRate = baseRate.isFinite && baseRate > 0 ? baseRate : 1
        self.scanStart = scanStart.isFinite ? max(0, scanStart) : 0
    }

    // MARK: Read-outs

    /// The scan still owns the deck (the gate is on).
    public var isActive: Bool {
        if case .ended = phase { return false }
        return true
    }

    /// Restoring, and the helper has reported itself paused since the restore was sent (it is silent).
    public var restoreReportedPaused: Bool {
        guard phase == .restoring, let wall = lastWall, wall > targetSetWall else { return false }
        return !lastPlaying
    }

    /// The scan is playing the song (not yet restoring).
    public var isRunning: Bool {
        switch phase {
        case .verifying, .rewinding, .scanning, .holding: return true
        case .restoring, .ended: return false
        }
    }

    /// 0...1 of the song learned (for "SCANNING 43%").
    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, (learnedUpTo - scanStart) / max(1, duration - scanStart)))
    }

    /// The clock the learners map by, or nil when nothing must be learned now.
    public func learningClock(now: Double) -> PreScanClock? {
        guard phase == .scanning, let song = lastSong, let wall = lastWall else { return nil }
        let age = now - wall
        guard age.isFinite, age >= 0, age <= Self.maximumExtrapolationSeconds else { return nil }
        let extrapolated = lastPlaying ? song + age * effectiveRate : song
        return PreScanClock(songTime: min(extrapolated, max(duration, song)), rate: effectiveRate,
                            timeScale: timeScale, duration: duration)
    }

    // MARK: Events

    /// Starts the scan. `budgetSeconds` is the wall time it may run (nil: unlimited).
    public mutating func start(now: Double, budgetSeconds: Double? = nil) -> [PreScanCommand] {
        phase = .verifying
        phaseEnteredWall = now
        lastAdvanceWall = now
        budgetDeadline = budgetSeconds.map { now + $0 }
        rateCheck = PreScanRateCheck(requested: Self.requestedRate)
        // The gate goes on before anything plays; the seek back to the start comes before play.
        return [.gate(true), .pinPitch, .setRate(Self.requestedRate), .seek(scanStart), .play]
    }

    /// A playback report from the helper. `trackMatches` is false when the report is of another song than the one
    /// scanned (or, while restoring for a load, still of the scanned song).
    public mutating func report(now: Double, songTime: Double, isPlaying: Bool, reportedRate: Double,
                                duration reportedDuration: Double, trackMatches: Bool = true) -> [PreScanCommand] {
        guard songTime.isFinite else { return [] }
        if reportedDuration.isFinite, reportedDuration > 0 { duration = reportedDuration }
        let previousSong = lastSong
        lastSong = songTime
        lastWall = now
        lastPlaying = isPlaying
        lastRate = reportedRate.isFinite ? reportedRate : lastRate
        lastTrackMatches = trackMatches
        if isPlaying { pausedSinceWall = nil } else if pausedSinceWall == nil { pausedSinceWall = now }
        let advanced = previousSong.map { songTime > $0 + 0.01 } ?? false

        switch phase {
        case .verifying:
            guard trackMatches else { return abort(.trackChanged, now: now) }
            if isPlaying {
                if advanced { lastAdvanceWall = now }
                if now - lastAdvanceWall >= Self.stallSeconds { rateCheck.reset() }   // a stall (or an ad) is no rate
                rateCheck.add(wall: now, song: songTime)
            } else {
                rateCheck.reset()
            }
            switch rateCheck.verdict {
            case .measuring, .unclear:
                return []
            case .honoured:
                return beginRewind(now: now, rate: Self.requestedRate, from: songTime)
            case .notHonoured:
                return beginRewind(now: now, rate: 1, from: songTime)
            }

        case .rewinding:
            guard trackMatches else { return abort(.trackChanged, now: now) }
            // Landed: song time jumped back near the scan start.
            if songTime < rewindFrom - 0.5 || rewindFrom <= scanStart + 1, songTime <= scanStart + 3 {
                enter(.scanning, now: now)
                lastAdvanceWall = now
                learnedUpTo = max(learnedUpTo, songTime)
                learnedSomething = true   // from here the learners place what they hear: always save on the way out
            }
            return []

        case .scanning:
            guard trackMatches else { return abort(.trackChanged, now: now) }
            if duration > 0, songTime >= duration - Self.endMarginSeconds || (!isPlaying && songTime >= duration - 2.5) {
                learnedUpTo = max(learnedUpTo, min(songTime, duration))
                learnedSomething = true
                return finish(now: now)
            }
            guard isPlaying else { return startHold(now: now, resumeAt: songTime) }
            if let previousSong, songTime < previousSong - 1.5 {
                // Song time went back on its own: an ad (or the page restarted). Wait until the song is back.
                let commands = startHold(now: now, resumeAt: max(learnedUpTo, previousSong))
                holdFromJump = true
                return commands
            }
            if advanced {
                lastAdvanceWall = now
                learnedUpTo = max(learnedUpTo, songTime)
                learnedSomething = true
            } else if now - lastAdvanceWall >= Self.stallSeconds {
                return startHold(now: now, resumeAt: songTime)
            }
            return []

        case .holding:
            guard trackMatches else { return abort(.trackChanged, now: now) }
            if isPlaying, advanced, songTime >= holdResumeSong - 0.5 {
                let heldFor = holdStartedWall.map { now - $0 } ?? 0
                let restart = holdFromJump || heldFor >= Self.analyserRestartHoldSeconds
                enter(.scanning, now: now)
                holdStartedWall = nil
                holdFromJump = false
                replaySent = false
                lastAdvanceWall = now
                return restart ? [.restartAnalysers] : []
            }
            return []

        case .restoring:
            return checkSettled(now: now)

        case .ended:
            return []
        }
    }

    /// Regular tick (the app calls it every frame or so). `budgetSeconds`, when given, replaces the budget with a
    /// fresh figure (the AI DJ's plan moved); nil keeps the one from `start`.
    public mutating func tick(now: Double, budgetSeconds: Double? = nil) -> [PreScanCommand] {
        if let budgetSeconds { budgetDeadline = now + budgetSeconds }
        if isRunning, let deadline = budgetDeadline, now >= deadline {
            return abort(.budget, now: now)
        }
        switch phase {
        case .verifying:
            if now - phaseEnteredWall >= Self.verifyGiveUpSeconds { return abort(.rateUnstable, now: now) }
            return replayIfPaused(now: now)
        case .rewinding:
            let waited = now - phaseEnteredWall
            if waited >= 2 * Self.rewindRetrySeconds { return abort(.stalled, now: now) }
            if waited >= Self.rewindRetrySeconds, !rewindRetried {
                rewindRetried = true
                return [.seek(scanStart), .play]
            }
            return []
        case .scanning:
            if lastPlaying, now - lastAdvanceWall >= Self.stallSeconds + 0.5 {
                return startHold(now: now, resumeAt: lastSong ?? learnedUpTo)
            }
            return []
        case .holding:
            if let since = holdStartedWall, now - since >= Self.maximumHoldSeconds { return abort(.stalled, now: now) }
            if let paused = pausedSinceWall, now - paused >= Self.pausedGiveUpSeconds { return abort(.interrupted, now: now) }
            return replayIfPaused(now: now)
        case .restoring:
            return checkSettled(now: now)
        case .ended:
            return []
        }
    }

    /// Stops the scan. With nothing given the deck goes back to where it was cued, paused, at its own rate. A user
    /// action passes what it is about to do: `time` (a seek or a hot cue), `playing` (play pressed), `rate` (a tempo
    /// change), `load` (another song). While already restoring, only the values given change the target (a seek then
    /// moves where the deck goes; play keeps it playing), and only a new position is sent again.
    public mutating func abort(_ reason: PreScanAbortReason, now: Double, time: Double? = nil, playing: Bool? = nil,
                               rate: Double? = nil, load: Bool = false) -> [PreScanCommand] {
        switch phase {
        case .ended:
            return []
        case .restoring:
            guard let old = target else { return [] }
            var t = old
            var commands: [PreScanCommand] = []
            if let time, abs(time - t.time) > 0.001 {
                t.time = time
                if !t.load { commands.append(.seek(time)) }
            }
            if let playing { t.playing = playing }
            if let rate, abs(rate - t.rate) > 1e-6 {
                t.rate = rate
                if !t.load { commands.append(.setRate(rate)) }
            }
            if load { t.load = true }
            if t != old {
                target = t
                // Only a new place, rate or load makes the reports so far stale. A change to `playing` alone
                // (the user's Play, the AI DJ's setPlaying) keeps waiting on the same restore, so it never voids the
                // report the restore is about to settle on (the helper only reports on change).
                let placeChanged = t.time != old.time || t.rate != old.rate || t.load != old.load
                if placeChanged {
                    targetSetWall = now
                    lastRetryWall = now
                }
                if !commands.isEmpty { commands.append(.requestReport) }
            }
            return commands
        default:
            let t = PreScanRestoreTarget(time: time ?? restoreTime, playing: playing ?? false,
                                         rate: rate ?? baseRate, load: load)
            return end(.aborted(reason), target: t, now: now)
        }
    }

    /// The AI DJ re-cued the deck (its plan moved where the song enters) while the scan owns it. Not a user action:
    /// the scan carries on and only the place it goes back to changes. While already restoring, the helper is sent
    /// there at once.
    public mutating func retarget(time: Double, now: Double) -> [PreScanCommand] {
        guard time.isFinite else { return [] }
        let t = max(0, time)
        switch phase {
        case .ended:
            return []
        case .restoring:
            guard var target, !target.load, abs(target.time - t) > 0.001 else { return [] }
            target.time = t
            self.target = target
            targetSetWall = now
            lastRetryWall = now
            return [.seek(t), .requestReport]
        case .verifying, .rewinding, .scanning, .holding:
            restoreTime = t
            return []
        }
    }

    // MARK: Internals

    private mutating func enter(_ next: PreScanPhase, now: Double) {
        phase = next
        phaseEnteredWall = now
    }

    private mutating func beginRewind(now: Double, rate: Double, from song: Double) -> [PreScanCommand] {
        effectiveRate = rate
        timeScale = rate
        rewindFrom = song
        rewindRetried = false
        enter(.rewinding, now: now)
        var commands: [PreScanCommand] = []
        if rate != Self.requestedRate { commands.append(.setRate(rate)) }
        // The learners restart at the verified ratio; what was heard while measuring is dropped with the restart.
        commands.append(.setTimeScale(rate))
        commands.append(.seek(scanStart))
        return commands
    }

    private mutating func startHold(now: Double, resumeAt song: Double) -> [PreScanCommand] {
        if phase != .holding {
            enter(.holding, now: now)
            holdStartedWall = now
            holdResumeSong = song
            holdFromJump = false
            replaySent = false
        }
        return []
    }

    private mutating func replayIfPaused(now: Double) -> [PreScanCommand] {
        guard let paused = pausedSinceWall, !replaySent, now - paused >= Self.replaySeconds else {
            if phase == .verifying, let paused = pausedSinceWall, now - paused >= Self.pausedGiveUpSeconds {
                return abort(.interrupted, now: now)
            }
            return []
        }
        replaySent = true
        return [.play]
    }

    private mutating func finish(now: Double) -> [PreScanCommand] {
        end(.finished, target: PreScanRestoreTarget(time: restoreTime, playing: false, rate: baseRate), now: now)
    }

    private mutating func end(_ outcome: PreScanOutcome, target t: PreScanRestoreTarget, now: Double) -> [PreScanCommand] {
        endClock = learningClock(now: now)
        if endClock == nil, phase == .holding, let song = lastSong {
            endClock = PreScanClock(songTime: song, rate: effectiveRate, timeScale: timeScale, duration: duration)
        }
        pendingOutcome = outcome
        target = t
        targetSetWall = now
        lastRetryWall = now
        enter(.restoring, now: now)
        var commands: [PreScanCommand] = []
        // Save first, while the learners still hold what they heard (the time-scale reset below clears them).
        if learnedSomething { commands.append(.persist) }
        // Always paused first, also when the deck is to play: play is sent only once the helper is back at the cue
        // and the gate is off, so the first note is heard and never cut by the gate (`checkSettled`).
        commands.append(.pause)
        commands.append(.setRate(t.rate))
        commands.append(.restorePitch)
        if !t.load { commands.append(.seek(t.time)) }
        commands.append(.setTimeScale(1))
        timeScale = 1
        commands.append(.requestReport)
        return commands
    }

    private mutating func checkSettled(now: Double) -> [PreScanCommand] {
        guard phase == .restoring, let t = target else { return [] }
        let waited = now - targetSetWall
        // Only a report that arrived after the target was set says anything about it.
        let fresh = lastWall.map { $0 > targetSetWall } ?? false
        var lift: [PreScanCommand]?
        if waited >= Self.restoreMinimumSeconds {
            if t.load {
                // The old media is replaced by the load: a report of the new song, a paused page, or 3 s.
                if (fresh && (!lastTrackMatches || !lastPlaying)) || waited >= 3 { lift = [] }
            } else if fresh, !lastTrackMatches {
                // The page moved on to another song by itself (YouTube's autoplay at the song's end): there is
                // nothing of ours left to put back. Pause it, and lift only once a report says it is paused, so the
                // other song is never heard in the gap before the pause lands.
                if !lastPlaying {
                    lift = []
                } else if now - lastRetryWall >= Self.otherSongPauseRetrySeconds {
                    lastRetryWall = now
                    return [.pause, .requestReport]
                }
            } else if fresh, let song = lastSong {
                let rateOK = abs(lastRate - t.rate) <= 0.02
                let atCue = !lastPlaying && abs(song - t.time) <= Self.settleTolerance
                // Hard cap: a paused page is silent, so after a while any paused report lifts the gate.
                let capped = !lastPlaying && waited >= Self.restoreHardCapSeconds
                if (rateOK && atCue) || capped { lift = [] }
            }
        }
        if var commands = lift {
            phase = .ended(pendingOutcome)
            endClock = nil
            // The helper is paused here: what still sits between the tap and the deck is scan audio.
            commands += [.discardTapBacklog, .gate(false)]
            if t.playing, t.load || lastTrackMatches { commands.append(.play) }
            return commands
        }
        if !t.load, now - lastRetryWall >= Self.restoreRetrySeconds {
            // Sent again. The helper is never asked to play before the gate lifts, so this never moves a deck the
            // audience hears.
            lastRetryWall = now
            return [.pause, .setRate(t.rate), .seek(t.time), .requestReport]
        }
        return []
    }

    /// Ends the session at once (the helper restarted, the deck turned local, the app quits): the new state has no
    /// scanned media, so the gate lifts now. The learners go back to 1x first (the next song on the deck must not be
    /// analysed at the scan's time scale).
    public mutating func endImmediately(_ reason: PreScanAbortReason) -> [PreScanCommand] {
        guard isActive else { return [] }
        phase = .ended(.aborted(reason))
        endClock = nil
        var commands: [PreScanCommand] = []
        if timeScale != 1 {
            commands.append(.setTimeScale(1))
            timeScale = 1
        }
        commands += [.discardTapBacklog, .gate(false)]
        return commands
    }
}
