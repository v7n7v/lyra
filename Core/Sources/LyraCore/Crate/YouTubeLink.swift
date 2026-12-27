import Foundation

/// A YouTube or YouTube Music link somebody pasted into the song search.
public enum YouTubeLink {
    private static let sites: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"]

    /// The video a link points to. nil for anything that is not a link: a search for an eleven letter word stays a search.
    public static func videoID(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace),
              let link = URLComponents(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(link.scheme?.lowercased() ?? ""), let host = link.host?.lowercased() else { return nil }
        let path = link.path.split(separator: "/").map(String.init)
        let id: String?
        if host == "youtu.be" {
            id = path.first
        } else if sites.contains(host) {
            switch path.first {
            case "watch": id = link.queryItems?.first { $0.name == "v" }?.value
            case "shorts", "embed", "live": id = path.dropFirst().first
            default: id = nil
            }
        } else {
            id = nil
        }
        return id.flatMap { SearchRow.isValidVideoID($0) ? $0 : nil }
    }

    static let unknownTitle = "The song from your link", unknownArtist = "YouTube"

    /// What the search shows for a link: the song itself when the search found it, else a row that learns its title once
    /// it is on a deck. Never the other songs of that search.
    public static func song(_ videoID: String, among found: [TrackRecord]) -> TrackRecord {
        found.first { $0.source == .youtube(videoID: videoID) }
            ?? TrackRecord(source: .youtube(videoID: videoID), origin: .youTubeMusic, title: unknownTitle,
                           artist: unknownArtist, artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
    }
}
