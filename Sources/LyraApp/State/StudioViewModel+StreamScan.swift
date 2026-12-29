import Foundation
import Network
import QuartzCore
import LyraCore
import LyraDSP

// Reading songs ahead. A third, silent web player (`ScanHelper`, LyraAgentScan) plays YouTube Music songs four times
// too fast into nothing but a listener, so a song's whole waveform, beat grid, key and structure are known before it is
// mixed. It has nothing to do with the decks' own players: play, seek, the crossfader or another song on a deck never
// interrupt it. Decks come first, then the next songs in Up next (`ScanPlanner`); whatever is still missing is tried
// again (`ScanRetry`); a finished song is never read again (`ScanIndex`).
//
// The old silent scan on the deck itself (StudioViewModel+PreScan.swift) still serves the other services, and YouTube
// Music while this one cannot run.

/// What the app keeps about the silent read-ahead player.
@MainActor
final class StreamScanModel {
    /// The song being read.
    struct Job {
        let id: Int
        let trackID: String
        let videoID: String
        var title: String
        var artist: String
        /// Known seconds of the song, this scan's included.
        var spans: SongSpans
        /// From the scanner's page; 0 until it is on the song.
        var duration: Double
        var isAnalysed: Bool
        /// Where it listens (song seconds).
        var place: Double
        /// The growing waveform. nil until the song's length is known and the stored waveform has been read.
        var learner: WaveformStreamLearner?
        var stored: WaveformData?
        var hasReadStored = false
        /// Columns that arrived before the learner was there.
        var early: [(first: Int, bytes: [UInt8])] = []
        var startedAt = 0.0
        var publishedAt = 0.0
        var summaryAt = 0.0
        /// The scanner has begun to hear the song: only then can it be told to listen somewhere else.
        var isListening = false
    }

    let index = ScanIndex(directory: LearnedWaveformStore.defaultDirectory)
    let helper = ScanHelper()
    var job: Job?
    var lastJobID = 0
    var retries: [String: ScanRetry] = [:]
    /// Songs whose waveform file was seen on disk in this run.
    var onDisk: Set<String> = []
    /// The process that plays the scanner's page: no deck may take it for its own. It outlives the scanner by a moment, so
    /// it is only forgotten once it is gone.
    var audioProcess: Int32? {
        get {
            if let known = knownAudioProcess, kill(known, 0) != 0, errno == ESRCH { knownAudioProcess = nil }
            return knownAudioProcess
        }
        set { knownAudioProcess = newValue }
    }
    private var knownAudioProcess: Int32?
    /// How long the scanner's page said each song is. Up next knows some songs without a length.
    var lengths: [String: Double] = [:]
    /// What the decks' own players say they play, and since when they say so.
    struct DeckReport { var trackID = "", videoID = "", seconds = 0.0, since = 0.0 }
    var deckReports: [DeckID: DeckReport] = [:]
    /// The user's YouTube Music session, in memory only. The scanner gets it if a page asks for a signed-in user.
    var cookies: [SerializableCookie] = []
    var wantsCookies = false
    /// The output device in use, and how far a page's clock runs behind its sound on it (`ScanLead`), once measured.
    var output: AudioDeviceManager.OutputTiming?
    var outputLead: Double?

    var checkedAt = 0.0
    /// Nothing was left to read since then.
    var idleSince: Double?
    var startedAt = 0.0
    var backoff = HelperRestartBackoff()
    var notBefore = 0.0
    /// Failures that are nobody's song: it cannot hear itself, or the output device carries too little.
    var troubles = 0
    /// Songs in a row YouTube would not play to it.
    var refusals = 0

    /// Without a connection no page opens, and that is not held against a song.
    private(set) var isOnline = true
    private let connection = NWPathMonitor()

    init() {
        connection.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status != .unsatisfied
            Task { @MainActor in self?.connectionChanged(isOnline: isOnline) }
        }
        connection.start(queue: DispatchQueue(label: "app.lyra.connection"))
    }

    private func connectionChanged(isOnline: Bool) {
        guard isOnline != self.isOnline else { return }
        self.isOnline = isOnline
        if isOnline { retries = retries.filter { $0.value.isRefused } }
    }

    /// The output device carries too little of the sound for it (a headset in call mode).
    private var isOutputPoor: Bool {
        checkedAt > 0 && (output?.sampleRate ?? 0) < StreamScanRules.minimumOutputSampleRate
    }

    /// It runs or could.
    var isUsable: Bool { ScanHelper.bundledExecutable != nil && troubles < 3 && !isOutputPoor }

    /// It takes care of this YouTube Music song: the deck that holds it need not scan it itself.
    func covers(_ trackID: String) -> Bool {
        isUsable && refusals < Self.refusalLimit && retries[trackID]?.isGivenUp != true
            && index.record(for: trackID)?.isLeftToDecks != true
    }

    static let idleSeconds = 180.0
    /// So many refusals in a row are not about the songs: leave YouTube alone for a while.
    static let refusalLimit = 3
    static let refusalPause = 900.0
}

extension StudioViewModel {
    // MARK: Which song next

    /// Called with every telemetry frame; looks twice a second whether another song needs reading.
    func streamScanTick() {
        let now = CACurrentMediaTime()
        guard now - streamScan.checkedAt >= 0.5 else { return }
        streamScan.checkedAt = now
        followOutput()
        guard !agentRecovery.isShuttingDown else { return }
        dropOtherRecordings(now: now)
        guard settings.scanUpcomingStreams, streamScan.isUsable else { return stopStreamScan() }

        let wants = streamScanWants(now: now)
        guard let next = ScanPlanner.next(wants, current: streamScan.job?.trackID) else {
            // The song being read was taken off its deck, or out of Up next.
            if streamScan.job != nil { endStreamScanJob(); streamScan.helper.send(.stop) }
            if streamScan.idleSince == nil { streamScan.idleSince = now }
            if streamScan.helper.isRunning, now - (streamScan.idleSince ?? now) > StreamScanModel.idleSeconds { stopStreamScan() }
            return
        }
        streamScan.idleSince = nil
        guard streamScan.isOnline || streamScan.job != nil, startStreamScanHelper(now: now) else { return }
        if let job = streamScan.job, job.trackID == next.trackID, !mustReorder(job, for: next, now: now) { return }
        beginStreamScan(next)
    }

    /// What the decks hear is placed on the song by their players' clocks, and those lag by the output device's delay.
    private func followOutput() {
        // Between two devices there is none for a moment.
        let output = AudioDeviceManager.defaultOutputTiming() ?? streamScan.output
        if output != streamScan.output {
            streamScan.output = output
            streamScan.outputLead = nil
        }
        engine.playerLeadSeconds = streamScan.outputLead ?? output?.latencySeconds ?? 0
    }

    /// The song on a deck was moved, or started: what it needs now is somewhere else than where the scanner listens.
    private func mustReorder(_ job: StreamScanModel.Job, for want: ScanWant, now: Double) -> Bool {
        guard case .deck(_, let reach) = want.place, reach < 20, job.isListening, now - job.startedAt > 4,
              let first = want.missing.first else { return false }
        return job.place < first.start - 3 || job.place > first.start + 12
    }

    /// Everything worth reading, with what is missing of each song.
    private func streamScanWants(now: Double) -> [ScanWant] {
        var wants: [ScanWant] = []
        var seen = Set<String>()
        for deck in DeckID.allCases {
            let state = deckState(deck)
            guard !state.isLocalMode, let track = state.track, case .youtubeMusic(let videoID, _) = track.source,
                  !videoID.isEmpty, seen.insert(track.id).inserted else { continue }
            let head = telemetry.playhead(for: deck)
            let known = knownStream(track.id, duration: head.duration > 0 ? head.duration : state.duration)
            let playing = isPlaying(deck)
            let ahead = known.spans.reach(from: head.currentTime) - head.currentTime
            let left = known.duration > 0 ? known.duration - head.currentTime : .infinity
            let want = known.want(track.id, place: .deck(isPlaying: playing, reach: ahead >= left - 1 ? .infinity : ahead),
                                  from: head.currentTime, isPlaying: playing)
            if let want, mayScan(track.id, now: now) { wants.append(want) }
        }
        for (place, item) in queue.upcoming.prefix(StreamScanRules.upNextCount + seen.count).enumerated() {
            guard wants.count < StreamScanRules.upNextCount + 2, case .youtube(let videoID) = item.source, !videoID.isEmpty,
                  seen.insert(item.trackID).inserted, (item.durationSeconds ?? 0) <= StreamScanRules.maximumUpNextSeconds
            else { continue }
            let known = knownStream(item.trackID, duration: item.durationSeconds ?? 0)
            guard known.duration <= StreamScanRules.maximumUpNextSeconds else { continue }
            if let want = known.want(item.trackID, place: .upNext(place), from: 0, isPlaying: false),
               mayScan(item.trackID, now: now) { wants.append(want) }
        }
        return wants
    }

    private func mayScan(_ trackID: String, now: Double) -> Bool {
        streamScan.job?.trackID == trackID
            || (streamScan.retries[trackID]?.mayTry(now: now) ?? true && streamScan.index.record(for: trackID)?.isLeftToDecks != true)
    }

    /// What earlier scans and the running one know of a song.
    private struct KnownStream {
        var spans = SongSpans()
        var duration = 0.0
        var isAnalysed = false

        /// nil: there is nothing left to find out.
        func want(_ trackID: String, place: ScanWant.Place, from position: Double, isPlaying: Bool) -> ScanWant? {
            guard duration > 0 else {
                return ScanWant(trackID: trackID, place: place, missing: [SongSpan(0, StreamScanRules.unknownEnd)])
            }
            let missing = StreamScanRules.order(spans, duration: duration, from: position, isPlaying: isPlaying)
            if missing.isEmpty, isAnalysed || duration > StreamScanRules.maximumAnalysedSeconds { return nil }
            return ScanWant(trackID: trackID, place: place, missing: missing)
        }
    }

    private func knownStream(_ trackID: String, duration: Double) -> KnownStream {
        if let job = streamScan.job, job.trackID == trackID {
            return KnownStream(spans: job.spans, duration: job.duration > 0 ? job.duration : duration, isAnalysed: job.isAnalysed)
        }
        let duration = streamScan.lengths[trackID] ?? duration
        guard let record = streamScan.index.record(for: trackID), record.isLeftToDecks != true
        else { return KnownStream(duration: duration) }
        // The waveform may have been trimmed to make room.
        if !streamScan.onDisk.contains(trackID) {
            guard waveforms.learned.hasWaveform(forTrackID: trackID) else {
                streamScan.index.remove(trackID)
                return KnownStream(duration: duration)
            }
            streamScan.onDisk.insert(trackID)
        }
        return KnownStream(spans: record.spans, duration: record.duration, isAnalysed: record.isAnalysed)
    }

    // MARK: The helper

    private func startStreamScanHelper(now: Double) -> Bool {
        if streamScan.helper.isRunning { return true }
        // The decks ask for macOS's audio permission; until one of them has heard its player, the scanner would only ask again.
        guard now >= streamScan.notBefore, engine.hasHeardStream, let executable = ScanHelper.bundledExecutable else { return false }
        if streamScan.refusals >= StreamScanModel.refusalLimit { streamScan.refusals = 0 }   // the pause is over
        streamScan.helper.onReport = { [weak self] in self?.handleStreamScan($0) }
        streamScan.helper.onExit = { [weak self] in self?.streamScanHelperEnded() }
        streamScan.startedAt = now
        streamScan.wantsCookies = false
        do { try streamScan.helper.start(executable) } catch { streamScanHelperEnded(); return false }
        return true
    }

    private func streamScanHelperEnded() {
        let now = CACurrentMediaTime()
        if let job = streamScan.job { streamScan.retries[job.trackID, default: ScanRetry()].fail(now: now) }
        endStreamScanJob()
        streamScan.notBefore = now + streamScan.backoff.nextDelay(afterUptime: now - streamScan.startedAt)
    }

    private func stopStreamScan() {
        endStreamScanJob()
        streamScan.helper.stop()
        streamScan.idleSince = nil
    }

    /// The app quits. The deck waveforms are saved right after this.
    func streamScanShutdown() {
        endStreamScanJob()
        streamScan.helper.stopNow()
    }

    /// The user's session changed. The scanner hears of it only if it asked.
    func streamScanSessionChanged(_ cookies: [SerializableCookie]) {
        streamScan.cookies = cookies
        if streamScan.wantsCookies, !cookies.isEmpty { streamScan.helper.send(.session(cookies: cookies)) }
    }

    // MARK: One song

    private func beginStreamScan(_ want: ScanWant) {
        let now = CACurrentMediaTime()
        let resumed = streamScan.job?.trackID == want.trackID ? streamScan.job : nil
        if resumed == nil { endStreamScanJob() }
        guard let song = streamScanSong(want.trackID) else { return }
        streamScan.lastJobID += 1
        let known = knownStream(want.trackID, duration: 0)
        var job = StreamScanModel.Job(id: streamScan.lastJobID, trackID: want.trackID, videoID: song.videoID, title: song.title,
                                      artist: song.artist, spans: known.spans, duration: known.duration,
                                      isAnalysed: known.isAnalysed, place: want.missing.first?.start ?? 0)
        if let resumed {
            job.learner = resumed.learner
            job.stored = resumed.stored
            job.hasReadStored = resumed.hasReadStored
            job.early = resumed.early
        }
        job.startedAt = now
        streamScan.job = job
        streamScan.helper.send(.scan(job: job.id, videoID: job.videoID, spans: want.missing, analyse: !job.isAnalysed))
        publishStreamScanProgress()
        if resumed == nil { readStoredWaveform(for: job) }
    }

    private func streamScanSong(_ trackID: String) -> (videoID: String, title: String, artist: String)? {
        for deck in DeckID.allCases {
            if let track = deckState(deck).track, track.id == trackID, case .youtubeMusic(let id, _) = track.source {
                return (id, track.title, track.artist)
            }
        }
        guard let item = queue.items.first(where: { $0.trackID == trackID }), case .youtube(let id) = item.source else { return nil }
        return (id, item.title, item.artist)
    }

    private func readStoredWaveform(for job: StreamScanModel.Job) {
        let store = waveforms.learned, files = waveforms.storeQueue
        Task { [weak self] in
            let stored = await WaveformLoading.learned(trackID: job.trackID, store: store, queue: files)
            guard let self, self.streamScan.job?.trackID == job.trackID, self.streamScan.job?.learner == nil else { return }
            self.streamScan.job?.stored = stored
            self.streamScan.job?.hasReadStored = true
            self.startStreamScanLearner()
        }
    }

    /// Once the song's length and what is stored of it are known: from here on its waveform grows.
    private func startStreamScanLearner() {
        guard var job = streamScan.job, job.learner == nil, job.hasReadStored, job.duration > 0 else { return }
        let decks = decksPlaying(job.trackID)
        let learner: WaveformStreamLearner
        if let deck = decks.first(where: { waveforms.learner(for: $0).activeTrackID == job.trackID }) {
            learner = waveforms.learner(for: deck)   // it has already begun to learn the song by playing it
        } else {
            learner = WaveformStreamLearner()
            learner.begin(trackID: job.trackID, duration: job.duration, existing: job.stored)
            learner.keepScanned(job.spans)
        }
        for deck in decks { waveforms.learners[deck] = learner }
        job.learner = learner
        job.stored = nil
        let early = job.early
        job.early = []
        streamScan.job = job
        for columns in early { addStreamScan(columns.bytes, first: columns.first) }
    }

    private func decksPlaying(_ trackID: String) -> [DeckID] {
        DeckID.allCases.filter { !deckState($0).isLocalMode && deckState($0).track?.id == trackID }
    }

    /// A song that is being read was put on `deck`: the deck shows the waveform as it grows.
    /// - Returns: false when the song is not being read (or nothing of it is known yet).
    func joinStreamScan(_ deck: DeckID, trackID: String) -> Bool {
        guard let job = streamScan.job, job.trackID == trackID, let learner = job.learner else { return false }
        waveforms.learners[deck] = learner
        waveforms.preloadFinished[deck] = trackID
        if let current = learner.current { modifyDeck(deck) { $0.waveform = current } }
        return true
    }

    // MARK: What the scanner says

    private func handleStreamScan(_ report: ScanReport) {
        switch report {
        case .ready:
            break
        case .audioProcess(let pid):
            streamScan.audioProcess = pid
        case .outputLead(let seconds):
            streamScan.outputLead = seconds
        case .needsSession:
            streamScan.wantsCookies = true
            if !streamScan.cookies.isEmpty { streamScan.helper.send(.session(cookies: streamScan.cookies)) }
        case .song(let id, let duration, _):
            guard let job = streamScan.job, job.id == id else { return }
            streamScan.lengths[job.trackID] = duration
            if ScanRecord(duration: job.duration).verdict(deckPlays: duration) != .fits {
                // Another recording than the one read before: start over with this one.
                streamScan.job?.spans = SongSpans()
                streamScan.job?.isAnalysed = false
            }
            streamScan.job?.duration = duration
            startStreamScanLearner()
        case .columns(let id, let first, let bytes):
            guard streamScan.job?.id == id else { return }
            streamScan.job?.isListening = true
            streamScan.refusals = 0
            addStreamScan([UInt8](bytes), first: first)
        case .analysis(let id, let analysis):
            guard let job = streamScan.job, job.id == id else { return }
            streamScan.job?.isAnalysed = true
            adoptStreamAnalysis(analysis, of: job)
        case .finished(let id):
            guard let job = streamScan.job, job.id == id else { return }
            streamScan.troubles = 0
            // Something is still missing (a stretch that would not play): later.
            if knownStream(job.trackID, duration: 0).want(job.trackID, place: .upNext(0), from: 0, isPlaying: false) == nil {
                streamScan.retries[job.trackID] = nil
            } else {
                streamScan.retries[job.trackID, default: ScanRetry()].fail(now: CACurrentMediaTime())
            }
            endStreamScanJob()
        case .failed(let id, let failure):
            guard let job = streamScan.job, job.id == id else { return }
            let now = CACurrentMediaTime()
            switch failure {
            case .refused:
                streamScan.retries[job.trackID, default: ScanRetry()].refuse()
                streamScan.refusals += 1
                if streamScan.refusals >= StreamScanModel.refusalLimit { pauseStreamScan(StreamScanModel.refusalPause); return }
            case .deaf:
                streamScan.troubles += 1
                pauseStreamScan(60)
                return
            case .poorOutput:
                pauseStreamScan(30)
                return
            case .load, .interrupted:
                streamScan.retries[job.trackID, default: ScanRetry()].fail(now: now)
            }
            endStreamScanJob()
        }
    }

    /// The deck's own player knows how long its song is.
    func streamScanDeck(_ deck: DeckID, reports duration: Double, videoID: String?) {
        guard duration > 0, let videoID, let track = deckState(deck).track, case .youtubeMusic(let id, _) = track.source else { return }
        let last = streamScan.deckReports[deck] ?? .init()
        if last.trackID == track.id, last.videoID == videoID, last.seconds == duration { return }
        // Right after a load a word about the song before may still be on its way. Any other ID is this song under
        // another name: YouTube has one for a song and one for its video.
        if videoID != id, last.trackID != track.id, last.videoID == videoID { return }
        streamScan.deckReports[deck] = .init(trackID: track.id, videoID: videoID, seconds: duration, since: CACurrentMediaTime())
    }

    /// Signed in, YouTube may play another recording under the same ID than it plays to the scanner (the song instead of
    /// its video): nothing that was read fits that one. The deck has to be sure of its length for a moment, though: what
    /// was read is gone afterwards.
    private func dropOtherRecordings(now: Double) {
        for (deck, said) in streamScan.deckReports where now - said.since > 4 && deckState(deck).track?.id == said.trackID {
            let running = streamScan.job.flatMap { $0.trackID == said.trackID ? ScanRecord(duration: $0.duration) : nil }
            switch (running ?? streamScan.index.record(for: said.trackID))?.verdict(deckPlays: said.seconds) ?? .fits {
            case .fits: break
            case .drop: dropStreamScan(of: said.trackID, deckPlays: said.seconds)
            case .tryAgain: streamScan.index.remove(said.trackID)
            }
        }
    }

    /// The deck plays another recording than the scanner got: forget what it read, and let the deck read its own.
    private func dropStreamScan(of trackID: String, deckPlays seconds: Double) {
        var hasBegun = streamScan.index.record(for: trackID) != nil
        if let job = streamScan.job, job.trackID == trackID {
            hasBegun = hasBegun || job.learner != nil
            streamScan.helper.send(.stop)
            streamScan.job = nil
            publishStreamScanProgress()
        }
        streamScan.index.set(.leftToDecks(duration: seconds), for: trackID)
        streamScan.onDisk.remove(trackID)
        guard hasBegun else { return }
        let index = streamScan.index.pendingData(), url = streamScan.index.url, store = waveforms.learned
        waveforms.storeQueue.async {
            store.remove(trackID: trackID)
            try? index?.write(to: url, options: .atomic)
        }
        analysisService.forgetScan(trackID: trackID)
        for deck in decksPlaying(trackID) {
            waveforms.learners[deck] = WaveformStreamLearner()
            waveforms.preloaded[deck] = nil
            waveforms.preloadFinished[deck] = trackID   // nothing is stored any more
            modifyDeck(deck) { state in
                state.waveform = .empty
                state.learnedWaveform = nil
            }
            refreshDeckAnalysis(deck)
        }
    }

    private func pauseStreamScan(_ seconds: Double) {
        stopStreamScan()
        streamScan.notBefore = CACurrentMediaTime() + seconds
    }

    private func addStreamScan(_ bytes: [UInt8], first: Int) {
        guard let job = streamScan.job else { return }
        guard let learner = job.learner else {
            streamScan.job?.early.append((first, bytes))
            return
        }
        let now = CACurrentMediaTime()
        let start = Double(first) / WaveformData.columnsPerSecond
        let end = start + Double(bytes.count / WaveformData.bytesPerColumn) / WaveformData.columnsPerSecond
        learner.overlay(bytes, first: first)
        streamScan.job?.spans.insert(SongSpan(start, end), slack: 1.5 / WaveformData.columnsPerSecond)
        streamScan.job?.place = end
        publishStreamScanProgress()
        guard now - job.publishedAt >= 0.25 else { return }
        streamScan.job?.publishedAt = now
        let withSummary = now - job.summaryAt >= StreamLearningRules.summaryIntervalSeconds
        if withSummary { streamScan.job?.summaryAt = now }
        showStreamScan(withSummary: withSummary)
    }

    /// The decks that hold the song show what is known of it by now.
    private func showStreamScan(withSummary: Bool) {
        guard let job = streamScan.job else { return }
        let decks = decksPlaying(job.trackID)
        guard !decks.isEmpty, let current = job.learner?.current else { return }
        let summary = withSummary ? LearnedWaveformMigration.legacySlices(from: current) : nil
        for deck in decks {
            modifyDeck(deck) { state in
                state.waveform = current
                if let summary { state.learnedWaveform = summary }
            }
        }
    }

    private func adoptStreamAnalysis(_ analysis: TrackAnalysis, of job: StreamScanModel.Job) {
        analysisService.adoptScan(analysis, trackID: job.trackID, title: job.title, artist: job.artist)
        for deck in decksPlaying(job.trackID) { refreshDeckAnalysis(deck) }
        if autopilotIsEnabled { aiDJSession.analysisDidImprove(trackID: job.trackID) }
    }

    /// Keeps what was read (all of it, or as far as it came) and makes room for the next song.
    private func endStreamScanJob() {
        guard let job = streamScan.job else { return }
        showStreamScan(withSummary: true)
        streamScan.job = nil
        publishStreamScanProgress()
        guard let learner = job.learner, !job.spans.isEmpty, let waveform = learner.current else { return }
        streamScan.index.set(ScanRecord(duration: job.duration, spans: job.spans, isAnalysed: job.isAnalysed), for: job.trackID)
        streamScan.onDisk.insert(job.trackID)
        // The waveform first: a song must never count as read without one.
        let index = streamScan.index.pendingData(), url = streamScan.index.url, store = waveforms.learned
        let write: @Sendable () -> Void = {
            guard store.store(waveform, forTrackID: job.trackID) else { return }
            try? index?.write(to: url, options: .atomic)
        }
        if agentRecovery.isShuttingDown { waveforms.storeQueue.sync(execute: write) } else { waveforms.storeQueue.async(execute: write) }
        cueStore.setLearnedWaveform(trackID: job.trackID, title: job.title, artist: job.artist,
                                    slices: LearnedWaveformMigration.legacySlices(from: waveform))
        learner.markPersisted()
    }

    /// The whole song was read ahead before (or just now): its waveform is complete.
    func isStreamRead(_ trackID: String) -> Bool { streamScan.index.record(for: trackID)?.isComplete == true }

    /// How far the song is read, for the decks that hold it (`preScanProgress`, "Reading ahead 43%" in the lane).
    private func publishStreamScanProgress() {
        for deck in DeckID.allCases where preScan.sessions[deck] == nil {
            var percent: Int?
            if let job = streamScan.job, deckState(deck).track?.id == job.trackID, !deckState(deck).isLocalMode {
                percent = job.duration > 0
                    ? Int(job.spans.fraction(of: StreamScanRules.whole(duration: job.duration)) * 100) : 0
            }
            if preScanProgress[deck] != percent { preScanProgress[deck] = percent }
        }
    }
}
