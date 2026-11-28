import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// YouTube Data API v3: view and like counts (`videos.list`, 1 quota unit per call for up to 50 videos)
/// and the fallback song search (`search.list`, 100 units). Requests and parsing only; the caller sends
/// them through a `PopularityHTTPTransport`. The key appears only in the request URL.
public enum YouTubeDataAPIClient {
    public static let maxIDsPerRequest = 50
    static let base = "https://www.googleapis.com/youtube/v3"

    public struct VideoStats: Sendable, Equatable {
        public var views: Int64?
        public var likes: Int64?
    }

    /// Valid IDs only, de-duplicated in order, split into groups of at most 50.
    public static func batches(of ids: [String]) -> [[String]] {
        var seen = Set<String>()
        let unique = ids.filter { SearchRow.isValidVideoID($0) && seen.insert($0).inserted }
        return stride(from: 0, to: unique.count, by: maxIDsPerRequest).map {
            Array(unique[$0..<min($0 + maxIDsPerRequest, unique.count)])
        }
    }

    /// GET videos?part=statistics&id=a,b,c&key=KEY
    public static func videosRequest(ids: [String], key: String) -> URLRequest? {
        let valid = ids.filter { SearchRow.isValidVideoID($0) }
        guard !valid.isEmpty, valid.count <= maxIDsPerRequest, !key.isEmpty else { return nil }
        guard let url = PopularityURL.make(base: base + "/videos", items: [
            ("part", "statistics"), ("id", valid.joined(separator: ",")), ("key", key)
        ]) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// `items[].id` with `statistics.viewCount` and `likeCount` (counts arrive as strings).
    public static func parseVideos(_ data: Data) -> [String: VideoStats] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return [:] }
        var result: [String: VideoStats] = [:]
        for item in items.prefix(maxIDsPerRequest) {
            guard let id = item["id"] as? String, SearchRow.isValidVideoID(id) else { continue }
            let stats = item["statistics"] as? [String: Any]
            result[id] = VideoStats(views: PopularityURL.integer(stats?["viewCount"]),
                                    likes: PopularityURL.integer(stats?["likeCount"]))
        }
        return result
    }

    /// GET search?part=snippet&type=video&videoCategoryId=10&maxResults=5&q=...&key=KEY
    public static func searchRequest(query: String, key: String) -> URLRequest? {
        let q = ResolverText.cleanField(query, max: 300)
        guard !q.isEmpty, !key.isEmpty,
              let url = PopularityURL.make(base: base + "/search", items: [
                  ("part", "snippet"), ("type", "video"), ("videoCategoryId", "10"), ("maxResults", "5"),
                  ("q", q), ("key", key)
              ]) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Search results as rows on the "videos" shelf. A channel such as "Artist - Topic" or "ArtistVEVO"
    /// gives the artist; the title may also carry it, which the rules take into account.
    public static func parseSearch(_ data: Data) -> [SearchRow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return [] }
        var rows: [SearchRow] = []
        for item in items.prefix(10) {
            guard let idObject = item["id"] as? [String: Any], let videoID = idObject["videoId"] as? String,
                  SearchRow.isValidVideoID(videoID), let snippet = item["snippet"] as? [String: Any] else { continue }
            let title = ResolverText.cleanField(ResolverText.decodeHTMLEntities(snippet["title"] as? String ?? ""), max: SearchRow.maxStringLength)
            guard !title.isEmpty else { continue }
            var channel = ResolverText.cleanField(ResolverText.decodeHTMLEntities(snippet["channelTitle"] as? String ?? ""), max: SearchRow.maxStringLength)
            for suffix in [" - Topic", " - topic"] where channel.hasSuffix(suffix) { channel = String(channel.dropLast(suffix.count)) }
            rows.append(SearchRow(videoID: videoID, title: title, artist: channel, shelf: .videos))
        }
        return rows
    }
}
