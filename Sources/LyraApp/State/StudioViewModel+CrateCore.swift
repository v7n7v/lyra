import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: E2 (wave 1). The view-model side of the crate core: the track index fed from the library,
// history, crates and streaming results; the crates store; analysis on import; and loading / queueing a crate song.
// FROZEN (consumed by U4, U5, U6, L1): `TrackLibraryModel` and its published `index`, `crates`, `importProgress`;
// `searchTracks(_:)`, `mixFitReference(for:)`, `loadCrateTrack(_:on:)`, `queueCrateTrack(_:at:)`,
// `playCrateTrackNext(_:)`, `addToCrate(_:crate:)`, `searchStreamingTracks(_:limit:)`, `analyzeCrateTracksAgain(_:)`.
// FROZEN hooks (called from StudioViewModel.swift, which nobody else edits; E2 fills the bodies in wave 1, U6 may in
// wave 2): `crateCoreDidStart()`, `crateCoreDidAddLocalFiles(_:)`, `crateCoreDeckLoadWillBegin(_:)`,
// `crateCoreDeckLoadDidFinish(_:)`, `crateCoreWillShutdown()`.
// Import analysis uses the app's one waveform cache and analyzer: pass `waveforms.cache` and `waveforms.analyzer`
// (E3's `WaveformLibraryModel`) to `LibraryImportAnalyzer(analysis:waveforms:cache:)`; never create another
// `WaveformDiskCache`.
// Scaffold placeholders: the index is empty until E2 feeds it; loading and queueing forward to today's loaders; the
// hooks, the streaming search and "analyse again" do nothing.

/// Track index, crates and import analysis (E2 adds members here, never in StudioViewModel.swift).
@MainActor
public final class TrackLibraryModel: ObservableObject {
    @Published public internal(set) var index = TrackIndex()
    /// The crates (playlists). Placeholder: in memory only (E2 adds the JSON file).
    public let crates = CrateStore(storageURL: nil)
    @Published public internal(set) var importProgress: ImportAnalysisProgress = .idle

    public init() {}
}

extension StudioViewModel {
    // MARK: Lifecycle, import and deck-load hooks (FROZEN call sites in StudioViewModel.swift)

    /// Called once, at the end of `start()`: the engine runs, `history` is loaded and the autopilot is configured.
    /// E2: subscribe to `$history` and `$localLibraryFiles`, seed `trackLibrary.index`, open the crates file.
    /// Placeholder: nothing.
    func crateCoreDidStart() {}

    /// Called at the end of `addLocalFiles(_:)` with only the files that call added (never empty; already in
    /// `localLibraryFiles`, in discovery order). Also reached by the tutorial's sample files.
    /// E2: index them and queue analysis on import. Placeholder: nothing.
    func crateCoreDidAddLocalFiles(_ urls: [URL]) {}

    /// A deck load begins: local files (manual and autopilot) in `resetDeckForLocalLoad`; YouTube / streaming
    /// services at the start of `loadYouTubeTrack` / `loadStreamTrack` (after their ID checks).
    /// Every call is balanced by exactly one `crateCoreDeckLoadDidFinish(_:)` for the same deck, but loads can
    /// overlap (a newer load may begin on a deck before the older decode returns as superseded): count, don't toggle.
    /// E2: pause analysis on import while any load is in flight. Placeholder: nothing.
    func crateCoreDeckLoadWillBegin(_ deck: DeckID) {}

    /// A deck load ended: local files when `decodeAndPublishLocal` returns (loaded, superseded or failed); streams
    /// right after the load is handed to the deck helper (the helper's own buffering is not tracked).
    /// E2: resume analysis when nothing is in flight. Placeholder: nothing.
    func crateCoreDeckLoadDidFinish(_ deck: DeckID) {}

    /// Called from `shutdown()` before the engine stops. E2: flush a pending crates write, cancel import analysis.
    /// Placeholder: nothing.
    func crateCoreWillShutdown() {}

    // MARK: Search, load and queue

    /// Searches everything (library, history, crates; streaming results arrive through E2's resolvers).
    public func searchTracks(_ query: TrackSearchQuery) -> [TrackSearchResult] {
        trackLibrary.index.search(query, reference: mixFitReference(for: nil))
    }

    /// Streaming results for the one search (U5 calls it; the caller debounces and cancels stale calls).
    /// E2: route through the app's existing `YouTubeMusicResolver` (no second hidden page), validate IDs, cap text
    /// and `limit`, score the fit with `mixFitReference(for:)`; return [] when unavailable or on failure.
    /// Placeholder: no results.
    public func searchStreamingTracks(_ text: String, limit: Int) async -> [TrackSearchResult] {
        []
    }

    /// "Analyse again" from the song table's context menu (U6 calls it). E2: bypass the cached analysis and the
    /// cached waveform of each song and re-enqueue it at low priority (local files; streams re-learn as they play).
    /// Placeholder: nothing.
    public func analyzeCrateTracksAgain(_ tracks: [CrateTrackDrag]) {}

    /// The song `deck` plays (or the on-air deck when nil), as MixFit sees it. Nil when nothing plays.
    public func mixFitReference(for deck: DeckID?) -> MixFitTrack? {
        guard let deck = deck ?? onAirDeckForKeys else { return nil }
        let analysis = deckAnalysis[deck]
        return MixFitTrack(bpm: effectiveBPM(deck), key: analysis?.key, energy: analysis?.energy.map { $0.score / 10 })
    }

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

    /// Adds a crate song to Up next at `index` (nil = end).
    public func queueCrateTrack(_ track: CrateTrackDrag, at index: Int?) {
        QueueIntake.add([track.queueItem], to: self)
    }

    /// Plays a crate song next (⇧Return). Placeholder: adds it to the end, like Return.
    public func playCrateTrackNext(_ track: CrateTrackDrag) {
        queueCrateTrack(track, at: nil)
    }

    /// Adds songs to a crate.
    public func addToCrate(_ tracks: [CrateTrackDrag], crate: UUID) {
        let refs = tracks.map {
            CrateTrackRef(source: $0.source, title: $0.title, artist: $0.artist,
                          durationSeconds: $0.durationSeconds, artworkURL: $0.artworkURL)
        }
        trackLibrary.crates.add(refs, to: crate, at: nil)
    }
}
