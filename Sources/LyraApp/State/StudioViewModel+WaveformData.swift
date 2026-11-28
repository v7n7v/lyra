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

    let learners: [DeckID: WaveformStreamLearner] = [.a: WaveformStreamLearner(), .b: WaveformStreamLearner()]
    /// The legacy 360-slice waveform stored for the track on each deck (migrated when the song length is known).
    var pendingLegacy: [DeckID: [WaveformSlice]] = [:]
    /// A full-resolution learned waveform read ahead of the first playback tick, with the track it belongs to.
    var preloaded: [DeckID: (trackID: String, waveform: WaveformData)] = [:]
    var lastDrainAt: [DeckID: Date] = [:]
    var lastPublishedAt: [DeckID: Date] = [:]
    /// Bumped by every load and reset: a result that comes back for an older generation is dropped.
    var generation: [DeckID: Int] = [.a: 0, .b: 0]
    var analysisTasks: [DeckID: Task<Void, Never>] = [:]
    var preloadTasks: [DeckID: Task<Void, Never>] = [:]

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

    static func learned(trackID: String, store: LearnedWaveformStore) async -> WaveformData? {
        store.waveform(forTrackID: trackID)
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
        _ = waveforms.learner(for: deck).finish()
        waveforms.pendingLegacy[deck] = nil
        waveforms.preloaded[deck] = nil
        waveforms.lastDrainAt[deck] = nil
        waveforms.lastPublishedAt[deck] = nil
        engine.resetLiveWaveform(for: deck)
        if deckState(deck).waveform != nil {
            modifyDeck(deck) { $0.waveform = nil }
        }
    }

    /// A stored learned waveform was found for the track loaded on `deck`: keep learning on top of it. The
    /// full-resolution waveform (a file in the learned store) is read in the background and shown at once; a track
    /// that only has the old 360-slice summary is upsampled as soon as its length is known.
    func restoreLearnedWaveformBuffer(for deck: DeckID, saved: [WaveformSlice]?) {
        if let saved, !saved.isEmpty {
            waveforms.pendingLegacy[deck] = saved
        }
        guard let trackID = deckState(deck).track?.id, !trackID.isEmpty, !deckState(deck).isLocalMode else { return }
        let generation = waveforms.generation[deck] ?? 0
        let store = waveforms.learned
        waveforms.preloadTasks[deck]?.cancel()
        waveforms.preloadTasks[deck] = Task { [weak self] in
            guard let loaded = await WaveformLoading.learned(trackID: trackID, store: store), !Task.isCancelled else { return }
            self?.applyPreloadedLearnedWaveform(loaded, deck: deck, trackID: trackID, generation: generation)
        }
    }

    private func applyPreloadedLearnedWaveform(_ waveform: WaveformData, deck: DeckID, trackID: String, generation: Int) {
        guard waveforms.generation[deck] == generation, deckState(deck).track?.id == trackID else { return }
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

    /// Called on every telemetry tick while a stream plays: places the columns the tap measured since the last tick
    /// on the song's timeline (ending at the playhead) and publishes the growing waveform every 2.5 s.
    /// `slice` (the 3-band live meter value) is no longer used for learning.
    func recordLearnedWaveformSlice(for deck: DeckID, slice: WaveformSlice, now: Date) {
        let (reportedTime, duration) = telemetry.playhead(for: deck)
        let playheadTime = learningPlayheadTime(deck: deck, reported: reportedTime)
        guard duration > StreamLearningRules.minimumDurationSeconds, playheadTime >= 0,
              let track = deckState(deck).track, !track.id.isEmpty, !deckState(deck).isLocalMode else {
            // Not learnable yet (length unknown): keep the ring empty so a later drain is not stale.
            _ = engine.drainLiveWaveform(for: deck)
            waveforms.lastDrainAt[deck] = nil
            return
        }

        let learner = beginLearningIfNeeded(deck: deck, trackID: track.id, duration: duration)
        let columns = engine.drainLiveWaveform(for: deck)
        let previousDrain = waveforms.lastDrainAt[deck]
        waveforms.lastDrainAt[deck] = now
        guard !columns.isEmpty,
              let placement = StreamLearningRules.place(
                pending: columns.count,
                secondsSinceLastDrain: previousDrain.map { now.timeIntervalSince($0) },
                playhead: playheadTime,
                rate: telemetry.playbackRate(for: deck)) else { return }
        learner.record(columns: Array(columns.suffix(placement.keepNewest)), startingAt: placement.startSeconds)

        if StreamLearningRules.publishIsDue(secondsSinceLastPublish: waveforms.lastPublishedAt[deck].map { now.timeIntervalSince($0) }) {
            waveforms.lastPublishedAt[deck] = now
            publishLearnedWaveform(deck: deck, learner: learner)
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

    /// Starts the learner for `trackID` on top of what is already known: a stored full-resolution waveform, or the
    /// old 360-slice summary upsampled to full resolution.
    private func beginLearningIfNeeded(deck: DeckID, trackID: String, duration: Double) -> WaveformStreamLearner {
        let learner = waveforms.learner(for: deck)
        if learner.activeTrackID == trackID { return learner }
        if learner.activeTrackID != nil { _ = learner.finish() }
        var existing: WaveformData?
        if let early = waveforms.preloaded[deck], early.trackID == trackID {
            existing = early.waveform
        } else {
            existing = waveforms.learned.waveform(forTrackID: trackID)
        }
        if existing == nil, let legacy = waveforms.pendingLegacy[deck], !legacy.isEmpty {
            existing = LearnedWaveformMigration.waveform(fromLegacySlices: legacy, duration: duration)
        }
        learner.begin(trackID: trackID, duration: duration, existing: existing)
        if existing != nil {
            modifyDeck(deck) { $0.waveform = learner.current }
        }
        return learner
    }

    private func publishLearnedWaveform(deck: DeckID, learner: WaveformStreamLearner) {
        guard let current = learner.current else { return }
        let summary = LearnedWaveformMigration.legacySlices(from: current)
        modifyDeck(deck) { state in
            state.waveform = current
            state.learnedWaveform = summary
        }
    }

    /// Saves what the deck's stream has taught us (on pause, at a track change and at quit): the full-resolution
    /// waveform goes to the learned store, a 360-slice summary to the library file (which keeps
    /// `TrackMemory.hasLearnedWaveform` true and the old overview working).
    func persistLearnedWaveformIfNeeded(for deck: DeckID) {
        let learner = waveforms.learner(for: deck)
        guard learner.hasNewColumns, let trackID = learner.activeTrackID, !trackID.isEmpty,
              !deckState(deck).isLocalMode, let waveform = learner.current else { return }
        let track = deckState(deck).track?.id == trackID ? deckState(deck).track : nil
        waveforms.learned.store(waveform, forTrackID: trackID)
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
