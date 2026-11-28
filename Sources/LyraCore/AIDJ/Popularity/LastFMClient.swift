import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Last.fm API 2.0 (free key, non-commercial use). Requests and parsing only; the key appears only in
/// the request URL. Callers keep to 4 requests per second (`RequestRateLimiter`).
public enum LastFMClient {
    static let base = "https://ws.audioscrobbler.com/2.0/?format=json"
    public static let userAgent = "Lyra/1.1 (+https://github.com/v7n7v/lyra)"

    public struct TrackInfo: Sendable, Equatable {
        public var listeners: Int64?
        public var playcount: Int64?
    }

    public enum Parsed<T: Sendable & Equatable>: Sendable, Equatable {
        case value(T)
        /// Last.fm does not know the track (error 6): a definitive answer worth caching.
        case notFound
        /// Rate limit (29) or any other failure: try again later.
        case failure(rateLimited: Bool)
    }

    private static func request(_ items: [(String, String)]) -> URLRequest? {
        guard let url = PopularityURL.make(base: base, items: items) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// method=track.getInfo&artist=..&track=..&autocorrect=1
    public static func trackInfoRequest(artist: String, title: String, key: String) -> URLRequest? {
        let a = ResolverText.cleanField(artist, max: 200), t = ResolverText.cleanField(title, max: 200)
        guard !a.isEmpty, !t.isEmpty, !key.isEmpty else { return nil }
        return request([("method", "track.getInfo"), ("artist", a), ("track", t), ("autocorrect", "1"), ("api_key", key)])
    }

    /// method=tag.getTopTracks&tag=..&limit=..
    public static func topTracksRequest(tag: String, limit: Int, key: String) -> URLRequest? {
        let t = ResolverText.cleanField(tag, max: 80)
        guard !t.isEmpty, !key.isEmpty, limit > 0 else { return nil }
        return request([("method", "tag.getTopTracks"), ("tag", t), ("limit", String(min(limit, 100))), ("api_key", key)])
    }

    public static func parseTrackInfo(_ data: Data) -> Parsed<TrackInfo> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(rateLimited: false) }
        if let code = errorCode(root) { return failure(for: code) }
        guard let track = root["track"] as? [String: Any] else { return .failure(rateLimited: false) }
        return .value(TrackInfo(listeners: PopularityURL.integer(track["listeners"]), playcount: PopularityURL.integer(track["playcount"])))
    }

    public static func parseTopTracks(_ data: Data, limit: Int) -> Parsed<[SongQuery]> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(rateLimited: false) }
        if let code = errorCode(root) { return failure(for: code) }
        guard let tracks = root["tracks"] as? [String: Any] else { return .failure(rateLimited: false) }
        // A single result may come back as an object instead of an array.
        let items: [[String: Any]]
        if let array = tracks["track"] as? [[String: Any]] {
            items = array
        } else if let one = tracks["track"] as? [String: Any] {
            items = [one]
        } else {
            items = []
        }
        var seen = Set<String>()
        var queries: [SongQuery] = []
        for item in items {
            guard queries.count < max(0, limit) else { break }
            let title = ResolverText.cleanField(item["name"] as? String, max: 200)
            let artistObject = item["artist"] as? [String: Any]
            let artist = ResolverText.cleanField((artistObject?["name"] as? String) ?? (item["artist"] as? String), max: 200)
            guard !title.isEmpty, !artist.isEmpty, seen.insert(artist.lowercased() + "|" + title.lowercased()).inserted else { continue }
            queries.append(SongQuery(title: title, artist: artist))
        }
        return .value(queries)
    }

    private static func errorCode(_ root: [String: Any]) -> Int? {
        guard root["error"] != nil else { return nil }
        if let n = root["error"] as? Int { return n }
        if let n = root["error"] as? NSNumber { return n.intValue }
        if let s = root["error"] as? String, let n = Int(s) { return n }
        return -1
    }

    private static func failure<T>(for code: Int) -> Parsed<T> {
        // 6: parameter invalid / not found. 29: rate limit exceeded. 26 and 10 are key problems.
        code == 6 ? .notFound : .failure(rateLimited: code == 29)
    }
}
