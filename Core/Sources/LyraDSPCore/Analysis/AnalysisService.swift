import Foundation
import LyraCore

/// Analyzes tracks (offline for local files, live for streams) and caches results in CueStore.
///
/// Local files are decoded off the main actor at their native sample rate and run through
/// `TrackAnalyzer`, one file at a time at `.utility` QoS so playback never stutters.
/// Concurrent requests for the same track share one decode. Results live in memory and in
/// `CueStore`; stored results whose `version` is not `TrackAnalysis.currentVersion` are
/// ignored and recomputed on demand.
@MainActor
public final class AnalysisService: AutopilotAnalysisProviding {
    /// Set by the app: the current track time (seconds) of a deck, used to place a
    /// live beat estimate on the track's timeline. nil when the deck has nothing loaded.
    public var trackPositionProvider: ((DeckID) -> Double?)?

    /// Optional: the deck's current playback rate (1.0 when unset). A live estimate measures
    /// tempo in playing time, so grids are scaled by this to land on the 1.0x track timeline.
    public var trackRateProvider: ((DeckID) -> Double?)?

    /// Live grids are persisted once their confidence reaches this value.
    public nonisolated static let storeLiveGridConfidence: Double = 0.75
    /// A stored grid is only replaced by a live one that beats it by at least this much,
    /// so a steadily improving stream does not rewrite the library file every tick.
    nonisolated static let liveGridStoreHysteresis: Double = 0.02
    /// Relative tempo difference at which a confident live reading replaces a stored live grid.
    nonisolated static let liveTempoContradiction: Double = 0.03
    /// Files longer than this are not decoded (a decoded hour-long mix needs gigabytes);
    /// they get a duration-only analysis so they are not retried.
    public nonisolated static let maxAnalyzableSeconds: Double = 25 * 60

    private let cueStore: CueStore
    /// Reads the local files this service decodes (the app's platform decoder; the engine's for
    /// `init(cueStore:engine:)`). `LibraryImportAnalyzer` reads tags with it too.
    public nonisolated let decoder: any AudioFileDecoding
    private let engineSampleRate: Double
    private let liveEstimateSource: (DeckID) -> LiveBeatEstimate?
    private let liveFrameSource: (DeckID) -> UInt64
    /// Key and energy heard so far on a stream deck (B6). Defaults to "nothing": the engine initializer wires it to the
    /// engine's per-deck `LiveKeyEnergyAnalyzer` (`DualDeckAudioEngine.liveKeyEnergy(for:)`).
    public var liveKeyEnergySource: (DeckID) -> LiveKeyEnergyResult? = { _ in nil }
    /// Clears a deck's key/energy listening. Called the first time `liveAnalysis` sees a different track on the
    /// deck, so the analyzer never mixes two songs even when nothing else resets it on load.
    public var liveKeyEnergyReset: ((DeckID) -> Void)?
    /// Real-time seconds between the deck's reported playhead and the audio the live tracker hears
    /// (`DualDeckAudioEngine.captureLatencySeconds(for:)`). The live grid is shifted back by it times the rate.
    public var captureLatency: (DeckID) -> Double = { _ in 0 }
    private var keyEnergyTrackOnDeck: [DeckID: String] = [:]

    private var memoryCache: [String: TrackAnalysis] = [:]
    private var inFlight: [String: Task<TrackAnalysis?, Never>] = [:]
    /// Tail of the FIFO that keeps at most one decode+analysis running.
    private var queueTail: Task<TrackAnalysis?, Never>?

    /// Number of file decodes started. Tests use it to prove deduplication.
    private(set) var decodeCount = 0

    public convenience init(cueStore: CueStore, engine: DualDeckAudioEngine) {
        self.init(cueStore: cueStore,
                  sampleRate: 48_000,
                  decoder: engine.fileDecoder,
                  liveEstimate: { [engine] deck in engine.liveBeatEstimate(for: deck) },
                  liveFrame: { [engine] deck in engine.liveFrameCounter(for: deck) })
        // The engine resets the deck's listener on every load (`resetLiveAnalysis`), so no `liveKeyEnergyReset`
        // is needed here; `trustedKeyEnergy` still refuses a result longer than the audio that has played.
        liveKeyEnergySource = { [engine] deck in engine.liveKeyEnergy(for: deck) }
        captureLatency = { [engine] deck in engine.captureLatencySeconds(for: deck) }
    }

    /// Engine-free initializer (tests, tools). `liveEstimate` / `liveFrame` read a deck's live
    /// beat estimate and the frame clock it is expressed in; `sampleRate` is that clock's rate.
    /// `decoder` reads local files (the Mac package adds an overload that passes its AVFoundation decoder).
    public init(cueStore: CueStore, sampleRate: Double = 48_000,
                decoder: any AudioFileDecoding,
                liveEstimate: @escaping (DeckID) -> LiveBeatEstimate?,
                liveFrame: @escaping (DeckID) -> UInt64) {
        self.cueStore = cueStore
        self.decoder = decoder
        self.engineSampleRate = sampleRate > 0 ? sampleRate : 48_000
        self.liveEstimateSource = liveEstimate
        self.liveFrameSource = liveFrame
    }

    // MARK: - AutopilotAnalysisProviding

    /// Every read below returns the analysis as the user reads the track (M1, M7): the half/double-time
    /// correction (`CueStore.tempoMultiplier`) or, when the user set an exact tempo, that override
    /// (`CueStore.bpmOverride`, absolute: the multiplier is not applied on top), plus the user's mix points
    /// (`songRange`). The STORED analysis and everything compared with it (live confidence, contradiction,
    /// hysteresis) stays raw; only the value handed out is adjusted.
    private func corrected(_ analysis: TrackAnalysis?, for item: QueueItem) -> TrackAnalysis? {
        var out: TrackAnalysis?
        if let override = cueStore.bpmOverride(for: item.trackID) {
            out = analysis?.applyingBPMOverride(override)
        } else {
            out = analysis?.applyingTempoMultiplier(cueStore.tempoMultiplier(for: item.trackID))
        }
        return attachingSongRange(out, for: item)
    }

    /// Fills `songRange` from the track memory: the user's mix-in / mix-out, and, when no mix-in is set, the
    /// lowest-numbered hot cue in the first half of the track as a mix-in hint (plan 1). A stream with no
    /// analysis at all gets a duration-only one carrying the range so its mix points still apply (a local file
    /// without one must stay nil: that is how the autopilot knows to analyse it).
    private func attachingSongRange(_ analysis: TrackAnalysis?, for item: QueueItem) -> TrackAnalysis? {
        let memory = cueStore.memory(for: item.trackID)
        let duration = (analysis?.durationSeconds ?? 0) > 0 ? analysis!.durationSeconds : (item.durationSeconds ?? 0)
        let range = SongRange.resolved(explicit: memory?.songRange, hotCues: memory.map { Array($0.hotCues.values) } ?? [], durationSeconds: duration)
        var out = analysis
        if out == nil, !item.source.isLocal, range != nil {
            out = TrackAnalysis(source: .manual, durationSeconds: duration)
        }
        out?.songRange = range
        return out
    }

    public func cachedAnalysis(for item: QueueItem) -> TrackAnalysis? {
        corrected(storedAnalysis(trackID: item.trackID), for: item)
    }

    public func analyze(_ item: QueueItem) async -> TrackAnalysis? {
        corrected(await analyzeRaw(item), for: item)
    }

    /// "Analyse again" (crate plan §4): ignores the stored and the remembered analysis, decodes the file afresh (in
    /// the same one-at-a-time queue) and replaces what was stored. A stored analysis stays when the file cannot be
    /// decoded. Streams are not decoded (they re-learn while they play): nil for anything but a local file.
    public func analyzeAgain(_ item: QueueItem) async -> TrackAnalysis? {
        corrected(await analyzeRaw(item, force: true), for: item)
    }

    /// Raw (uncorrected) analysis: the stored one, or a fresh decode shared by concurrent callers.
    /// `force` skips the stored result (and the twin check below) and always decodes unless a decode of the same
    /// file is already running, whose result is fresh by definition.
    private func analyzeRaw(_ item: QueueItem, force: Bool = false) async -> TrackAnalysis? {
        if !force, let cached = storedAnalysis(trackID: item.trackID) { return cached }
        guard case .local(let path) = item.source else { return nil }
        let trackID = item.trackID
        if let running = inFlight[trackID] { return await running.value }

        let previous = queueTail
        let store = cueStore
        let title = item.title, artist = item.artist
        let decoder = self.decoder
        let task = Task<TrackAnalysis?, Never> { [weak self] in
            _ = await previous?.value
            // A twin request for the same file may have finished while this one queued.
            if !force, let self, let done = self.storedAnalysis(trackID: trackID) {
                self.inFlight[trackID] = nil
                return done
            }
            self?.decodeCount += 1
            let url = URL(fileURLWithPath: path)
            let result = await Task.detached(priority: .utility) { () -> TrackAnalysis? in
                guard let analysis = Self.decodeAndAnalyze(url: url, decoder: decoder) else { return nil }
                store.setAnalysis(trackID: trackID, title: title, artist: artist, analysis: analysis)
                return analysis
            }.value
            if let self {
                if let result { self.memoryCache[trackID] = result }
                self.inFlight[trackID] = nil
            }
            return result
        }
        inFlight[trackID] = task
        queueTail = task
        return await task.value
    }

    public func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? {
        corrected(rawLiveAnalysisWithKeyEnergy(for: item, on: deck), for: item)
    }

    /// The live grid merge plus the live key and energy (B6). Key and energy are remembered in `CueStore` once
    /// confident (`LiveAnalysisMerge`), onto the STORED analysis only, so a grid that is not yet confident enough
    /// to keep is never persisted by this path. An offline or manual analysis is never changed.
    private func rawLiveAnalysisWithKeyEnergy(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? {
        let base = rawLiveAnalysis(for: item, on: deck)
        if keyEnergyTrackOnDeck[deck] != item.trackID {
            keyEnergyTrackOnDeck[deck] = item.trackID
            if let reset = liveKeyEnergyReset {
                reset(deck)   // a new song: start listening afresh; nothing to merge yet
                return base
            }
        }
        guard let heard = trustedKeyEnergy(on: deck) else { return base }

        // Remember it (stored analysis only).
        let stored = storedAnalysis(trackID: item.trackID)
        if stored == nil || stored?.source == .live {
            let start = stored ?? TrackAnalysis(source: .live, durationSeconds: item.durationSeconds ?? 0)
            let updated = LiveAnalysisMerge.merging(heard, into: start)
            if updated != stored {
                memoryCache[item.trackID] = updated
                cueStore.setAnalysis(trackID: item.trackID, title: item.title, artist: item.artist, analysis: updated)
            }
        }
        // And hand it out with whatever grid the caller already gets.
        let carrier = base ?? TrackAnalysis(source: .live, durationSeconds: item.durationSeconds ?? 0)
        return LiveAnalysisMerge.merging(heard, into: carrier)
    }

    /// The deck's live key/energy result when it is confident and plausibly belongs to the track now loaded:
    /// it cannot be based on more audio than has played (a result left from the previous track, should the
    /// analyzer not have been reset on load, is refused until the new track has played that long).
    private func trustedKeyEnergy(on deck: DeckID) -> LiveKeyEnergyResult? {
        guard let heard = liveKeyEnergySource(deck), LiveAnalysisMerge.isConfident(heard) else { return nil }
        guard let position = trackPositionProvider?(deck), position.isFinite else { return nil }
        let rate = min(2, max(0.25, trackRateProvider?(deck) ?? 1))
        guard heard.analyzedSeconds <= position / rate + Self.keyEnergyPositionSlack else { return nil }
        return heard
    }

    /// Slack (seconds) allowed between the audio a key/energy result is based on and the deck's position.
    nonisolated static let keyEnergyPositionSlack: Double = 5

    /// Live merge on RAW values: the tracker measures the audible tempo (never scaled), and the stored
    /// grid it is compared with is raw too. The result is stored raw.
    private func rawLiveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? {
        let cached = storedAnalysis(trackID: item.trackID)
        guard let estimate = liveEstimateSource(deck),
              let position = trackPositionProvider?(deck),
              let grid = liveGrid(from: estimate, deck: deck, trackSeconds: position) else { return cached }
        if let cached, cached.source == .offline { return vouching(grid, for: cached) }

        // A stored grid at least as confident (an offline grid, or a better live one) wins, except a stored
        // *live* grid whose tempo the tracker now confidently contradicts: the tracker only reports that
        // confidence once its tempo is locked and stable, so the stored one was a wrong early reading.
        // The same goes for one whose beats lie elsewhere (read before the output's delay was known).
        let contradictsStoredLive = cached?.source == .live
            && grid.confidence >= Self.storeLiveGridConfidence
            && cached?.grid.map {
                abs(grid.bpm / $0.bpm - 1) > Self.liveTempoContradiction
                    || Self.beatDistance(grid, $0, at: position) > Self.liveBeatContradiction
            } == true
        if let existing = cached?.grid, existing.confidence >= grid.confidence, !contradictsStoredLive { return cached }

        var merged = cached ?? TrackAnalysis(source: .live,
                                              durationSeconds: item.durationSeconds ?? 0)
        if merged.durationSeconds <= 0, let duration = item.durationSeconds { merged.durationSeconds = duration }
        merged.source = .live
        merged.grid = grid
        merged.phrases = nil   // phrase starts were indexed on the old grid

        let improvement = grid.confidence - (cached?.grid?.confidence ?? 0)
        if grid.confidence >= Self.storeLiveGridConfidence,
           cached?.grid == nil || improvement >= Self.liveGridStoreHysteresis || contradictsStoredLive {
            memoryCache[item.trackID] = merged
            cueStore.setAnalysis(trackID: item.trackID, title: item.title, artist: item.artist, analysis: merged)
        }
        return merged
    }

    /// A live reading and a stored live grid further apart than this (seconds) mean other beats.
    nonisolated static let liveBeatContradiction: Double = 0.06

    /// Seconds between the beats of two grids around `position`.
    nonisolated static func beatDistance(_ a: BeatGrid, _ b: BeatGrid, at position: Double) -> Double {
        guard a.bpm > 0, b.bpm > 0 else { return 0 }
        let beats = a.beatIndex(at: position) - b.beatIndex(at: position)
        return abs(beats - beats.rounded()) * 60 / a.bpm
    }

    /// Keeps what a silent scan measured from a whole streamed song. It counts like the analysis of a file.
    public func adoptScan(_ analysis: TrackAnalysis, trackID: String, title: String, artist: String) {
        guard !trackID.isEmpty else { return }
        var kept = analysis
        kept.source = .offline
        memoryCache[trackID] = kept
        cueStore.setAnalysis(trackID: trackID, title: title, artist: artist, analysis: kept)
    }

    /// Takes back what `adoptScan` kept: the scan heard another recording than the deck plays.
    public func forgetScan(trackID: String) {
        memoryCache[trackID] = nil
        cueStore.forgetSound(trackID: trackID)
    }

    /// What a live reading adds to the analysis of a whole song: nothing while that one is sure of its beats. When it
    /// is not, a confident live reading of the same tempo vouches for it (and its bars and phrases stay); one of
    /// another tempo is handed out in its place, but never stored over it.
    private func vouching(_ grid: BeatGrid, for whole: TrackAnalysis) -> TrackAnalysis {
        guard let own = whole.grid, own.bpm > 0 else {
            guard grid.confidence >= Self.storeLiveGridConfidence else { return whole }
            var merged = whole
            merged.grid = grid
            return merged
        }
        guard own.confidence < BeatGrid.minimumConfidenceForBeatmatch, grid.confidence >= Self.storeLiveGridConfidence else { return whole }
        var merged = whole
        if abs(grid.bpm / own.bpm - 1) <= Self.sameTempo {
            merged.grid?.confidence = grid.confidence
        } else {
            merged.grid = grid
            merged.phrases = nil
        }
        return merged
    }

    /// Relative tempo difference within which a live reading and the whole song's analysis mean the same beats.
    nonisolated static let sameTempo: Double = 0.01

    /// Records loudness measured while a streaming track played (M6), so the next time it is loaded the
    /// autopilot's trim can match it. Merges into the stored analysis (creating a `.live` one when none),
    /// replacing only the loudness. A stored offline (decoded-file) loudness is never overwritten.
    public func recordLiveLoudness(_ info: LoudnessInfo, for item: QueueItem) {
        guard info.integratedLUFS.isFinite, info.integratedLUFS > -70, info.integratedLUFS < 0 else { return }
        let cached = storedAnalysis(trackID: item.trackID)
        if let cached, cached.source == .offline, cached.loudness != nil { return }
        var merged = cached ?? TrackAnalysis(source: .live, durationSeconds: item.durationSeconds ?? 0)
        merged.loudness = info
        memoryCache[item.trackID] = merged
        cueStore.setAnalysis(trackID: item.trackID, title: item.title, artist: item.artist, analysis: merged)
    }

    // MARK: - Cache

    private func storedAnalysis(trackID: String) -> TrackAnalysis? {
        if let hit = memoryCache[trackID] {
            if hit.version == TrackAnalysis.currentVersion { return hit }
            memoryCache[trackID] = nil
        }
        guard let stored = cueStore.analysis(for: trackID),
              stored.version == TrackAnalysis.currentVersion else { return nil }
        memoryCache[trackID] = stored
        return stored
    }

    // MARK: - Live grid

    /// Places a live estimate on the 1.0x track timeline.
    ///
    /// `beatIndexFraction` is the position inside the current beat at the estimate's frame,
    /// so the last beat landed `fraction` of a beat before it. The estimate's frame is
    /// `now - (currentFrame - frame)` on the engine clock, and `trackSeconds` is the deck's
    /// position now. Both are scaled by the playback rate into track time.
    private func liveGrid(from estimate: LiveBeatEstimate, deck: DeckID, trackSeconds: Double) -> BeatGrid? {
        guard estimate.bpm.isFinite, estimate.bpm > 0, trackSeconds.isFinite, trackSeconds >= 0 else { return nil }
        let rate = min(2, max(0.1, trackRateProvider?(deck) ?? 1))
        let trackBPM = estimate.bpm / rate
        let secondsPerBeat = 60.0 / trackBPM
        let phase = estimate.beatPhaseAtFrame
        let fraction = min(max(phase.beatIndexFraction, 0), 1)

        let current = liveFrameSource(deck)
        let framesAgo = current >= phase.frame ? Double(current - phase.frame) : -Double(phase.frame - current)
        // The tracker heard the estimate's frame `captureLatency` after the player reported that moment, so the song
        // time at it lies that much further back (twice as much song at a 2x pre-scan), or ahead when it is negative.
        let latency = captureLatency(deck)
        let secondsAtEstimate = trackSeconds - (framesAgo / engineSampleRate + (latency.isFinite ? latency : 0)) * rate
        let someBeat = secondsAtEstimate - fraction * secondsPerBeat
        var first = someBeat - (someBeat / secondsPerBeat).rounded(.down) * secondsPerBeat
        if first >= secondsPerBeat { first -= secondsPerBeat }
        // The live tracker reports tempo and beat phase only, no downbeat: phase 0 is a placeholder.
        return BeatGrid(bpm: trackBPM, firstBeatSeconds: first, beatsPerBar: 4, downbeatPhase: 0,
                        confidence: estimate.confidence)
    }

    // MARK: - Decode (off the main actor)

    /// Decodes `url` at its native rate into stereo interleaved Float32 and analyzes it.
    /// Returns nil when the file cannot be opened or decoded.
    nonisolated static func decodeAndAnalyze(url: URL, decoder: any AudioFileDecoding) -> TrackAnalysis? {
        let chunkFrames = 16_384
        guard let file = try? decoder.openStream(url: url, chunkFrames: chunkFrames) else { return nil }
        let sampleRate = file.sampleRate
        let channels = file.channelCount
        let totalFrames = file.lengthFrames
        guard channels > 0, sampleRate > 0, totalFrames > 0 else { return nil }

        let duration = Double(totalFrames) / sampleRate
        if duration > maxAnalyzableSeconds {
            return TrackAnalysis(source: .offline, durationSeconds: duration)
        }

        var left = [Float](repeating: 0, count: chunkFrames)
        var right = [Float](repeating: 0, count: chunkFrames)
        var interleaved: [Float] = []
        interleaved.reserveCapacity(Int(totalFrames) * 2)

        do {
            while file.framePosition < totalFrames {
                let remaining = totalFrames - file.framePosition
                let n = try left.withUnsafeMutableBufferPointer { l in
                    try right.withUnsafeMutableBufferPointer { r in
                        try file.read(frameCount: Int(min(Int64(chunkFrames), remaining)),
                                      left: l.baseAddress!, right: r.baseAddress!)
                    }
                }
                if n == 0 { break }
                for i in 0..<n {
                    interleaved.append(left[i])
                    interleaved.append(right[i])
                }
            }
        } catch {
            return nil
        }

        let frames = interleaved.count / 2
        guard frames > 0 else { return nil }
        return TrackAnalyzer.analyze(interleaved: interleaved, frameCount: frames, sampleRate: sampleRate)
    }
}
