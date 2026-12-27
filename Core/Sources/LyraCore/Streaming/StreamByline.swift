import Foundation

/// What a streaming site's player writes under the song's title.
public enum StreamByline {
    /// The artist in YouTube Music's line "Artist • Album • Year". A line without the bullets is the artist.
    public static func artist(_ byline: String) -> String {
        byline.split(separator: "\u{2022}", omittingEmptySubsequences: true)
            .lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
    }
}
