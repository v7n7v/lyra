import Foundation
import Combine
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E3 (wave 1). The view-model side of the waveform data: full-resolution analysis of local
// files (cache first, then a background pass), full-resolution learning of streams from the tap, and the hooks the
// loaders call. FROZEN: the store name `WaveformLibraryModel` (held as `StudioViewModel.waveforms`) and the hook
// signatures `resetWaveformLearning(for:)`, `restoreLearnedWaveformBuffer(for:saved:)`,
// `recordLearnedWaveformSlice(for:slice:now:)`, `persistLearnedWaveformIfNeeded(for:)`,
// `waveformDidLoadLocalTrack(deck:url:overview:)`; the members `WaveformLibraryModel.cache` and
// `WaveformLibraryModel.analyzer` (the app's ONE waveform cache and analyzer: E2's import analysis passes these two to
// `LibraryImportAnalyzer(analysis:waveforms:cache:)` and never creates another `WaveformDiskCache`).
// E3 writes `DeckUIState.waveform`.
//
// Streams: the render thread measures the tap audio into 150 columns per second (`LiveWaveformCapture`); the
// telemetry tick drains them here and places them on the song's timeline from the playhead. Nothing here ever
// touches audio samples, and only analysis columns are written to disk.

/// Waveform analysis, cache and learning state (E3 adds members here, never in StudioViewModel.swift).
@MainActor
public final class WaveformLibraryModel: ObservableObject {
    /// FROZEN: the app's one per-file waveform cache (Application Support/Lyra/Waveforms). Two instances on one folder
    /// would break the 500 MB LRU cap and trim each other's files, so everything that reads or writes waveforms of
    /// local files uses this one.
    public let cache: any WaveformCaching = WaveformDiskCache(directory: WaveformDiskCache.defaultDirectory)

    /// FROZEN: the app's one full-resolution analyzer (shared by deck loads and import analysis).
    public let analyzer: any WaveformAnalyzing = WaveformAnalyzer()

    /// Full-resolution waveforms learned from streams (Application Support/Lyra/LearnedWaveforms).
    let learned = LearnedWaveformStore(directory: LearnedWaveformStore.defaultDirectory)

    /// Each deck's growing waveform. A song that is also being read ahead has one learner, shared by the decks that
    /// hold it and the silent player (StudioViewModel+StreamScan.swift): one is replaced, never emptied, at a new song.
    var learners: [DeckID: WaveformStreamLearner] = [.a: WaveformStreamLearner(), .b: WaveformStreamLearner()]
    /// A full-resolution learned waveform read ahead of the first playback tick, with the track it belongs to.
    var preloaded: [DeckID: (trackID: String, waveform: WaveformData)] = [:]
    var lastDrainAt: [DeckID: Date] = [:]
    /// Where the next drained column goes on each deck's song timeline (batches are laid end to end).
    var columnCursors: [DeckID: StreamLearningRules.ColumnCursor] = [:]
    var lastPublishedAt: [DeckID: Date] = [:]
    /// When the 360-slice summary was last refreshed on each deck (it reads the whole song: 2.5 s cadence).
    var lastSummaryAt: [DeckID: Date] = [:]
    /// Bumped by every load and reset: a result that comes back for an older generation is dropped.
    var generation: [DeckID: Int] = [.a: 0, .b: 0]
    var analysisTasks: [DeckID: Task<Void, Never>] = [:]
    var preloadTasks: [DeckID: Task<Void, Never>] = [:]
    /// The track whose stored waveform read finished on each deck (with or without a result).
    var preloadFinished: [DeckID: String] = [:]
    /// Learned-waveform files are read and written here, one at a time, never on the main actor.
    let storeQueue = DispatchQueue(label: "lyra.learned-waveform-store", qos: .utility)

    public init() {}

    func learner(for deck: DeckID) -> WaveformStreamLearner {
        learners[deck] ?? WaveformStreamLearner()
    }
}

/// The off-main-actor half of a local deck load: the cache, then the analysis.
enum WaveformLoading {
    static func waveform(for url: URL, cache: any WaveformCaching, analyzer: any WaveformAnalyzing) async -> WaveformData? {
        guard let key = WaveformAnalyzer.cacheKey(for: url) else { return nil }
        if let hit = cache.waveform(for: key) { return hit }
        guard let fresh = try? await analyzer.analyze(fileURL: url, progress: { _ in }), !fresh.isEmpty else { return nil }
        // Store under the key only while the file is still the one that was read.
        if WaveformAnalyzer.cacheKey(for: url) == key { cache.store(fresh, for: key) }
        return fresh
    }

    /// Reads on the store's serial queue, so a read never overtakes a write that was handed off before it.
    static func learned(trackID: String, store: LearnedWaveformStore, queue: DispatchQueue) async -> WaveformData? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: store.waveform(forTrackID: trackID)) }
        }
    }
}

extension StudioViewModel {
    /// A new track is about to load on `deck`: forget what was being learned for the previous one, and clear its
    /// full-resolution waveform (the lane keeps an old waveform only inside one track's re-analysis).
    func resetWaveformLearning(for deck: DeckID) {
        // A caller that forgot to persist must not lose what was heard.
        persistLearnedWaveformIfNeeded(for: deck)
        waveforms.analysisTasks[deck]?.cancel()
        waveforms.analysisTasks[deck] = nil
        waveforms.preloadTasks[deck]?.cancel()
        waveforms.preloadTasks[deck] = nil
        waveforms.generation[deck, default: 0] += 1
        waveforms.learners[deck] = WaveformStreamLearner()
        waveforms.preloaded[deck] = nil
        waveforms.preloadFinished[deck] = nil
        waveforms.lastDrainAt[deck] = nil
        waveforms.columnCursors[deck] = nil
        waveforms.lastPublishedAt[deck] = nil
        waveforms.lastSummaryAt[deck] = nil
        engine.resetLiveWaveform(for: deck)
        if deckState(deck).waveform != nil {
            modifyDeck(deck) { $0.waveform = nil }
        }
    }

    /// A stored learned waveform was found for the track loaded on `deck`: keep learning on top of it. The
    /// full-resolution waveform (a file in the learned store) is read in the background and shown at once. `saved`
    /// (the old 360-slice summary) is no longer drawn on the lane: a song known only from it starts as "not heard yet"
    /// and is learned again (by the pre-scan or by playing it).
    func restoreLearnedWaveformBuffer(for deck: DeckID, saved: [WaveformSlice]?) {
        guard let trackID = deckState(deck).track?.id, !trackID.isEmpty, !deckState(deck).isLocalMode else { return }
        if joinStreamScan(deck, trackID: trackID) { return }
        let generation = waveforms.generation[deck] ?? 0
        let store = waveforms.learned
        let queue = waveforms.storeQueue
        waveforms.preloadFinished[deck] = nil
        waveforms.preloadTasks[deck]?.cancel()
        waveforms.preloadTasks[deck] = Task { [weak self] in
            let loaded = await WaveformLoading.learned(trackID: trackID, store: store, queue: queue)
            guard !Task.isCancelled else { return }
            self?.finishPreloadingLearnedWaveform(loaded, deck: deck, trackID: trackID, generation: generation)
        }
    }

    private func finishPreloadingLearnedWaveform(_ waveform: WaveformData?, deck: DeckID, trackID: String, generation: Int) {
        guard waveforms.generation[deck] == generation, deckState(deck).track?.id == trackID else { return }
        waveforms.preloadFinished[deck] = trackID
        waveforms.preloadTasks[deck] = nil
        guard let waveform else { return }
        waveforms.preloaded[deck] = (trackID, waveform)
        // Once learning has started it owns `waveform`; before that, show the stored one from the first frame.
        if waveforms.learner(for: deck).activeTrackID == nil {
            modifyDeck(deck) { $0.waveform = waveform }
        }
    }

    /// A local file finished loading on `deck` (after its stored memory was applied): read the cached full-resolution
    /// waveform, or analyse the file in the background and cache the result. The lane keeps its coarse waveform
    /// until the new one arrives.
    func waveformDidLoadLocalTrack(deck: DeckID, url: URL, overview: LocalTrackOverview) {
        waveforms.analysisTasks[deck]?.cancel()
        waveforms.generation[deck, default: 0] += 1
        let generation = waveforms.generation[deck] ?? 0
        let trackID = url.path
        let cache = waveforms.cache
        let analyzer = waveforms.analyzer
        waveforms.analysisTasks[deck] = Task { [weak self] in
            let result = await WaveformLoading.waveform(for: url, cache: cache, analyzer: analyzer)
            guard !Task.isCancelled, let result else { return }
            self?.applyAnalysedWaveform(result, deck: deck, trackID: trackID, generation: generation)
        }
    }

    private func applyAnalysedWaveform(_ waveform: WaveformData, deck: DeckID, trackID: String, generation: Int) {
        guard waveforms.generation[deck] == generation, deckState(deck).track?.id == trackID else { return }
        waveforms.analysisTasks[deck] = nil
        modifyDeck(deck) { $0.waveform = waveform }
    }

    /// Called on every telemetry tick while a stream plays (or a silent pre-scan learns it): places the columns the
    /// tap measured since the last tick on the song's timeline (laid end to end from a cursor that anchors to the
    /// playhead) and publishes the growing waveform every 0.5 s (`StreamLearningRules.publishIntervalSeconds`).
    /// `slice` (the 3-band live meter value) is no longer used for learning.
    ///
    /// Pre-scan (feature/prescan): while a scan learns, the playhead is the scan's song clock (the helper's reported
    /// currentTime moved forward at the verified rate), never wall time, and the capture cuts columns per 1/150 s of
    /// SONG (`LiveWaveformCapture.setTimeScale`), so each drained column covers one song column: the cursor gets the
    /// song rate divided by that time scale (1 when the scan runs at its verified rate).
    func recordLearnedWaveformSlice(for deck: DeckID, slice: WaveformSlice, now: Date) {
        let playheadTime: Double
        let duration: Double
        let columnRate: Double
        // What was heard last is not what the page's clock says now (`captureLatencySeconds`).
        let latency = engine.captureLatencySeconds(for: deck)
        if let scan = preScanLearningClock(deck) {
            playheadTime = scan.songTime - latency * scan.rate
            duration = scan.duration
            columnRate = scan.rate / max(0.25, scan.timeScale)
        } else if preScanOwnsDeck(deck) {
            // A scan is measuring, rewinding, waiting out an ad or restoring: nothing it hears is placed.
            _ = engine.drainLiveWaveform(for: deck)
            waveforms.lastDrainAt[deck] = nil
            waveforms.columnCursors[deck] = nil
            return
        } else {
            let (reportedTime, reportedDuration) = telemetry.playhead(for: deck)
            columnRate = telemetry.playbackRate(for: deck)
            playheadTime = learningPlayheadTime(deck: deck, reported: reportedTime) - latency * columnRate
            duration = reportedDuration
        }
        guard duration > StreamLearningRules.minimumDurationSeconds, playheadTime >= 0,
              let track = deckState(deck).track, !track.id.isEmpty, !deckState(deck).isLocalMode else {
            // Not learnable yet (length unknown): keep the ring empty so a later drain is not stale.
            _ = engine.drainLiveWaveform(for: deck)
            waveforms.lastDrainAt[deck] = nil
            waveforms.columnCursors[deck] = nil
            return
        }

        guard let learner = beginLearningIfNeeded(deck: deck, trackID: track.id, duration: duration) else {
            // The stored waveform is still being read: nothing is learned until it is known, so it is never overwritten.
            _ = engine.drainLiveWaveform(for: deck)
            waveforms.lastDrainAt[deck] = nil
            waveforms.columnCursors[deck] = nil
            return
        }
        let columns = engine.drainLiveWaveform(for: deck)
        let previousDrain = waveforms.lastDrainAt[deck]
        waveforms.lastDrainAt[deck] = now
        var cursor = waveforms.columnCursors[deck] ?? StreamLearningRules.ColumnCursor()
        let placement = cursor.place(
            pending: columns.count,
            secondsSinceLastDrain: previousDrain.map { now.timeIntervalSince($0) },
            playhead: playheadTime,
            rate: columnRate)
        waveforms.columnCursors[deck] = cursor
        guard !columns.isEmpty, let placement else { return }
        let kept = StreamLearningRules.resample(Array(columns.suffix(placement.keepNewest)), to: placement.spanColumns)
        learner.record(columns: kept, startingAt: placement.startSeconds)

        if StreamLearningRules.publishIsDue(secondsSinceLastPublish: waveforms.lastPublishedAt[deck].map { now.timeIntervalSince($0) }) {
            waveforms.lastPublishedAt[deck] = now
            let summaryDue = StreamLearningRules.summaryIsDue(
                secondsSinceLastSummary: waveforms.lastSummaryAt[deck].map { now.timeIntervalSince($0) })
            if summaryDue { waveforms.lastSummaryAt[deck] = now }
            publishLearnedWaveform(deck: deck, learner: learner, withSummary: summaryDue)
        }
    }

    /// The stream's playhead now: the page's last report moved forward by the time since it arrived (reports come a
    /// few times a second; the columns are placed against the playhead, so it must not lag). Falls back to the
    /// reported time when the report is old.
    private func learningPlayheadTime(deck: DeckID, reported: Double) -> Double {
        let stamp = agentPlayheadStamp[deck]
        return StreamLearningRules.extrapolatedPlayhead(
            reported: reported, stampTime: stamp?.time, stampRate: stamp?.rate,
            age: stamp.map { CACurrentMediaTime() - $0.at })
    }

    /// Starts the learner for `trackID` on top of what is already known: a stored full-resolution waveform. The old
    /// 360-slice summary is never upsampled into it (2026-11-29): its blocky, full-scale columns hid the real ones
    /// from the display gain and made the song look learned, so the pre-scan skipped it.
    /// Returns nil while the stored waveform is still being read in the background (the caller skips the tick).
    private func beginLearningIfNeeded(deck: DeckID, trackID: String, duration: Double) -> WaveformStreamLearner? {
        var learner = waveforms.learner(for: deck)
        if learner.activeTrackID == trackID { return learner }
        if joinStreamScan(deck, trackID: trackID) { return waveforms.learner(for: deck) }
        var existing: WaveformData?
        if let early = waveforms.preloaded[deck], early.trackID == trackID {
            existing = early.waveform
        } else if waveforms.preloadFinished[deck] == trackID {
            existing = nil   // the read finished: nothing is stored
        } else if waveforms.preloadTasks[deck] != nil {
            return nil       // the read is still running
        } else {
            existing = waveforms.learned.waveform(forTrackID: trackID)   // no read was started for this load
        }
        if learner.activeTrackID != nil {
            learner = WaveformStreamLearner()
            waveforms.learners[deck] = learner
        }
        waveforms.columnCursors[deck] = nil
        learner.begin(trackID: trackID, duration: duration, existing: existing)
        if existing != nil, let scan = streamScan.index.record(for: trackID) { learner.keepScanned(scan.spans) }
        if existing != nil {
            modifyDeck(deck) { $0.waveform = learner.current }
        }
        return learner
    }

    /// Hands the growing waveform to the lane. Cheap at the 0.5 s cadence: `learner.current` rebuilds only the mip
    /// columns over what was heard since the last publish. The 360-slice summary (which reads the whole song) is
    /// refreshed only when `withSummary` (every 2.5 s).
    private func publishLearnedWaveform(deck: DeckID, learner: WaveformStreamLearner, withSummary: Bool) {
        guard let current = learner.current else { return }
        let summary = withSummary ? LearnedWaveformMigration.legacySlices(from: current) : nil
        modifyDeck(deck) { state in
            state.waveform = current
            if let summary { state.learnedWaveform = summary }
        }
    }

    /// Saves what the deck's stream has taught us (on pause, at a track change and at quit): the full-resolution
    /// waveform goes to the learned store, a 360-slice summary to the library file (which keeps
    /// `TrackMemory.hasLearnedWaveform` true and the old overview working).
    func persistLearnedWaveformIfNeeded(for deck: DeckID) {
        // At quit, a full-resolution write queued a moment ago (on a pause) must also be on disk before returning.
        if agentRecovery.isShuttingDown { waveforms.storeQueue.sync {} }
        let learner = waveforms.learner(for: deck)
        guard learner.hasNewColumns, let trackID = learner.activeTrackID, !trackID.isEmpty,
              !deckState(deck).isLocalMode, let waveform = learner.current else { return }
        let track = deckState(deck).track?.id == trackID ? deckState(deck).track : nil
        // Serialising and writing the file (and trimming the folder) happens off the main actor; at quit it is done
        // before returning so nothing is lost.
        let store = waveforms.learned
        if agentRecovery.isShuttingDown {
            waveforms.storeQueue.sync { _ = store.store(waveform, forTrackID: trackID) }
        } else {
            waveforms.storeQueue.async { _ = store.store(waveform, forTrackID: trackID) }
        }
        let summary = LearnedWaveformMigration.legacySlices(from: waveform)
        cueStore.setLearnedWaveform(trackID: trackID, title: track?.title ?? "", artist: track?.artist ?? "", slices: summary)
        learner.markPersisted()
        if deckState(deck).track?.id == trackID {
            modifyDeck(deck) { state in
                state.waveform = waveform
                state.learnedWaveform = summary
            }
        }
    }
}
