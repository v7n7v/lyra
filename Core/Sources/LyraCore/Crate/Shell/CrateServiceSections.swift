import Foundation

// The crate CSS hides each streaming site's own left navigation (ServicePageScripts.crateHideCSS), so the crate pane
// header must carry the routes that column held: the user's library sections and, where the site's search box lived
// in that column (Apple Music at desktop widths), a search field. Pure URL building; the pane header only draws.
// Every URL here is https on the service's own player origin, so the pane's navigation allow-list accepts it as is.

/// One link in a pane's "Sections" menu.
public struct CrateServiceSection: Equatable, Sendable, Identifiable {
    public var id: String { url.absoluteString }
    public let title: String
    public let url: URL

    public init(title: String, url: URL) {
        self.title = title
        self.url = url
    }
}

public enum CrateServiceSections {
    /// The longest search text sent to a service (longer text is cut).
    public static let maxQueryLength = 200

    /// The library sections the site's hidden navigation used to reach, then its home.
    public static func sections(for service: StreamingService) -> [CrateServiceSection] {
        let links: [(String, String)]
        switch service {
        case .youtubeMusic:
            links = [("Playlists", "https://music.youtube.com/library/playlists"),
                     ("Liked", "https://music.youtube.com/playlist?list=LM"),
                     ("Albums", "https://music.youtube.com/library/albums"),
                     ("Home", "https://music.youtube.com")]
        case .spotify:
            links = [("Playlists", "https://open.spotify.com/collection/playlists"),
                     ("Liked Songs", "https://open.spotify.com/collection/tracks"),
                     ("Albums", "https://open.spotify.com/collection/albums"),
                     ("Artists", "https://open.spotify.com/collection/artists"),
                     ("Home", "https://open.spotify.com")]
        case .appleMusic:
            links = [("Recently Added", "https://music.apple.com/library/recently-added"),
                     ("Songs", "https://music.apple.com/library/songs"),
                     ("Albums", "https://music.apple.com/library/albums"),
                     ("Playlists", "https://music.apple.com/library/playlists"),
                     ("Browse", "https://music.apple.com/browse"),
                     ("Home", "https://music.apple.com")]
        }
        return links.compactMap { title, string in URL(string: string).map { CrateServiceSection(title: title, url: $0) } }
    }

    /// The text a search sends: whitespace runs folded to one space, trimmed, capped at `maxQueryLength`.
    public static func cleanedQuery(_ text: String) -> String {
        let folded = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(folded.prefix(maxQueryLength))
    }

    /// The service's search page for `text` (its empty search page for blank text).
    public static func searchURL(for service: StreamingService, query text: String) -> URL? {
        let query = cleanedQuery(text)
        switch service {
        case .youtubeMusic:
            return queryURL("https://music.youtube.com/search", name: "q", value: query)
        case .appleMusic:
            return queryURL("https://music.apple.com/search", name: "term", value: query)
        case .spotify:
            guard !query.isEmpty else { return URL(string: "https://open.spotify.com/search") }
            // Spotify takes the text as one path segment.
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/?#;+&=")
            guard let segment = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return URL(string: "https://open.spotify.com/search/" + segment)
        }
    }

    private static func queryURL(_ base: String, name: String, value: String) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        if !value.isEmpty { components.queryItems = [URLQueryItem(name: name, value: value)] }
        // URLComponents leaves "+" as is, which a query reads as a space ("C++" would search "C  ").
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }
}
