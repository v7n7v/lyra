import Combine
import Foundation
import QuartzCore
import LyraCore
import LyraDSP

// Phase B / B4: the app side of the autopilot. `StudioViewModel` is the `AutopilotDeckHost`
// the `AutopilotController` drives: it maps the host protocol onto the real decks, the
// engine's transition scheduler and the live beat trackers, and owns the small amount of
// app state the autopilot controls and deck badges need.

/// Development override for the autopilot readout and deck badges (`LYRA_AUTOPILOT_PREVIEW`),
/// so layouts can be checked without a running autopilot. Always nil in normal use.
public struct AutopilotReadoutPreview: Equatable {
    public var enabled: Bool
    public var phase: AutopilotPhase
    public var summary: String?
    /// Deck that should show the NEXT badge.
    public var nextDeck: DeckID?

    public init(enabled: Bool, phase: AutopilotPhase, summary: String?, nextDeck: DeckID?) {
        self.enabled = enabled
        self.phase = phase
        self.summary = summary
        self.nextDeck = nextDeck
    }
}

// MARK: - Wiring and controls

extension StudioViewModel {
    /// Connects the controller to the decks and the analysis service. Called once from `start()`.
    func configureAutopilot() {
        let controller = autopilot
        controller.host = self
        controller.streamLoadTimeoutSeconds = WaitingAdvert.patienceSeconds(isOnSong: true) + 5   // a load ends by itself before that
        controller.analysis = silenceTrimProvider
        // The output device was reset (e.g. a monitor waking): the engine restarted itself, and anything
        // the autopilot scheduled on the paused engine clock has to be planned again.
        engine.onAudioClockInterrupted = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.autopilot.audioClockInterrupted()
                self.statusMessage = "Audio output was interrupted and has been restarted"
            }
        }
        // While a silent pre-scan owns a deck, its song clock stands in for the deck's position and rate (the deck
        // itself stays cued); when the scan is not learning (rate not verified yet, an ad, restoring) nothing is
        // placed (nil), so a grid is never built from audio at an unknown rate.
        analysisService.trackPositionProvider = { [weak self] deck in
            guard let self else { return nil }
            return MainActor.assumeIsolated {
                let scan = self.preScanAnalysisClock(deck)
                if scan.owned { return scan.clock?.songTime }
                return self.isLoaded(deck) ? self.playerPosition(deck).current : nil
            }
        }
        // Live grids must be divided by the deck's current rate to land on the track timeline.
        analysisService.trackRateProvider = { [weak self] deck in
            guard let self else { return nil }
            return MainActor.assumeIsolated {
                let scan = self.preScanAnalysisClock(deck)
                if scan.owned { return scan.clock?.rate }
                return self.isLoaded(deck) ? self.playbackRate(deck) : nil
            }
        }

        // Views observe these mirrors instead of the controller: its phase changes at 10 Hz,
        // while these change only when autopilot is toggled or the next track changes.
        controller.$phase
            .map { $0 != .off }
            .removeDuplicates()
            .sink { [weak self] enabled in
                MainActor.assumeIsolated { self?.autopilotIsEnabled = enabled }
            }
            .store(in: &autopilotCancellables)
        controller.$nextItem
            .map { $0?.trackID }
            .removeDuplicates()
            .sink { [weak self] trackID in
                MainActor.assumeIsolated { self?.autopilotNextTrackID = trackID }
            }
            .store(in: &autopilotCancellables)

        // The AI DJ and the Autopilot are one switch (overhaul E1): turning the Autopilot on by any route starts the
        // AI DJ session (My queue), turning it off ends the session; "When the queue ends" follows the settings.
        controller.$phase
            .map { $0 != .off }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                MainActor.assumeIsolated { self?.autopilotEnabledChanged(enabled) }
            }
            .store(in: &autopilotCancellables)
        $settings
            .map(\.autopilot.continueWhenQueueEnds)
            .removeDuplicates()
            .sink { [weak self] keepGoing in
                MainActor.assumeIsolated { self?.pushQueueEndBehaviorToSession(keepGoing) }
            }
            .store(in: &autopilotCancellables)

        // Key/BPM badges: pick up analyses that finish (or live grids that improve) in the background (every 2 s).
        // The same 2 Hz loop drives the queue refill, the dead-air guard and the live-loudness trim (M5/M6):
        // they only read published snapshots, so none of it touches the audio thread.
        analysisRefreshTask?.cancel()
        analysisRefreshTask = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                tick += 1
                if tick % 4 == 0 {
                    self.refreshDeckAnalysis(.a)
                    self.refreshDeckAnalysis(.b)
                }
                self.runQueueAutomationTick()
            }
        }

        #if DEBUG || LYRA_DEV_HOOKS
        installAutopilotPreviewIfRequested()
        #endif
    }

    #if DEBUG || LYRA_DEV_HOOKS
    /// LYRA_AUTOPILOT_PREVIEW=1 fills the readout, NEXT badge and key/BPM badges with sample
    /// values so the layout can be inspected in snapshots.
    private func installAutopilotPreviewIfRequested() {
        guard ProcessInfo.processInfo.environment["LYRA_AUTOPILOT_PREVIEW"] != nil else { return }
        let sample: [DeckID: TrackAnalysis] = [
            .a: TrackAnalysis(source: .offline, durationSeconds: 210,
                              grid: BeatGrid(bpm: 123.8, firstBeatSeconds: 0.2, confidence: 0.92),
                              key: MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.8)),
            .b: TrackAnalysis(source: .offline, durationSeconds: 205,
                              grid: BeatGrid(bpm: 125.0, firstBeatSeconds: 0.1, confidence: 0.9),
                              key: MusicalKey(pitchClass: 4, isMinor: true, confidence: 0.7))
        ]
        autopilotReadoutPreview = AutopilotReadoutPreview(
            enabled: true,
            phase: .transitioning(beat: 12, lengthBeats: 32),
            summary: "32-beat EQ blend · 8A → 9A · 124 → 126 BPM",
            nextDeck: .b
        )
        deckAnalysis = sample
    }
    #endif

    /// Turns the mixing engine on or off (the AI DJ key goes through `toggleAIDJ`).
    public func toggleAutopilot() { toggleAutopilot(ignoringLoadedTracks: false) }

    func toggleAutopilot(ignoringLoadedTracks: Bool) {
        let controller = autopilot
        if controller.isEnabled {
            controller.stop()
            statusMessage = "AI DJ off"
            reportTutorial(.autopilotStopped)
        } else {
            controller.host = self
            controller.analysis = silenceTrimProvider
            controller.start(ignoringLoadedTracks: ignoringLoadedTracks)
            statusMessage = "AI DJ on"
            reportTutorial(.autopilotStarted)
        }
    }

    /// The Skip key: starts the next transition as soon as it is musically possible.
    public func skipAutopilot() {
        guard autopilot.isEnabled else { return }
        autopilot.skipToNext()
    }

    /// Changes autopilot options and persists them with the studio settings.
    public func updateAutopilotSettings(_ mutate: (inout AutopilotSettings) -> Void) {
        var updated = autopilot.settings
        mutate(&updated)
        guard updated != autopilot.settings else { return }
        tutorialNoteAutopilotSettings(from: autopilot.settings, to: updated)
        autopilot.settings = updated
        updateSettings { $0.autopilot = updated }
    }

    /// Queues the track currently loaded on `deck` (no-op when empty or a duplicate of the last item).
    public func addDeckTrackToQueue(_ deck: DeckID) {
        guard let track = deckState(deck).track, let item = equivalentQueueItem(for: track) else { return }
        guard !queue.items.contains(where: { $0.id == item.id }) else { return }
        queue.append([item])
        statusMessage = "Up next: \(item.title)"
        reportTutorial(.queued)
    }
}

// MARK: - Silence trim (M6)

/// The analysis provider the autopilot reads. It is the analysis service, except that with "Skip silence" off
/// the audible range is hidden, so `MixPointFinder` plans on the full file length as before.
@MainActor
final class SilenceTrimAnalysisProvider: AutopilotAnalysisProviding {
    private let base: AutopilotAnalysisProviding
    private let skipSilence: () -> Bool

    init(base: AutopilotAnalysisProviding, skipSilence: @escaping () -> Bool) {
        self.base = base
        self.skipSilence = skipSilence
    }

    func cachedAnalysis(for item: QueueItem) -> TrackAnalysis? { trimmed(base.cachedAnalysis(for: item)) }
    func analyze(_ item: QueueItem) async -> TrackAnalysis? { trimmed(await base.analyze(item)) }
    func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? {
        trimmed(base.liveAnalysis(for: item, on: deck))
    }

    private func trimmed(_ analysis: TrackAnalysis?) -> TrackAnalysis? {
        guard var analysis, analysis.loudness != nil, !skipSilence() else { return analysis }
        analysis.loudness?.audibleStartSeconds = nil
        analysis.loudness?.audibleEndSeconds = nil
        return analysis
    }
}

extension StudioViewModel {
    /// The provider handed to the autopilot controller (created once).
    var silenceTrimProvider: AutopilotAnalysisProviding {
        let state = queueAutomation
        if let existing = state.silenceTrimProvider { return existing }
        let provider = SilenceTrimAnalysisProvider(base: analysisService) { [weak self] in
            self?.autopilot.settings.skipSilence ?? true
        }
        state.silenceTrimProvider = provider
        return provider
    }

    /// Dead-air guard: while Autopilot is playing a track and no transition is running, and the on-air deck has
    /// been silent (below -50 dBFS) for 3 s near the end of the track, skip to the next one instead of waiting
    /// out the silence. Reads the deck's existing meter snapshot; one skip per track.
    ///
    /// It also acts while the next track is loading or armed: near the end of a stream that is where Autopilot
    /// usually is (the stream preroll starts well before the mix), and the skip then pulls the armed mix in.
    /// While armed the incoming deck may already be running muted, so the on-air deck is the outgoing one.
    func deadAirTick() {
        let state = queueAutomation
        let playing = DeckID.allCases.filter { isPlaying($0) }
        // Nothing queued means skipToNext would do nothing: stay unarmed so the guard is not consumed and no
        // false "Skipped silence" status replaces the refill's "The queue has ended" notice.
        var onAir: DeckID?
        switch autopilot.phase {
        case .playing, .preparing:
            onAir = playing.count == 1 ? playing.first : nil
        case .armed:
            if playing.count == 1 {
                onAir = playing.first
            } else if playing.count == 2 {
                onAir = autopilotOutgoingDeck   // the incoming deck is pre-rolling, muted
            }
        default:
            onAir = nil
        }
        let eligible = autopilotIsEnabled && autopilot.settings.skipSilence && !queue.upcoming.isEmpty
        guard eligible, let deck = onAir, let track = deckState(deck).track else {
            state.deadAir.restartTimer()   // not applicable right now
            return
        }
        let meter = telemetry.meter(for: deck)
        let level = DeadAirGuard.dBFS(linear: max(meter.peakLeft, meter.peakRight))
        let (current, duration) = position(deck)
        let key = "\(deckLoadGeneration[deck] ?? 0)|\(track.id)"
        if state.deadAir.update(trackKey: key, now: CACurrentMediaTime(), levelDBFS: level,
                                position: current, duration: duration, eligible: true) {
            let title = track.title.isEmpty ? "the track" : track.title
            skipAutopilot()
            statusMessage = "Skipped silence at the end of \(title)"
        }
    }
}

// MARK: - Deck analysis (badges, background analysis)

extension StudioViewModel {
    /// The queue item equivalent to a loaded track: the queue's own item when present (so
    /// `markPlayed` hits the right row), otherwise a synthesized one keyed by the same track ID.
    func equivalentQueueItem(for track: TrackMetadata) -> QueueItem? {
        let source: QueueSource
        switch track.source {
        case .localFile(let path):
            source = .local(path: path)
        case .youtubeMusic(let videoID, _):
            guard !videoID.isEmpty else { return nil }
            source = .youtube(videoID: videoID)
        case .stream(let service, let trackID, _):
            source = .streaming(service, trackID: trackID)
        case .empty:
            return nil
        }
        let matches = queue.items.filter { $0.trackID == source.trackID }
        if let item = matches.first(where: { !queue.playedIDs.contains($0.id) }) ?? matches.first {
            return item
        }
        return QueueItem(
            source: source,
            title: track.title,
            artist: track.artist,
            durationSeconds: track.duration > 0 ? track.duration : nil,
            artworkURL: track.artworkURL
        )
    }

    /// Re-reads the best known analysis for the track on `deck` and publishes it only when a
    /// badge would visibly change, so the 2 s refresh never causes redraws on its own.
    func refreshDeckAnalysis(_ deck: DeckID) {
        if autopilotReadoutPreview != nil { return }
        var found: TrackAnalysis?
        if let track = deckState(deck).track, let item = equivalentQueueItem(for: track) {
            found = isLocal(deck)
                ? analysisService.cachedAnalysis(for: item)
                : analysisService.liveAnalysis(for: item, on: deck)
        }
        // The deck readout's tempo when the track has no file analysis (streams): published only when it
        // moves by more than 0.05 BPM, so the refresh still never redraws on its own.
        // Analyses come back corrected (x2 / /2, or the exact override); the readout corrects for itself, so
        // the raw tempo is stored. With an override the raw tempo can't be recovered: keep the last one.
        let state = deckState(deck)
        if state.bpmOverride == nil {
            let corrected = found?.grid.flatMap { $0.bpm > 0 ? $0.bpm : nil }
            let tracked = corrected.map { $0 / max(0.25, state.tempoMultiplier) }
            let shown = state.trackedBPM
            if (tracked == nil) != (shown == nil) || abs((tracked ?? 0) - (shown ?? 0)) > 0.05 {
                modifyDeck(deck) { $0.trackedBPM = tracked }
            }
        }
        guard Self.badgeSignature(found) != Self.badgeSignature(deckAnalysis[deck]) else { return }
        deckAnalysis[deck] = found
    }

    private static func badgeSignature(_ analysis: TrackAnalysis?) -> String {
        guard let analysis else { return "-" }
        let bpm = analysis.grid.map { String(format: "%.1f/%d", $0.bpm, $0.confidence >= BeatGrid.minimumConfidenceForBeatmatch ? 1 : 0) } ?? "nogrid"
        let key = analysis.key.map { "\($0.camelot)/\($0.confidence >= 0.5 ? 1 : 0)" } ?? "nokey"
        return "\(bpm)|\(key)"
    }

    /// Analyzes a freshly loaded local file in the background (decode and analyzers run off the
    /// main thread inside `AnalysisService`), then refreshes the badges.
    func startBackgroundAnalysis(deck: DeckID, track: TrackMetadata) {
        guard let item = equivalentQueueItem(for: track), item.source.isLocal else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.analysisService.analyze(item)
            self.refreshDeckAnalysis(deck)
        }
    }
}

// MARK: - AutopilotDeckHost

extension StudioViewModel: AutopilotDeckHost {
    private func otherDeckOf(_ deck: DeckID) -> DeckID { deck == .a ? .b : .a }

    public func isLoaded(_ deck: DeckID) -> Bool {
        let state = deckState(deck)
        guard let track = state.track, track.source != .empty else { return false }
        return state.isLocalMode ? engine.localPlayer(for: deck).isLoaded : true
    }

    public func isPlaying(_ deck: DeckID) -> Bool {
        // Local decks: read the player directly (the UI copy lags by up to a telemetry frame).
        if deckState(deck).isLocalMode { return engine.localPlayer(for: deck).isPlaying }
        return deckState(deck).isPlaying
    }

    public func isLocal(_ deck: DeckID) -> Bool {
        deckState(deck).isLocalMode
    }

    public func loadedItem(_ deck: DeckID) -> QueueItem? {
        guard let track = deckState(deck).track, track.source != .empty else {
            autopilotHostItems[deck] = nil
            return nil
        }
        if let cached = autopilotHostItems[deck], cached.trackID == track.id { return cached }
        let item = equivalentQueueItem(for: track)
        autopilotHostItems[deck] = item
        return item
    }

    /// Where the deck's song is as its audio reaches the mixer now. That is not what a web player's clock says: on
    /// Bluetooth headphones the mixer is a quarter of a second ahead of it (`captureLatencySeconds`).
    public func position(_ deck: DeckID) -> (current: Double, duration: Double) {
        var at = playerPosition(deck)
        guard !deckState(deck).isLocalMode, deckState(deck).isPlaying else { return at }
        at.current = max(0, at.current - engine.captureLatencySeconds(for: deck) * playbackRate(deck))
        if at.duration > 0 { at.current = min(at.current, at.duration) }
        return at
    }

    /// Where the deck's player says it is.
    func playerPosition(_ deck: DeckID) -> (current: Double, duration: Double) {
        if deckState(deck).isLocalMode {
            let player = engine.localPlayer(for: deck)
            return (player.currentTime, player.duration)
        }
        let live = telemetry.playhead(for: deck)
        var current = live.currentTime
        // The agent reports a few times a second; extrapolate between reports so arming math
        // (which converts seconds to engine frames) is not off by a whole report interval.
        if deckState(deck).isPlaying, let stamp = agentPlayheadStamp[deck] {
            let elapsed = CACurrentMediaTime() - stamp.at
            if elapsed > 0, elapsed < 1.5 { current = stamp.time + elapsed * stamp.rate }
        }
        let duration = live.duration > 0 ? live.duration : deckState(deck).duration
        return (current, duration)
    }

    public func playbackRate(_ deck: DeckID) -> Double {
        if deckState(deck).isLocalMode { return engine.localPlayer(for: deck).playbackRate }
        return telemetry.playbackRate(for: deck)
    }

    public func load(_ item: QueueItem, on deck: DeckID, startAt seconds: Double, autoPlay: Bool) async -> Bool {
        let ok: Bool
        switch item.source {
        case .local(let path):
            ok = await loadLocalForAutopilot(item, path: path, deck: deck, startAt: seconds, autoPlay: autoPlay)
        case .youtube(let videoID):
            ok = await loadYouTubeForAutopilot(item, videoID: videoID, deck: deck, startAt: seconds, autoPlay: autoPlay)
        case .stream(let service, let trackID):
            ok = await loadStreamForAutopilot(item, service: service, trackID: trackID, deck: deck, startAt: seconds, autoPlay: autoPlay)
        }
        if ok { autopilotHostItems[deck] = item }
        return ok
    }

    private func loadLocalForAutopilot(_ item: QueueItem, path: String, deck: DeckID, startAt: Double, autoPlay: Bool) async -> Bool {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: path) else {
            statusMessage = "The AI DJ can't open \(url.lastPathComponent)"
            return false
        }
        // resetDeckForLocalLoad also pauses a stream left on this deck, so it can't keep playing behind the local track.
        resetDeckForLocalLoad(deck)
        updateDeckParams(deck) { $0.trimDB = 0 }
        let generation = deckLoadGeneration[deck] ?? 0

        // The decode takes a while: it runs off the main thread so the UI and telemetry stay live, and a decode
        // superseded by another load is dropped without touching the deck.
        switch await decodeAndPublishLocal(deck: deck, url: url, generation: generation,
                                           autoPlay: autoPlay, startAt: startAt) {
        case .loaded:
            return true
        case .superseded:
            return false
        case .failed(let error):
            statusMessage = "The AI DJ could not load \(url.lastPathComponent): \(error.localizedDescription)"
            return false
        }
    }

    private func loadYouTubeForAutopilot(_ item: QueueItem, videoID: String, deck: DeckID, startAt: Double, autoPlay: Bool) async -> Bool {
        guard Self.isValidYouTubeVideoID(videoID) else {
            statusMessage = "The AI DJ skipped \(item.title): its link does not work"
            return false
        }
        updateDeckParams(deck) { $0.trimDB = 0 }
        keepingWaitingPlace(deck, of: item.trackID) {
            loadYouTubeTrack(
                deck: deck,
                videoID: videoID,
                title: item.title,
                artist: item.artist,
                artworkURL: item.artworkURL ?? "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg",
                autoPlay: autoPlay,
                startAt: startAt
            )
        }
        let generation = deckLoadGeneration[deck] ?? 0

        // Wait until the agent reports this video with a known duration: a cold agent first has to load YouTube Music,
        // and without Premium the song stands behind an advert, which the deck lets run out in silence. A site that can't be
        // reached is tried again all the time: a short gap in the connection costs no song.
        let began = CACurrentMediaTime()
        while CACurrentMediaTime() - began < WaitingAdvert.patienceSeconds(
            isOnSong: deckAdapterStatus[deck]?.isTriedAgain ?? (agentReportedVideoID[deck] == videoID)) {
            guard deckLoadGeneration[deck] == generation else { return false }
            if agentReportedVideoID[deck] == videoID, telemetry.playhead(for: deck).duration > 0 { return true }
            if deckAdapterStatus[deck]?.isOnlyThisSong == true || hasToGoOn(without: item, on: deck, waited: CACurrentMediaTime() - began) { break }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
        }
        statusMessage = autopilotLoadFailure(item, deck: deck)
        return false
    }

    /// A site out of reach is tried again and again, but not until the music has stopped: a song from somewhere else in Up
    /// next has to come on while the one on the other deck still plays. Without such a song there is nothing to go on to.
    private func hasToGoOn(without item: QueueItem, on deck: DeckID, waited: Double) -> Bool {
        guard deckAdapterStatus[deck]?.isTriedAgain == true,
              queue.upcoming.contains(where: { $0.source.service != item.source.service }) else { return false }
        let other: DeckID = deck == .a ? .b : .a
        guard isPlaying(other) else { return waited > 15 }
        let at = position(other)
        return at.duration > 0 && (at.duration - at.current) / max(0.1, playbackRate(other)) < 40
    }

    /// Why a song did not come on: what its deck says, if it says anything.
    private func autopilotLoadFailure(_ item: QueueItem, deck: DeckID) -> String {
        deckAdapterStatus[deck].map { "\(item.title): \($0.text)" } ?? "\(item.title) did not load in time on deck \(deck.rawValue)"
    }

    /// Phase D: loads a track of a non-YouTube streaming service (Apple Music, Spotify, ...) on `deck`,
    /// mirroring `loadYouTubeForAutopilot`: `loadStreamTrack` drives the helper, then we wait until the
    /// helper reports THIS track (its service track ID, without the CueStore key prefix) with a known duration.
    ///
    /// The wait is 15 s when the deck's helper is already on this service (a track change inside the page),
    /// and 25 s when it has to navigate first: the previous track was on another service, was a local file
    /// (the helper's page is then unknown), or nothing was loaded (a cold helper loads the web player).
    private func loadStreamForAutopilot(_ item: QueueItem, service: StreamingService, trackID: String,
                                        deck: DeckID, startAt: Double, autoPlay: Bool) async -> Bool {
        guard service.isValidTrackID(trackID) else {
            statusMessage = "The AI DJ skipped \(item.title): its link does not work"
            return false
        }
        // Decide the patience before the load replaces the deck's track.
        let previous = deckState(deck)
        let sameServiceAsBefore = !previous.isLocalMode && previous.track?.source.streamingService == service
        let waitSeconds: Double = sameServiceAsBefore ? 15 : 25

        updateDeckParams(deck) { $0.trimDB = 0 }
        keepingWaitingPlace(deck, of: item.trackID) {
            loadStreamTrack(
                deck: deck,
                service: service,
                trackID: trackID,
                title: item.title,
                artist: item.artist,
                artworkURL: item.artworkURL,
                autoPlay: autoPlay,
                startAt: startAt
            )
        }
        // Never accept the previous track's report: the new one must arrive after this load started.
        agentReportedVideoID[deck] = nil
        let generation = deckLoadGeneration[deck] ?? 0

        let began = CACurrentMediaTime()
        while CACurrentMediaTime() - began < (deckAdapterStatus[deck]?.isTriedAgain == true
                                                  ? WaitingAdvert.patienceSeconds(isOnSong: true) : waitSeconds) {
            guard deckLoadGeneration[deck] == generation else { return false }   // superseded by another load
            if agentReportedVideoID[deck] == trackID, telemetry.playhead(for: deck).duration > 0 { return true }
            if hasToGoOn(without: item, on: deck, waited: CACurrentMediaTime() - began) { break }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
        }
        statusMessage = autopilotLoadFailure(item, deck: deck)
        return false
    }

    public func setPlaying(_ deck: DeckID, _ playing: Bool) {
        guard deckState(deck).track != nil else { return }
        let scanOwnsDeck = preScanInterrupt(deck, .aiDJTransition, playing: playing)
        if deckState(deck).isLocalMode {
            let player = engine.localPlayer(for: deck)
            player.isPlaying = playing
            modifyDeck(deck) { $0.isPlaying = player.isPlaying }
        } else {
            transportGraceUntil[deck] = Date().addingTimeInterval(0.45)
            modifyDeck(deck) { $0.isPlaying = playing }
            // A scan still restoring the deck sends play itself once the helper is back at the cue and the gate is off.
            if !(scanOwnsDeck && playing) { server(for: deck)?.send(playing ? .play : .pause) }
            if !playing { persistLearnedWaveformIfNeeded(for: deck) }
        }
        if playing {
            waitingPlaces[deck] = nil
            updateCastMetadataIfActive(for: deck)
        }
    }

    // `seek(_:to:)` is the existing transport method; it already satisfies the host requirement.

    /// The AI DJ re-cues its prepared idle deck. While a silent pre-scan owns the deck this is not a user seek: the
    /// scan carries on and only the place it goes back to moves (the deck's displayed cue moves at once).
    public func recue(_ deck: DeckID, to seconds: Double) {
        let clamped = max(0, seconds)
        guard preScanRetarget(deck, time: clamped) else {
            seek(deck, to: clamped)
            return
        }
        telemetry.updatePlayhead(deck: deck, currentTime: clamped, duration: deckState(deck).duration)
        lastPublishedPlayheadAt[deck] = Date()
        agentPlayheadStamp[deck] = nil
        modifyDeck(deck) { $0.currentTime = clamped }
    }

    /// While a silent pre-scan owns the deck its live grid comes from audio heard at 2x and is still being learned:
    /// the AI DJ plans on the stored analysis until the scan has saved what it learned.
    public func analysisIsProvisional(_ deck: DeckID) -> Bool {
        preScanOwnsDeck(deck)
    }

    public func setRate(_ deck: DeckID, _ rate: Double) {
        // Phase locking calls this every tick: skip no-ops so streams are not flooded with IPC.
        guard abs(telemetry.playbackRate(for: deck) - rate) >= 0.0002 else { return }
        setPlaybackRateLive(deck, rate: rate, isFinal: true)
    }

    public func setTrim(_ deck: DeckID, dB: Float) {
        let clamped = min(12, max(-12, dB))
        updateDeckParams(deck) { $0.trimDB = clamped }
    }

    /// Plan decisions 2 and 5: both decks start from the state the planner assumes (outgoing at
    /// unity, incoming muted with neutral EQ/filter/FX), the crossfader sits fully on the outgoing
    /// side, and its curve is `.sharpCut` for the duration of the transition.
    public func prepareForTransition(outgoing: DeckID) {
        let incoming = otherDeckOf(outgoing)
        preScanInterrupt(incoming, .aiDJTransition)
        cancelManualPerformances()
        autopilotOutgoingDeck = outgoing

        updateDeckParams(outgoing) { params in
            Self.normalize(&params)
            params.channelFader = 1
        }
        updateDeckParams(incoming) { params in
            Self.normalize(&params)
            params.channelFader = 0
        }
        if autopilotSavedCurve == nil { autopilotSavedCurve = liveMasterParams.crossfaderCurve }
        updateMasterParams { master in
            master.crossfader = outgoing == .a ? -1 : 1
            master.crossfaderCurve = .sharpCut
        }
    }

    private static func normalize(_ params: inout DeckChannelParams) {
        params.eqLow = 1
        params.eqMid = 1
        params.eqHigh = 1
        params.killLow = false
        params.killMid = false
        params.killHigh = false
        params.filter = 0
        params.fxEnabled = false
        params.fxWet = 0
    }

    /// The crossfader curve the user chose. While a transition runs the live curve is temporarily
    /// `.sharpCut` (the recipe's faders do the blending), so the curve key shows the saved choice instead.
    public var userCrossfaderCurve: CrossfaderCurve { autopilotSavedCurve ?? masterParams.crossfaderCurve }

    /// Sets the user's curve. During a transition it replaces the curve restored afterwards and leaves
    /// the transition's own curve alone.
    public func setUserCrossfaderCurve(_ curve: CrossfaderCurve) {
        if autopilotSavedCurve != nil {
            objectWillChange.send()
            autopilotSavedCurve = curve
        } else {
            updateMasterParams { $0.crossfaderCurve = curve }
        }
        reportTutorial(.curveChanged)
    }

    public func restoreAfterTransition() {
        guard let curve = autopilotSavedCurve else { return }
        autopilotSavedCurve = nil
        updateMasterParams { $0.crossfaderCurve = curve }
    }

    public var engineFrame: UInt64 { engine.engineFrame }

    public var sampleRate: Double { engine.localPlayer(for: .a).targetSampleRate }

    public func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64, framesPerBeat: Double) -> Bool {
        preScanInterrupt(otherDeckOf(outgoing), .aiDJTransition)
        let started = engine.startTransition(recipe, outgoing: outgoing, startFrame: startFrame, framesPerBeat: framesPerBeat)
        if started {
            autopilotOutgoingDeck = outgoing
            beginTransitionVisual(recipe, outgoing: outgoing)
        }
        return started
    }

    public func cancelTransition() {
        engine.cancelTransition()
    }

    public func transitionSnapshot() -> AutopilotTransitionSnapshot {
        let status = engine.transitionStatus()
        return AutopilotTransitionSnapshot(
            isActive: status.isActive,
            beat: status.beat,
            finished: status.finished,
            requestedOutgoingRate: status.requestedRates.outgoing,
            requestedIncomingRate: status.requestedRates.incoming
        )
    }

    /// Plan decision 6: copies the scheduler's final values into the app's deck and master state
    /// (UI copy and `live…` copy) so the next `updateDeckParams` call cannot undo the end state.
    /// Nothing is pushed back to the engine: it already holds these values.
    public func adoptTransitionFinalState() {
        guard let final = engine.transitionStatus().finalParams else { return }
        let outgoing = autopilotOutgoingDeck
        let incoming = otherDeckOf(outgoing)

        liveDeckParams[outgoing] = final.outgoing
        liveDeckParams[incoming] = final.incoming
        modifyDeck(outgoing) { $0.params = final.outgoing }
        modifyDeck(incoming) { $0.params = final.incoming }

        liveMasterParams.crossfader = final.crossfader
        var published = masterParams
        published.crossfader = final.crossfader
        masterParams = published
        waitingPlaces.removeAll()
        endTransitionVisual()
        reportTutorial(.transitionFinished)
    }

    /// Live tempo/phase of a streaming deck on the engine clock. The tracker's frame clock and the
    /// engine clock advance together, so a fixed offset (engine − tracker, taken now) maps one onto
    /// the other. Track time at the beat comes from the deck's extrapolated playhead.
    public func liveBeat(_ deck: DeckID) -> AutopilotLiveBeat? {
        guard !deckState(deck).isLocalMode, let estimate = engine.liveBeatEstimate(for: deck), estimate.bpm > 0 else {
            return nil
        }
        let rate = sampleRate
        let framesPerBeat = estimate.framesPerBeat(sampleRate: rate)
        let nowEngine = Int64(bitPattern: engine.engineFrame)
        let nowLive = Int64(bitPattern: engine.liveFrameCounter(for: deck))
        let offset = nowEngine - nowLive

        // `beatIndexFraction` is how far past a beat the estimate frame lies: step back to that beat.
        let beatLiveFrame = Double(Int64(bitPattern: estimate.beatPhaseAtFrame.frame))
            - estimate.beatPhaseAtFrame.beatIndexFraction * framesPerBeat
        let beatEngineFrameValue = Int64(beatLiveFrame.rounded()) + offset
        guard beatEngineFrameValue > 0 else { return nil }

        let (trackNow, _) = position(deck)
        let deckRate = max(0.1, playbackRate(deck))
        let secondsSinceBeat = Double(nowEngine - beatEngineFrameValue) / rate
        let trackSecondsAtBeat = trackNow - secondsSinceBeat * deckRate

        return AutopilotLiveBeat(
            bpm: liveBPMInUserTempoSpace(estimate.bpm, deck: deck),
            confidence: estimate.confidence,
            beatEngineFrame: UInt64(beatEngineFrameValue),
            trackSecondsAtBeat: trackSecondsAtBeat
        )
    }
}

extension StudioViewModel {
    /// The tracker's tempo in the same space as the deck's corrected grid: with an exact BPM override (M7)
    /// it is folded into the override's octave (×½ / ×1 / ×2, whichever is closest); otherwise the ×2 / /2
    /// correction (M1) is applied. Keeps the Autopilot's live-phase gate comparing like with like.
    func liveBPMInUserTempoSpace(_ trackerBPM: Double, deck: DeckID) -> Double {
        guard let override = deckState(deck).bpmOverride, override > 0, trackerBPM > 0 else {
            return trackerBPM * tempoMultiplier(for: deck)
        }
        return [0.5, 1, 2].map { trackerBPM * $0 }.min { abs(log($0 / override)) < abs(log($1 / override)) } ?? trackerBPM
    }
}
