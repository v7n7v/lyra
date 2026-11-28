import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: E2 (wave 1). The view-model side of the crate core: the track index fed from the library,
// history, crates and streaming results; the crates store; analysis on import; and loading / queueing a crate song.
// FROZEN (consumed by U4, U5, U6, L1): `TrackLibraryModel` and its published `index`, `crates`, `importProgress`;
// `searchTracks(_:)`, `mixFitReference(for:)`, `loadCrateTrack(_:on:)`, `queueCrateTrack(_:at:)`,
// `playCrateTrackNext(_:)`, `addToCrate(_:crate:)`.
// Scaffold placeholders: the index is empty until E2 feeds it; loading and queueing forward to today's loaders.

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
    /// Searches everything (library, history, crates; streaming results arrive through E2's resolvers).
    public func searchTracks(_ query: TrackSearchQuery) -> [TrackSearchResult] {
        trackLibrary.index.search(query, reference: mixFitReference(for: nil))
    }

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
