import Foundation

// Overhaul ownership: E1 (wave 1). Where the continuation finds streaming songs of a genre when the library and the
// history cannot fill the queue (only with an AI key): the same sources a set uses, the genre's Last.fm chart tags
// and the app's one YouTube Music resolver. The songs then pass the same genre gate and ranker as a set.

/// Streaming songs for a genre (`AIDJContinuationEngine` asks; it never reaches the network itself).
@MainActor
public protocol AIDJContinuationStreamSourcing: AnyObject {
    /// Up to `limit` resolved songs of `genre`, best known first. `excluding` holds `AIDJText.key` forms of
    /// "artist|title" for songs that must not be offered (so a repeat call does not resolve the same chart again).
    func candidates(genre: AIDJGenre, profile: GenreProfile, limit: Int, excluding: Set<String>) async -> [TrackCandidate]
}

/// The set machinery's sources behind the protocol: `PopularityProviding.topTracks` and `SongResolving`.
@MainActor
public final class AIDJDependencyStreamSource: AIDJContinuationStreamSourcing {
    private let popularity: any PopularityProviding
    private let resolver: any SongResolving
    /// Most songs looked up per call (each is a hidden-page search).
    public static let maxLookups = 14

    public init(popularity: any PopularityProviding, resolver: any SongResolving) {
        self.popularity = popularity
        self.resolver = resolver
    }

    public func candidates(genre: AIDJGenre, profile: GenreProfile, limit: Int, excluding: Set<String>) async -> [TrackCandidate] {
        guard limit > 0 else { return [] }
        var queries: [SongQuery] = []
        var seen = excluding
        for tag in profile.seedTags.prefix(3) {
            if Task.isCancelled { return [] }
            for query in await popularity.topTracks(tag: tag, limit: 50) {
                let key = Self.key(artist: query.artist, title: query.title)
                if seen.insert(key).inserted { queries.append(query) }
            }
            if queries.count >= Self.maxLookups { break }
        }
        var found: [TrackCandidate] = []
        var foundIDs = Set<String>()
        for query in queries.prefix(Self.maxLookups) {
            if Task.isCancelled || found.count >= limit { break }
            guard let resolved = try? await resolver.resolve(query),
                  var clean = AIDJSessionController.sanitized(resolved),
                  foundIDs.insert(clean.videoID).inserted else { continue }
            // The query came from this genre's own chart tags: the rule-based check may trust that.
            clean.tags.append("genre:" + genre.rawValue)
            found.append(clean)
        }
        return found
    }

    /// The comparison key of one song for `excluding`.
    public static func key(artist: String, title: String) -> String {
        AIDJText.key(artist) + "|" + AIDJText.key(title)
    }
}
