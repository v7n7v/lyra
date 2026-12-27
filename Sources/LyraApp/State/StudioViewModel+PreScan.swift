import Foundation
import QuartzCore
import LyraCore
import LyraDSP

// Silent pre-scan (feature/prescan). A streaming song loaded on a deck that is not on air is played once by that
// deck's own helper at 2x (pitch preserved) into the learners only: the engine gate (`DualDeckAudioEngine
// .setPreScanGate`) keeps the deck at zero on master, cue, recording and cast the whole time, and the process tap's
// `mutedWhenTapped` keeps the helper's own output off the device (a scan never starts, and stops at once, without a
// running tap). The decisions live in LyraCore (`PreScanPolicy`, `PreScanSession`); this file samples the app's
// state for them and carries out their commands.
//
// What the user sees: the deck stays cued where it was (its playhead and transport state are not touched by the
// scan's reports), the status chip reads "SCANNING 43%", and the waveform lane fills ahead of the playhead through
// the ordinary learned-waveform path. Any action on the deck stops the scan first (`preScanInterrupt`).

/// Per-deck bookkeeping of the pre-scan (the sessions themselves are pure values from LyraCore).
@MainActor
public final class PreScanCoordinator {
    var sessions: [DeckID: PreScanSession] = [:]
    /// The scans tried for each deck's load. Any touch of the deck ends a scan, so an unfinished one is tried again.
    var tries: [DeckID: (generation: Int, count: Int, endedAt: Double)] = [:]
    static let maximumTries = 3
    static let retrySeconds = 10.0

    /// No scan may start for this load now: enough were tried, or the last one ended a moment ago.
    func isTried(_ deck: DeckID, generation: Int, now: Double) -> Bool {
        guard let last = tries[deck], last.generation == generation else { return false }
        return last.count >= Self.maximumTries || now - last.endedAt < Self.retrySeconds
    }

    /// There is nothing left to find out about this load.
    func close(_ deck: DeckID, generation: Int) { tries[deck] = (generation, Self.maximumTries, 0) }
    /// When each deck's current load generation was first seen.
    var loadSeen: [DeckID: (generation: Int, at: Double)] = [:]
    /// The deck's mixer gain when its scan began (moving the crossfader or fader toward it stops the scan).
    var ownGainAtStart: [DeckID: Double] = [:]
    /// The id the helper reports for the scanned song (raw service id, no key prefix).
    var expectedReportID: [DeckID: String] = [:]
    var lastStartCheck: [DeckID: Double] = [:]
    /// The scan's song clock at the moment it stopped learning, used by the final save.
    var persistClock: [DeckID: PreScanClock] = [:]
    /// The time scale last sent to each deck's learners (absent: 1). Whatever way a scan ends, it goes back to 1.
    var appliedTimeScale: [DeckID: Double] = [:]

    public init() {}
}

extension StudioViewModel {
    /// Seconds between checks whether an idle deck may start a scan.
    static let preScanCheckInterval: Double = 0.5
    /// A load must be this old (the helper's cue guard after a paused load lasts 4 to 4.5 s).
    static let preScanLoadSettleSeconds: Double = 5

    // MARK: Read-outs

    /// The clock the waveform learner maps by while a scan learns (nil otherwise).
    func preScanLearningClock(_ deck: DeckID) -> PreScanClock? {
        preScan.sessions[deck]?.learningClock(now: CACurrentMediaTime())
    }

    /// True while a scan owns the deck (its gate is on).
    func preScanOwnsDeck(_ deck: DeckID) -> Bool {
        preScan.sessions[deck]?.isActive == true
    }

    /// The song clock the analysis providers (live grid, key/energy trust) must use for the deck: the scan's clock
    /// while it learns or is being saved; `owned` is true whenever a scan owns the deck, in which case a nil clock
    /// means "nothing may be placed now" (the beat tracker hears audio at an unverified rate).
    func preScanAnalysisClock(_ deck: DeckID) -> (clock: PreScanClock?, owned: Bool) {
        if let saved = preScan.persistClock[deck] { return (saved, true) }
        guard let session = preScan.sessions[deck], session.isActive else { return (nil, false) }
        return (session.learningClock(now: CACurrentMediaTime()), true)
    }

    /// "SCANNING 43%" for the deck's status chip, or nil when no scan runs.
    public func preScanStatusText(_ deck: DeckID) -> String? {
        preScanProgress[deck].map { "SCANNING \($0)%" }
    }

    // MARK: Tick

    /// Called on every telemetry frame: runs the sessions, and every half second checks whether an idle deck may
    /// start one.
    /// How long before its mix the AI DJ loads the next stream while the pre-scan is on: enough for a 2x scan of a
    /// song up to about 7 minutes (budget = this minus the stream run-up and the 10 s margin).
    static let preScanStreamPrerollSeconds: Double = 240

    func preScanTick() {
        let now = CACurrentMediaTime()
        // The AI DJ loads upcoming streams early while the pre-scan is on, so the scan has time to finish. A song that
        // is read ahead without a deck needs no such start.
        let readsAhead = autopilot.nextItem.map { $0.source.service == .youtubeMusic && streamScan.covers($0.trackID) } ?? false
        let wantedPreroll: Double? = settings.scanUpcomingStreams && !readsAhead ? Self.preScanStreamPrerollSeconds : nil
        if autopilot.streamScanPrerollSeconds != wantedPreroll { autopilot.streamScanPrerollSeconds = wantedPreroll }
        for deck in DeckID.allCases {
            noteLoadGeneration(deck, now: now)
            if var session = preScan.sessions[deck] {
                var commands: [PreScanCommand] = []
                if session.isRunning {
                    let conditions = preScanConditions(deck, computeLearned: false)
                    if let reason = PreScanPolicy.abortReason(conditions, ownGainAtStart: preScan.ownGainAtStart[deck] ?? 0) {
                        commands += session.abort(reason, now: now)
                    }
                }
                if session.isActive, deckState(deck).isLocalMode {
                    // A local file replaced the stream: the deck no longer reads the tap, the gate has nothing to hold.
                    commands += session.endImmediately(.load)
                }
                commands += session.tick(now: now, budgetSeconds: session.isRunning ? preScanBudget(deck) : nil)
                preScan.sessions[deck] = session
                apply(commands, session: session, deck: deck)
                finishIfEnded(deck)
            } else if now - (preScan.lastStartCheck[deck] ?? 0) >= Self.preScanCheckInterval {
                preScan.lastStartCheck[deck] = now
                startPreScanIfAllowed(deck, now: now)
            }
        }
    }

    private func noteLoadGeneration(_ deck: DeckID, now: Double) {
        let generation = deckLoadGeneration[deck] ?? 0
        if preScan.loadSeen[deck]?.generation != generation {
            preScan.loadSeen[deck] = (generation, now)
        }
    }

    private func startPreScanIfAllowed(_ deck: DeckID, now: Double) {
        let lead = autopilot.streamLeadSeconds
        var conditions = preScanConditions(deck, computeLearned: false)
        guard case .start = PreScanPolicy.startDecision(conditions, streamLeadSeconds: lead) else { return }
        // Only now read what is known about the song (it scans the stored waveform).
        guard let learned = preScanLearnedInFull(deck) else { return }   // the stored waveform is still being read
        conditions.learnedInFull = learned
        let generation = deckLoadGeneration[deck] ?? 0
        guard case .start(let budget) = PreScanPolicy.startDecision(conditions, streamLeadSeconds: lead) else {
            if learned { preScan.close(deck, generation: generation) }
            return
        }
        guard let track = deckState(deck).track, let reportID = Self.reportID(of: track) else { return }

        let tried = preScan.tries[deck].map { $0.generation == generation ? $0.count : 0 } ?? 0
        preScan.tries[deck] = (generation, tried + 1, now)
        preScan.ownGainAtStart[deck] = conditions.ownGain
        preScan.expectedReportID[deck] = reportID
        let restoreTime = telemetry.playhead(for: deck).currentTime
        var session = PreScanSession(trackID: track.id, duration: conditions.durationSeconds,
                                     restoreTime: restoreTime, baseRate: basePlaybackRate[deck] ?? 1)
        let commands = session.start(now: now, budgetSeconds: budget)
        preScan.sessions[deck] = session
        apply(commands, session: session, deck: deck)
        publishPreScanProgress(deck)
        statusMessage = "Deck \(deck.rawValue): scanning \(track.title) silently"
    }

    /// The AI DJ's lead time for the deck (wall seconds the scan may still run), or nil when no mix is planned.
    private func preScanBudget(_ deck: DeckID) -> Double? {
        guard case .mixIn(let seconds) = preScanAutopilotState(deck) else { return nil }
        return PreScanPolicy.budget(secondsToMix: seconds, streamLeadSeconds: autopilot.streamLeadSeconds)
    }

    // MARK: Helper reports

    /// A playback report for `deck` while a scan owns it. Returns true when the report was used by the scan and must
    /// not touch the deck (its transport and playhead stay where the user cued them). The report that settles the
    /// end of a scan returns false, so the deck takes it as its new state.
    func preScanHandlesReport(deck: DeckID, isPlaying: Bool, currentTime: Double, duration: Double,
                              playbackRate: Double, title: String, videoID: String?) -> Bool {
        guard var session = preScan.sessions[deck], session.isActive else { return false }
        let now = CACurrentMediaTime()
        let expected = preScan.expectedReportID[deck]
        let sameTitle = !title.isEmpty && title == deckState(deck).track?.title
        let matches = videoID == nil || videoID?.isEmpty == true || videoID == expected || sameTitle
        let commands = session.report(now: now, songTime: currentTime, isPlaying: isPlaying, reportedRate: playbackRate,
                                      duration: duration, trackMatches: matches)
        preScan.sessions[deck] = session
        if let videoID, !videoID.isEmpty { agentReportedVideoID[deck] = videoID }
        if duration > 0, abs(deckState(deck).duration - duration) > 0.5, session.isRunning {
            telemetry.updatePlayhead(deck: deck, currentTime: telemetry.playhead(for: deck).currentTime, duration: duration)
            modifyDeck(deck) { $0.duration = duration }
        }
        apply(commands, session: session, deck: deck)
        if !session.isActive {
            finishIfEnded(deck)
            return false   // the settled report becomes the deck's state
        }
        publishPreScanProgress(deck)
        return true
    }

    // MARK: Interruptions

    /// Stops the deck's scan before a user (or AI DJ) action on it. Pass what the action is about to do: `time` for
    /// a seek or a hot cue, `playing` for play, `rate` for a tempo change, `load` for another song. The deck goes
    /// back to its cue point (or `time`) at its own rate, paused, first, so play never starts from the scan position;
    /// the gate stays on until the helper reports that position.
    /// - Returns: true when the scan still owns the deck afterwards. It then sends play itself once the gate is off
    ///   (when `playing` asked for it), so the caller must not send play to the helper. False when no scan owns it.
    @discardableResult
    func preScanInterrupt(_ deck: DeckID, _ reason: PreScanAbortReason, time: Double? = nil, playing: Bool? = nil,
                          rate: Double? = nil, load: Bool = false) -> Bool {
        guard var session = preScan.sessions[deck], session.isActive else { return false }
        let commands = session.abort(reason, now: CACurrentMediaTime(), time: time, playing: playing, rate: rate, load: load)
        preScan.sessions[deck] = session
        apply(commands, session: session, deck: deck)
        finishIfEnded(deck)
        if preScanProgress[deck] != nil { preScanProgress[deck] = nil }
        return preScanOwnsDeck(deck)
    }

    /// The AI DJ re-cued the deck while a scan owns it: the scan carries on and goes back to `time` when it ends
    /// (an AI DJ re-cue is not a user seek and must not cost the scan one of its tries). Returns false when no scan owns
    /// the deck (the caller seeks normally).
    func preScanRetarget(_ deck: DeckID, time: Double) -> Bool {
        guard var session = preScan.sessions[deck], session.isActive else { return false }
        let commands = session.retarget(time: time, now: CACurrentMediaTime())
        preScan.sessions[deck] = session
        apply(commands, session: session, deck: deck)
        return true
    }

    /// Called before the deck's process tap is re-attached (relock, the tap watchdog, a changed audio process).
    /// Re-attaching stops the old tap before the new one starts, and in that gap the helper is heard on the
    /// speakers: a running scan is stopped first and the re-tap waits for the helper to report itself paused
    /// (`PreScanPolicy.retapDecision`).
    func preScanQuietBeforeRetap(_ deck: DeckID) async {
        let started = CACurrentMediaTime()
        while !Task.isCancelled {
            let session = preScan.sessions[deck]
            let decision = PreScanPolicy.retapDecision(phase: session?.phase,
                                                       helperPaused: session?.restoreReportedPaused ?? false,
                                                       waitedSeconds: CACurrentMediaTime() - started)
            switch decision {
            case .proceed:
                return
            case .stopScan:
                preScanInterrupt(deck, .tapLost)
            case .wait:
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    /// The deck's helper restarted: the new helper has no media, so the scan ends and the gate lifts now.
    func preScanHelperRestarted(_ deck: DeckID) {
        guard var session = preScan.sessions[deck] else { return }
        let commands = session.endImmediately(.helperRestarted)
        preScan.sessions[deck] = session
        apply(commands, session: session, deck: deck)
        finishIfEnded(deck)
    }

    /// The app quits: stop any scan (the helpers are terminated right after).
    func preScanShutdown() {
        for deck in DeckID.allCases where preScan.sessions[deck]?.isActive == true {
            server(for: deck)?.send(.pause)
            preScanHelperRestarted(deck)
        }
    }

    /// The mixer moved: a scan stops at once when the deck's crossfader or fader moves toward it, or its headphone
    /// cue goes on (the tick would catch the gain change too, a frame later).
    func preScanMixerChanged() {
        for deck in DeckID.allCases where preScan.sessions[deck]?.isRunning == true {
            let conditions = preScanConditions(deck, computeLearned: false)
            if liveDeckChannelParams(deck).cueEnabled {
                preScanInterrupt(deck, .fader)
            } else if let reason = PreScanPolicy.abortReason(conditions, ownGainAtStart: preScan.ownGainAtStart[deck] ?? 0) {
                preScanInterrupt(deck, reason)
            }
        }
    }

    // MARK: Commands

    private func apply(_ commands: [PreScanCommand], session: PreScanSession, deck: DeckID) {
        for command in commands {
            switch command {
            case .gate(let on):
                engine.setPreScanGate(deck, silenced: on)
            case .pinPitch:
                server(for: deck)?.send(.setKeyLock(true))
            case .restorePitch:
                // The user's key lock, or the helper default (pitch preserved) when it was never set.
                server(for: deck)?.send(.setKeyLock(keyLockWasSet ? keyLockEnabled : true))
            case .setRate(let rate):
                server(for: deck)?.send(.setPlaybackRate(rate))
            case .seek(let seconds):
                server(for: deck)?.send(.seek(seconds: seconds))
            case .play:
                if !session.isActive {
                    // The restore settled and the deck is to play (play was pressed during the scan): the gate is off
                    // and the helper sits paused at the cue, so its first note is heard. Its next reports may still say
                    // paused; the grace keeps the deck's play state.
                    transportGraceUntil[deck] = Date().addingTimeInterval(0.45)
                    modifyDeck(deck) { $0.isPlaying = true }
                }
                server(for: deck)?.send(.play)
            case .pause:
                server(for: deck)?.send(.pause)
            case .setTimeScale(let scale):
                applyLiveTimeScale(scale, deck: deck)
            case .persist:
                preScan.persistClock[deck] = session.endClock
                persistPreScan(deck)
                preScan.persistClock[deck] = nil
            case .requestReport:
                server(for: deck)?.send(.requestState)
            case .discardTapBacklog:
                engine.discardTapBacklog(deck)
            case .restartAnalysers:
                engine.restartLiveBeatAndKeyEnergy(for: deck)
            }
        }
    }

    private func applyLiveTimeScale(_ scale: Double, deck: DeckID) {
        engine.setLiveAnalysisTimeScale(scale, for: deck)
        preScan.appliedTimeScale[deck] = scale == 1 ? nil : scale
        waveforms.columnCursors[deck] = nil
        waveforms.lastDrainAt[deck] = nil
    }

    /// Saves what the scan learned exactly as a played song is saved: the full-resolution waveform to the learned
    /// store with its 360-slice summary in the library, and the grid, key and energy through the analysis service
    /// (stored in `CueStore` once confident). The AI DJ re-reads the song's advice when a grid was newly learned.
    private func persistPreScan(_ deck: DeckID) {
        guard let track = deckState(deck).track else { return }
        let hadGrid = (cueStore.analysis(for: track.id)?.grid?.bpm ?? 0) > 0
        if let current = waveforms.learner(for: deck).current, waveforms.learner(for: deck).activeTrackID == track.id {
            modifyDeck(deck) { $0.waveform = current }
        }
        persistLearnedWaveformIfNeeded(for: deck)
        if let item = equivalentQueueItem(for: track) {
            _ = analysisService.liveAnalysis(for: item, on: deck)
        }
        refreshDeckAnalysis(deck)
        let hasGrid = (cueStore.analysis(for: track.id)?.grid?.bpm ?? 0) > 0
        if hasGrid, !hadGrid, autopilotIsEnabled {
            aiDJSession.analysisDidImprove(trackID: track.id)
        }
    }

    private func finishIfEnded(_ deck: DeckID) {
        guard let session = preScan.sessions[deck], !session.isActive else { return }
        preScan.sessions[deck] = nil
        preScan.ownGainAtStart[deck] = nil
        preScan.expectedReportID[deck] = nil
        preScan.persistClock[deck] = nil
        // Belt and braces: a finished session always leaves the learners at 1x and the gate off, whatever way it ended
        // (the next song on this deck must never be analysed at the scan's time scale).
        if preScan.appliedTimeScale[deck] != nil { applyLiveTimeScale(1, deck: deck) }
        if engine.isPreScanGated(deck) {
            engine.discardTapBacklog(deck)
            engine.setPreScanGate(deck, silenced: false)
        }
        // The reports the scan swallowed never reached the deck: ask for a fresh one (the helper re-sends its state).
        server(for: deck)?.send(.requestState)
        if preScanProgress[deck] != nil { preScanProgress[deck] = nil }
        if case .ended(let outcome) = session.phase {
            preScan.tries[deck]?.endedAt = CACurrentMediaTime()
            switch outcome {
            case .finished:
                preScan.close(deck, generation: deckLoadGeneration[deck] ?? 0)
                statusMessage = "Deck \(deck.rawValue): scan finished, waveform and beat grid ready"
            case .aborted(let reason) where reason == .budget:
                statusMessage = "Deck \(deck.rawValue): scan stopped before the mix (partial)"
            case .aborted:
                break
            }
        }
    }

    private func publishPreScanProgress(_ deck: DeckID) {
        guard let session = preScan.sessions[deck], session.isRunning else {
            if preScanProgress[deck] != nil { preScanProgress[deck] = nil }
            return
        }
        let percent = Int((session.progress * 100).rounded(.down))
        if preScanProgress[deck] != percent { preScanProgress[deck] = percent }
    }

    // MARK: Conditions

    private func preScanConditions(_ deck: DeckID, computeLearned: Bool) -> PreScanConditions {
        let state = deckState(deck)
        let other: DeckID = deck == .a ? .b : .a
        let master = liveMasterParams
        let (gainA, gainB) = CrossfaderMath.gains(position: master.crossfader, curve: master.crossfaderCurve)
        let ownGain = Double(deck == .a ? gainA : gainB) * Double(liveDeckChannelParams(deck).channelFader)
        let otherGain = Double(deck == .a ? gainB : gainA) * Double(liveDeckChannelParams(other).channelFader)
        let service = state.track?.source.streamingService
        let otherPlaying = isPlaying(other)
        let otherService = deckState(other).isLocalMode ? nil : deckState(other).track?.source.streamingService
        let exclusive = otherPlaying && service != nil && otherService == service && service?.exclusiveStreaming == true
        let reportedDuration = telemetry.playhead(for: deck).duration
        let duration = reportedDuration > 0 ? reportedDuration : state.duration
        let generation = deckLoadGeneration[deck] ?? 0
        let loadAge = preScan.loadSeen[deck].map { CACurrentMediaTime() - $0.at } ?? 0
        let reportID = state.track.flatMap(Self.reportID(of:))
        let reported = reportID != nil && agentReportedVideoID[deck] == reportID
        return PreScanConditions(
            // YouTube Music songs are read ahead by the silent player (StudioViewModel+StreamScan.swift) while it can run.
            enabled: settings.scanUpcomingStreams
                && !(service == .youtubeMusic && streamScan.covers(state.track?.id ?? "")),
            isStreamingDeck: !state.isLocalMode && service != nil,
            hasTrack: state.track != nil,
            durationSeconds: duration,
            loadSettled: reported && duration > 0 && loadAge >= Self.preScanLoadSettleSeconds,
            isPlaying: state.isPlaying,
            agentConnected: state.isAgentConnected && server(for: deck) != nil,
            tapActive: engine.isTapActive(for: deck) && state.isTapActive,
            ownGain: ownGain,
            otherGain: otherGain,
            otherPlaying: otherPlaying,
            otherPlayingSameExclusiveService: exclusive,
            learnedInFull: computeLearned ? (preScanLearnedInFull(deck) ?? true) : false,
            alreadyAttempted: preScan.isTried(deck, generation: generation, now: CACurrentMediaTime()),
            autopilot: preScanAutopilotState(deck))
    }

    /// Whether the song on the deck is already known in full (nil while its stored waveform is still being read).
    private func preScanLearnedInFull(_ deck: DeckID) -> Bool? {
        guard let track = deckState(deck).track else { return nil }
        let learner = waveforms.learner(for: deck)
        let duration = max(telemetry.playhead(for: deck).duration, deckState(deck).duration)
        let coverage: Double
        if learner.activeTrackID == track.id {
            coverage = learner.coverage
        } else if let early = waveforms.preloaded[deck], early.trackID == track.id {
            coverage = PreScanPolicy.coverage(of: early.waveform, duration: duration)
        } else if waveforms.preloadFinished[deck] == track.id {
            coverage = 0
        } else if waveforms.preloadTasks[deck] != nil {
            return nil
        } else {
            coverage = 0
        }
        return PreScanPolicy.isLearnedInFull(waveformCoverage: coverage, analysis: cueStore.analysis(for: track.id))
    }

    /// The AI DJ's relation to `deck`: the idle deck it will mix into next, busy loading or transitioning into it,
    /// or nothing to do with it.
    private func preScanAutopilotState(_ deck: DeckID) -> PreScanAutopilot {
        let other: DeckID = deck == .a ? .b : .a
        if let mixNow = autopilot.mixNowPhase {
            switch mixNow {
            case .preparing, .armed, .transitioning, .recovering: return .busy
            case .playing(let seconds): return .mixIn(secondsToMix: seconds)
            case .off, .waitingForTracks: break
            }
        }
        guard autopilotIsEnabled, isPlaying(other) else { return .notMixingIntoDeck }
        switch autopilot.phase {
        case .playing(let seconds): return .mixIn(secondsToMix: seconds)
        case .preparing, .armed, .transitioning, .recovering: return .busy
        case .off, .waitingForTracks: return .notMixingIntoDeck
        }
    }

    /// The id the helper reports for `track` (its service's own id, without the library key prefix).
    static func reportID(of track: TrackMetadata) -> String? {
        switch track.source {
        case .youtubeMusic(let videoID, _): return videoID.isEmpty ? nil : videoID
        case .stream(_, let trackID, _): return trackID.isEmpty ? nil : trackID
        case .empty, .localFile: return nil
        }
    }
}
