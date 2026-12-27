import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: E2 (wave 1). The view-model side of the crate core: the track index fed from the library,
// history, crates, the queue and streaming results; the crates store; analysis on import; and loading / queueing a
// crate song.
// FROZEN (consumed by U4, U5, U6, L1): `TrackLibraryModel` and its published `index`, `crates`, `importProgress`;
// `searchTracks(_:)`, `mixFitReference(for:)`, `loadCrateTrack(_:on:)`, `queueCrateTrack(_:at:)`,
// `playCrateTrackNext(_:)`, `addToCrate(_:crate:)`, `searchStreamingTracks(_:limit:)`, `analyzeCrateTracksAgain(_:)`.
// FROZEN hooks (called from StudioViewModel.swift, which nobody else edits; E2 fills the bodies in wave 1, U6 may in
// wave 2): `crateCoreDidStart()`, `crateCoreDidAddLocalFiles(_:)`, `crateCoreDeckLoadWillBegin(_:)`,
// `crateCoreDeckLoadDidFinish(_:)`, `crateCoreWillShutdown()`.
// Import analysis uses the app's one waveform cache and analyzer: `waveforms.cache` and `waveforms.analyzer`
// (E3's `WaveformLibraryModel`) go to `LibraryImportAnalyzer(analysis:waveforms:cache:)`; there is no other
// `WaveformDiskCache`.
//
// What feeds the index (one record per song, keyed by `source.trackID`):
//  - local files: `crateCoreDidAddLocalFiles` (file name and CueStore memory at once, then the file's tags and the
//    analysis as the importer produces them);
//  - history: the CueStore memories of every song ever played (off the main actor at start), then `history`;
//  - crates and the queue: every song they hold, kept only while something references it (it is not "in the
//    library" just because it is queued);
//  - a loaded deck's analysis, as it arrives.
// Streaming search results are NOT kept in the index: `searchStreamingTracks` returns them (tagged YT) and drops the
// ones the local search already shows.
// Indexing and analysis never block a load: the work is chunked across run-loop turns and the analyzer pauses while
// any deck load is in flight.

/// Track index, crates and import analysis (E2 adds members here, never in StudioViewModel.swift).
@MainActor
public final class TrackLibraryModel: ObservableObject {
    @Published public internal(set) var index = TrackIndex()
    /// The crates (playlists), saved to Application Support/Lyra/crates.json.
    public let crates: CrateStore
    @Published public internal(set) var importProgress: ImportAnalysisProgress = .idle
    /// What the streaming half of the one search is doing ("YouTube Music results unavailable").
    @Published public internal(set) var streamingStatus: StreamingSearchStatus = .idle

    // Bookkeeping for the view-model extension (internal).
    var importAnalyzer: LibraryImportAnalyzer?
    var loadsInFlight = 0
    var hasStarted = false
    /// Songs in the index only because a crate or the queue holds them.
    var referencedOnlyIDs: Set<String> = []
    var streamingGeneration = 0
    var streamingMemo: [String: (at: Date, records: [TrackRecord])] = [:]
    var cancellables = Set<AnyCancellable>()

    /// `cratesURL` is where crates are kept; nil keeps them in memory only (the default is the real file).
    public init(cratesURL: URL? = LyraPaths.applicationSupport.appendingPathComponent("crates.json")) {
        crates = CrateStore(storageURL: cratesURL)
    }

    /// The songs of a crate, in crate order, as records (a song the index does not know is built from its reference).
    public func records(inCrate id: UUID) -> [TrackRecord] {
        guard let crate = crates.crate(withID: id) else { return [] }
        return crate.tracks.map { index.record(id: $0.source.trackID) ?? TrackRecordBuilder.crateRecord($0) }
    }
}

extension StudioViewModel {
    // MARK: Lifecycle, import and deck-load hooks (FROZEN call sites in StudioViewModel.swift)

    /// Called once, at the end of `start()`: the engine runs, `history` is loaded and the autopilot is configured.
    /// Seeds the index (crates, played songs, history), creates the import analyzer, and keeps the index current
    /// as history, crates, the queue and the decks' analysis change.
    func crateCoreDidStart() {
        let library = trackLibrary
        guard !library.hasStarted else { return }
        library.hasStarted = true

        let analyzer = LibraryImportAnalyzer(analysis: analysisService, waveforms: waveforms.analyzer, cache: waveforms.cache)
        analyzer.onProgress = { [weak library] progress in library?.importProgress = progress }
        analyzer.onTagsRead = { [weak self] batch in self?.crateCoreDidReadTags(batch) }
        analyzer.onRecordAnalyzed = { [weak self] url, analysis, waveform in
            self?.crateCoreDidAnalyze(url: url, analysis: analysis, waveform: waveform)
        }
        if library.loadsInFlight > 0 { analyzer.pause() }
        library.importAnalyzer = analyzer

        crateCoreSeedFromMemories()
        crateCoreIngestHistory(history)
        crateCoreSyncReferencedSongs()

        $history
            .dropFirst()
            .sink { [weak self] entries in self?.crateCoreIngestHistory(entries) }
            .store(in: &library.cancellables)
        // After a moment of quiet, so the published values have settled by the time they are read.
        $deckAnalysis
            .dropFirst()
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.crateCoreRefreshLoadedDecks() }
            .store(in: &library.cancellables)
        // A deck finished reading or analysing a local file's waveform (it is in the one cache now): the song's row
        // says so, and its mini waveform is looked up again at once instead of after the miss interval.
        for deckPublisher in [$deckA, $deckB] {
            deckPublisher
                .map { CrateDeckWaveformMark(trackID: $0.track?.id, hasWaveform: $0.waveform != nil) }
                .removeDuplicates()
                .filter(\.hasWaveform)
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.crateCoreMarkDeckWaveforms() }
                .store(in: &library.cancellables)
        }
        library.crates.$crates
            .dropFirst()
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.crateCoreSyncReferencedSongs() }
            .store(in: &library.cancellables)
        queue.$items
            .dropFirst()
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.crateCoreSyncReferencedSongs() }
            .store(in: &library.cancellables)
    }

    /// Called at the end of `addLocalFiles(_:)` with only the files that call added (never empty; already in
    /// `localLibraryFiles`, in discovery order). Also reached by the tutorial's sample files.
    /// Indexes them at once (file name and what the CueStore already knows) and queues their analysis.
    func crateCoreDidAddLocalFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let library = trackLibrary
        let known = cueStore
        let records = urls.map { url -> TrackRecord in
            let memory = known.memory(for: url.path)
            return TrackRecordBuilder.localRecord(path: url.path, tags: nil, analysis: Self.currentAnalysis(memory),
                                                  memory: memory, hasWaveform: memory?.hasLearnedWaveform ?? false)
        }
        crateCoreIngest(records, authoritative: true)
        library.importAnalyzer?.enqueue(urls)
    }

    /// A deck load begins: local files (manual and autopilot) in `resetDeckForLocalLoad`; YouTube / streaming
    /// services at the start of `loadYouTubeTrack` / `loadStreamTrack` (after their ID checks).
    /// Every call is balanced by exactly one `crateCoreDeckLoadDidFinish(_:)` for the same deck, but loads can
    /// overlap (a newer load may begin on a deck before the older decode returns as superseded): count, don't toggle.
    /// Pauses analysis on import while any load is in flight.
    func crateCoreDeckLoadWillBegin(_ deck: DeckID) {
        let library = trackLibrary
        library.loadsInFlight += 1
        library.importAnalyzer?.pause()
    }

    /// A deck load ended: local files when `decodeAndPublishLocal` returns (loaded, superseded or failed); streams
    /// right after the load is handed to the deck helper (the helper's own buffering is not tracked).
    /// Resumes analysis when nothing is in flight.
    func crateCoreDeckLoadDidFinish(_ deck: DeckID) {
        let library = trackLibrary
        library.loadsInFlight = max(0, library.loadsInFlight - 1)
        if library.loadsInFlight == 0 { library.importAnalyzer?.resume() }
    }

    /// Called from `shutdown()` before the engine stops: stops import analysis and writes the crates file now.
    func crateCoreWillShutdown() {
        trackLibrary.importAnalyzer?.cancelAll()
        trackLibrary.crates.flush()
    }

    // MARK: Feeding the index

    /// The stored analysis when it is of the current version (an older one is recomputed by the importer).
    static func currentAnalysis(_ memory: TrackMemory?) -> TrackAnalysis? {
        guard let analysis = memory?.analysis, analysis.version == TrackAnalysis.currentVersion else { return nil }
        return analysis
    }

    /// Puts records into the index, in chunks across run-loop turns when there are many (a folder of thousands of
    /// files must not hold the interface). Every record merges with what the index already knows (`TrackRecordBuilder.
    /// merging`); `authoritative` ones come from the library itself, so they are no longer "only held by a crate".
    func crateCoreIngest(_ records: [TrackRecord], authoritative: Bool) {
        let chunk = 400
        guard records.count > chunk else {
            crateCoreApply(records, authoritative: authoritative)
            return
        }
        Task { @MainActor [weak self] in
            var start = 0
            while start < records.count {
                guard let self else { return }
                self.crateCoreApply(Array(records[start..<min(start + chunk, records.count)]), authoritative: authoritative)
                start += chunk
                await Task.yield()
            }
        }
    }

    private func crateCoreApply(_ records: [TrackRecord], authoritative: Bool) {
        let library = trackLibrary
        let batch = records.map { TrackRecordBuilder.merging(library.index.record(id: $0.id), with: $0) }
        library.index.upsert(batch)
        // Library and history songs are known in their own right: they stay when a crate lets go.
        for record in records where authoritative || record.origin == .history {
            library.referencedOnlyIDs.remove(record.id)
        }
    }

    /// Every song the user has ever played (CueStore memories), read off the main actor, then merged in.
    private func crateCoreSeedFromMemories() {
        let store = cueStore
        Task { @MainActor [weak self] in
            let records = await Task.detached(priority: .utility) { () -> [TrackRecord] in
                let fm = FileManager.default
                return store.allTrackMemories().compactMap { memory -> TrackRecord? in
                    guard let record = TrackRecordBuilder.memoryRecord(memory),
                          !TutorialSampleLibrary.isSample(title: record.title, artist: record.artist) else { return nil }
                    // A file that is gone is not a song to offer.
                    if case .local(let path) = record.source, !fm.fileExists(atPath: path) { return nil }
                    return record
                }
            }.value
            self?.crateCoreIngest(records, authoritative: false)
        }
    }

    /// History entries (newest first), merged in with the CueStore memory of each song.
    private func crateCoreIngestHistory(_ entries: [MixHistoryEntry]) {
        var seen = Set<String>()
        var records: [TrackRecord] = []
        for entry in entries where seen.insert(entry.track.id).inserted {
            if let record = TrackRecordBuilder.historyRecord(entry, memory: cueStore.memory(for: entry.track.id)) {
                records.append(record)
            }
        }
        crateCoreIngest(records, authoritative: false)
    }

    /// Tags of a batch of imported files: real titles, artists, lengths and genres replace the file-name guesses.
    private func crateCoreDidReadTags(_ batch: [(url: URL, tags: LocalTrackTags)]) {
        let library = trackLibrary
        let records = batch.compactMap { entry -> TrackRecord? in
            // Only songs that are still in the library (the user may have cleared the import meanwhile).
            guard let existing = library.index.record(id: entry.url.path) else { return nil }
            let memory = cueStore.memory(for: entry.url.path)
            return TrackRecordBuilder.localRecord(path: entry.url.path, tags: entry.tags,
                                                  analysis: Self.currentAnalysis(memory), memory: memory,
                                                  hasWaveform: existing.hasWaveform)
        }
        guard !records.isEmpty else { return }
        crateCoreApply(records, authoritative: true)
    }

    /// The importer finished a file: tempo, key, energy and the waveform flag reach the index.
    private func crateCoreDidAnalyze(url: URL, analysis: TrackAnalysis?, waveform: WaveformData?) {
        let library = trackLibrary
        guard let existing = library.index.record(id: url.path) else { return }
        let refreshed = TrackRecordBuilder.refreshed(existing, analysis: analysis, memory: cueStore.memory(for: url.path),
                                                     hasWaveform: waveform == nil ? nil : true, analysisIsCorrected: true)
        if refreshed != existing { library.index.upsert([refreshed]) }
    }

    /// The songs on the decks got their analysis (key, tempo, energy): refresh their records.
    private func crateCoreRefreshLoadedDecks() {
        let library = trackLibrary
        var refreshed: [TrackRecord] = []
        for deck in DeckID.allCases {
            guard let id = deckState(deck).track?.id, let analysis = deckAnalysis[deck],
                  let existing = library.index.record(id: id) else { continue }
            let record = TrackRecordBuilder.refreshed(existing, analysis: analysis, memory: cueStore.memory(for: id),
                                                      hasWaveform: nil, analysisIsCorrected: true)
            if record != existing { refreshed.append(record) }
        }
        if !refreshed.isEmpty { library.index.upsert(refreshed) }
    }

    /// The local files on the decks whose full waveform is ready: their records say a waveform exists, so the song
    /// table's mini waveform reads it from the cache (the deck stored it there under the file's key).
    private func crateCoreMarkDeckWaveforms() {
        let library = trackLibrary
        var marked: [TrackRecord] = []
        for deck in DeckID.allCases {
            let state = deckState(deck)
            guard state.waveform != nil, let id = state.track?.id, var record = library.index.record(id: id),
                  !record.hasWaveform, case .local = record.source else { continue }
            record.hasWaveform = true
            marked.append(record)
        }
        if !marked.isEmpty { library.index.upsert(marked) }
    }

    /// Makes sure every song in a crate or the queue is searchable, and lets go of the ones nothing holds any more.
    private func crateCoreSyncReferencedSongs() {
        let library = trackLibrary
        var referenced = Set<String>()
        var fresh: [TrackRecord] = []
        func visit(_ ref: CrateTrackRef) {
            let id = ref.source.trackID
            guard referenced.insert(id).inserted, library.index.record(id: id) == nil else { return }
            fresh.append(TrackRecordBuilder.crateRecord(ref, memory: cueStore.memory(for: id)))
        }
        for crate in library.crates.crates { for ref in crate.tracks { visit(ref) } }
        for item in queue.items {
            visit(CrateTrackRef(source: item.source, title: item.title, artist: item.artist,
                                durationSeconds: item.durationSeconds, artworkURL: item.artworkURL))
        }
        if !fresh.isEmpty {
            library.index.upsert(fresh)
            library.referencedOnlyIDs.formUnion(fresh.map(\.id))
        }
        let gone = library.referencedOnlyIDs.subtracting(referenced)
        if !gone.isEmpty {
            library.index.remove(ids: gone)
            library.referencedOnlyIDs.subtract(gone)
        }
    }

    // MARK: Search

    /// Searches everything (library, history, crates and the queue; streaming results come from
    /// `searchStreamingTracks`). The fit lights and the best-fit sort compare with the playing song, or with the
    /// deck the "Fits deck" chip names; a chip for a deck with nothing loaded is ignored.
    public func searchTracks(_ query: TrackSearchQuery) -> [TrackSearchResult] {
        trackLibrary.index.search(query, reference: mixFitReference(for: query.filters.fitsDeck))
    }

    /// The same search inside one sidebar source: the library, history (newest first), a crate (its own order),
    /// Up next, the AI DJ's picks, a watched folder. A streaming source has no local songs (its site is shown).
    public func searchTracks(_ query: TrackSearchQuery, in source: CrateSource) -> [TrackSearchResult] {
        crateListJob(query: query, source: source).results()
    }

    /// Everything one build of a song list needs, copied as values (the index is copy-on-write), so the search and
    /// the row build can run off the main actor (`CrateListJob.rows()`).
    public func crateListJob(query: TrackSearchQuery, source: CrateSource, now: Date = Date()) -> CrateListJob {
        let library = trackLibrary
        var job = CrateListJob(index: library.index, source: source, query: query,
                               reference: mixFitReference(for: query.filters.fitsDeck), context: crateTableContext(now: now))
        switch source {
        case .library, .folder:
            job.referencedOnly = library.referencedOnlyIDs
        case .upNext:
            job.upcomingIDs = queue.upcoming.map(\.trackID)
        case .aiDJPicks:
            job.autoAddedIDs = queue.upcoming.filter { queue.isAutoAdded($0.id) }.map(\.trackID)
        case .crate(let id):
            job.crateTrackIDs = library.crates.crate(withID: id)?.tracks.map { $0.source.trackID } ?? []
        case .searchEverything, .history, .streaming, .sounds:
            break
        }
        return job
    }

    /// Streaming results for the one search (U5 calls it; the caller debounces and cancels stale calls). Goes
    /// through the app's existing `YouTubeMusicResolver` (the AI DJ's; no second hidden page). The rows are page data:
    /// IDs are validated, text and count are capped, songs the local search already shows are left out, and the fit
    /// is scored with `mixFitReference(for:)`. Returns [] when unavailable or on failure and says so in
    /// `trackLibrary.streamingStatus`. A cancelled call returns [] and leaves the status alone.
    public func searchStreamingTracks(_ text: String, limit: Int) async -> [TrackSearchResult] {
        let library = trackLibrary
        // A pasted link: its video is looked up by ID, and is listed even when YouTube Music doesn't find it.
        let link = YouTubeLink.videoID(in: text)
        let query = link ?? StreamingCrateSearch.cleanQuery(text)
        let memoKey = link.map { "link:" + $0 } ?? query.lowercased()
        guard !query.isEmpty, limit > 0 else {
            library.streamingGeneration += 1
            library.streamingStatus = .idle
            return []
        }
        library.streamingGeneration += 1
        let generation = library.streamingGeneration

        let memo = library.streamingMemo[memoKey]
        var found: [TrackRecord]
        if let memo, Date().timeIntervalSince(memo.at) < 300 {
            found = memo.records
        } else {
            guard let resolver = crateStreamingResolver() else {
                library.streamingStatus = .unavailable
                return []
            }
            library.streamingStatus = .searching
            let outcome = await StreamingCrateSearch.run([YouTubeMusicCrateSearch(resolver: resolver)], text: query,
                                                         limit: min(limit, StreamingCrateSearch.maxResults))
            if generation != library.streamingGeneration { return [] }
            if Task.isCancelled {
                // Cancelled with nothing newer started (empty text, the crate closed): do not stay on "searching".
                library.streamingStatus = .idle
                return []
            }
            if outcome.unavailable && outcome.records.isEmpty && link == nil {
                library.streamingStatus = .unavailable
                return []
            }
            found = link.map { [YouTubeLink.song($0, among: outcome.records)] } ?? outcome.records
            if library.streamingMemo.count >= 12,
               let oldest = library.streamingMemo.min(by: { $0.value.at < $1.value.at })?.key {
                library.streamingMemo[oldest] = nil
            }
            library.streamingMemo[memoKey] = (Date(), found)
        }
        if generation != library.streamingGeneration { return [] }

        // Songs the local search already lists (history, crates) are not shown twice; the rest use what the index
        // knows about them (tempo, key) so their fit can be scored.
        let local = Set(library.index.search(TrackSearchQuery(text: query)).map(\.id))
        let reference = mixFitReference(for: nil)
        let results = found.prefix(limit).compactMap { record -> TrackSearchResult? in
            guard !local.contains(record.id) else { return nil }
            let known = library.index.record(id: record.id).map { TrackRecordBuilder.merging($0, with: record) } ?? record
            let fit = reference.map {
                MixFit.evaluate(MixFitTrack(bpm: known.bpm, key: known.key, energy: known.energy), against: $0)
            }
            return TrackSearchResult(record: known, matchScore: 0.5, fit: fit)
        }
        library.streamingStatus = .ready(count: results.count)
        return results
    }

    /// The AI DJ session's YouTube Music resolver: the app's one hidden search page.
    private func crateStreamingResolver() -> YouTubeMusicResolver? {
        aiDJSession.dependencies.resolver as? YouTubeMusicResolver
    }

    /// "Analyse again" from the song table's context menu (U6 calls it): the cached analysis and the cached
    /// waveform of each local file are ignored and replaced, at low priority, after anything already waiting.
    /// Streams re-learn their waveform while they play, so they are skipped.
    public func analyzeCrateTracksAgain(_ tracks: [CrateTrackDrag]) {
        let urls = tracks.compactMap { track -> URL? in
            guard case .local(let path) = track.source, CrateStore.isValid(track.source) else { return nil }
            return URL(fileURLWithPath: path)
        }
        guard !urls.isEmpty, let analyzer = trackLibrary.importAnalyzer else { return }
        analyzer.analyzeAgain(urls)
        statusMessage = urls.count == 1 ? "Measuring again: \(urls[0].deletingPathExtension().lastPathComponent)"
                                        : "Measuring \(urls.count) songs again"
    }

    /// The song `deck` plays (or the on-air deck when nil), as MixFit sees it. Nil when that deck has nothing loaded
    /// or nothing is known about its song yet.
    public func mixFitReference(for deck: DeckID?) -> MixFitTrack? {
        guard let deck = deck ?? onAirDeckForKeys, deckState(deck).track != nil else { return nil }
        let analysis = deckAnalysis[deck]
        let reference = MixFitTrack(bpm: effectiveBPM(deck), key: analysis?.key,
                                    energy: analysis?.energy.map { MixFit.energy(fromScore: $0.score) })
        return reference.bpm == nil && reference.key == nil && reference.energy == nil ? nil : reference
    }

    // MARK: Load and queue

    /// Loads a crate song on `deck` (a drop on a lane, the A / B row keys, 1 / 2).
    public func loadCrateTrack(_ track: CrateTrackDrag, on deck: DeckID) {
        switch track.source {
        case .local(let path):
            loadLocalFile(deck: deck, url: URL(fileURLWithPath: path))
        case .youtube(let videoID):
            loadYouTubeTrack(deck: deck, videoID: videoID, title: track.title, artist: track.artist, artworkURL: track.artworkURL)
        case .stream(let service, let trackID):
            loadStreamTrack(deck: deck, service: service, trackID: trackID, title: track.title,
                            artist: track.artist, artworkURL: track.artworkURL)
        }
    }

    /// Adds a crate song to Up next. `index` is a position in the queue's list (nil = end); a song that is already
    /// waiting is not added twice.
    public func queueCrateTrack(_ track: CrateTrackDrag, at index: Int?) {
        let item = track.queueItem
        guard CrateStore.isValid(item.source) else { return }
        if queue.isUpcoming(trackID: item.trackID) {
            statusMessage = "Already in Up next"
            return
        }
        guard queue.items.count < QueueIntake.maxQueueSize else {
            statusMessage = "Up next is full"
            return
        }
        queue.insert([item], at: index ?? queue.items.count)
        reportTutorial(.queued)
        statusMessage = "Up next: \(item.title)"
    }

    /// Plays a crate song next (⇧Return): it goes in front of everything still waiting. A song that is already
    /// waiting moves up instead of being added twice.
    public func playCrateTrackNext(_ track: CrateTrackDrag) {
        let item = track.queueItem
        guard CrateStore.isValid(item.source) else { return }
        let target = queue.playNextIndex(after: [])
        if let existing = queue.items.firstIndex(where: { $0.trackID == item.trackID && !queue.isPlayed($0.id) }) {
            if existing != target { queue.move(fromOffsets: IndexSet(integer: existing), toOffset: target) }
            statusMessage = "Playing next: \(item.title)"
            return
        }
        guard queue.items.count < QueueIntake.maxQueueSize else {
            statusMessage = "Up next is full"
            return
        }
        queue.insert([item], at: target)
        reportTutorial(.queued)
        statusMessage = "Playing next: \(item.title)"
    }

    /// Adds songs to a crate (songs it already holds are skipped).
    public func addToCrate(_ tracks: [CrateTrackDrag], crate: UUID) {
        guard let before = trackLibrary.crates.crate(withID: crate) else { return }
        let refs = tracks.map {
            CrateTrackRef(source: $0.source, title: $0.title, artist: $0.artist,
                          durationSeconds: $0.durationSeconds, artworkURL: $0.artworkURL)
        }
        trackLibrary.crates.add(refs, to: crate, at: nil)
        let added = (trackLibrary.crates.crate(withID: crate)?.tracks.count ?? before.tracks.count) - before.tracks.count
        statusMessage = added > 0 ? "Added \(added) to \(before.name)" : "Already in \(before.name)"
    }

    /// Makes a crate and puts songs in it (the "New crate…" entry of the Add to crate menu).
    @discardableResult
    public func createCrate(named name: String, adding tracks: [CrateTrackDrag] = []) -> Crate {
        let crate = trackLibrary.crates.create(name: name)
        if !tracks.isEmpty { addToCrate(tracks, crate: crate.id) }
        return crate
    }
}

// MARK: - Song table support (U6)

extension StudioViewModel {
    /// The deck a double-click or Return on a song table row loads: the deck that is not playing, never the live one
    /// (`SongTableDeckChoice`).
    public func crateDeckToLoad() -> DeckID {
        let (gainA, gainB) = CrossfaderMath.gains(position: masterParams.crossfader, curve: masterParams.crossfaderCurve)
        let a = deckState(.a), b = deckState(.b)
        return SongTableDeckChoice.deckToLoad(
            playingA: a.isPlaying, playingB: b.isPlaying, loadedA: a.track != nil, loadedB: b.track != nil,
            gainA: Double(gainA * a.params.channelFader), gainB: Double(gainB * b.params.channelFader)
        )
    }

    /// Which songs are on the decks and which were already played from the queue (the table's ON A / ON B tags,
    /// deck edges and dimmed rows).
    public func crateTableContext(now: Date = Date()) -> SongTableContext {
        var loaded: [DeckID: String] = [:]
        for deck in DeckID.allCases {
            if let id = deckState(deck).track?.id, !id.isEmpty { loaded[deck] = id }
        }
        var played = Set<String>()
        for item in queue.items where queue.isPlayed(item.id) { played.insert(item.trackID) }
        return SongTableContext(loadedDecks: loaded, playedTrackIDs: played, now: now)
    }

    /// What changes the table's rows besides the index: the songs on the decks, what was played, and the playing
    /// song's tempo, key and energy. `CrateListRefreshPolicy` rebuilds at once for the first three and waits for the
    /// tempo to settle for the last.
    public func crateListSignature() -> CrateListSignature {
        var hasher = Hasher()
        for deck in DeckID.allCases {
            hasher.combine(deckState(deck).track?.id)
        }
        hasher.combine(queue.items.reduce(0) { $0 + (queue.isPlayed($1.id) ? 1 : 0) })
        hasher.combine(history.first?.id)
        return CrateListSignature(structure: hasher.finalize(), reference: mixFitReference(for: nil))
    }
}

/// The song on a deck and whether its full waveform is ready (what the crate watches on the decks).
private struct CrateDeckWaveformMark: Equatable {
    var trackID: String?
    var hasWaveform: Bool
}
