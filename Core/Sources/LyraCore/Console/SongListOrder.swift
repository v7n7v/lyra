import Foundation

/// The order of a search's rows: the user's own songs, then what YouTube Music found.
///
/// A found song becomes one of the user's own once it is queued or played. It keeps its place all the same: were it to move
/// to the top, the next press would land on another song.
public enum SongListOrder {
    /// `found`: what YouTube Music answered, without the songs that were the user's own at that moment.
    public static func keepingPlaces(local: [TrackSearchResult], found: [TrackSearchResult]) -> [TrackSearchResult] {
        guard !found.isEmpty else { return CrateSearchRules.merged(local: local, streaming: []) }
        let foundIDs = Set(found.map(\.id))
        // What Lyra has learned about the song since then (tempo, key, last played) shows in its row.
        let known = Dictionary(local.lazy.filter { foundIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CrateSearchRules.merged(local: local.filter { !foundIDs.contains($0.id) }, streaming: found.map { known[$0.id] ?? $0 })
    }
}
