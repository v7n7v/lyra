import Foundation

/// What a streaming site's player writes under the song's title.
public enum StreamByline {
    /// The artist in YouTube Music's line "Artist • Album • Year". A line without the bullets is the artist. YouTube's own
    /// channel for an artist's songs is called "Artist - Topic".
    public static func artist(_ byline: String) -> String {
        let artist = byline.split(separator: "\u{2022}", omittingEmptySubsequences: true)
            .lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let topic = " - Topic"
        return artist.hasSuffix(topic) ? String(artist.dropLast(topic.count)) : artist
    }
}

/// A streamed song's title and artist. The list it came from knows them best; a song from a bare link has none, and gets
/// those of the site's player.
public struct StreamNames: Equatable, Sendable {
    public var title: String
    public var artist: String

    public init(title: String, artist: String) {
        self.title = title
        self.artist = artist
    }

    /// What stands there while nobody knows better.
    private static let unknownTitles: Set<String> = ["", YouTubeLink.unknownTitle, "YouTube Track", "Apple Music Track", "Spotify Track"]
    private static let unknownArtists: Set<String> = ["", YouTubeLink.unknownArtist, "YouTube Music"]

    /// The names to show for the song `id`, after the player said what it plays.
    /// - Parameter pageID: the song the player is on. Another one: somebody picked it on the deck's own page. None: the site
    ///   shows something else, whose title is not the song's.
    public func updated(from page: StreamNames, id: String, pageID: String?) -> StreamNames {
        guard !page.title.isEmpty, let pageID, !pageID.isEmpty else { return self }
        let isNameless = pageID != id || Self.unknownTitles.contains(title) || title == id
        let takesArtist = !page.artist.isEmpty && (isNameless || Self.unknownArtists.contains(artist))
        return StreamNames(title: isNameless ? page.title : title, artist: takesArtist ? page.artist : artist)
    }
}
