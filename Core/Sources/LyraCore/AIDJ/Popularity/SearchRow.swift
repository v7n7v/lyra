import Foundation

/// One result row read from the YouTube Music search page by the resolver's page script.
/// Everything in it is untrusted page data: `decode` validates the video ID, caps every string and
/// parses the duration, and drops rows that fail.
public struct SearchRow: Sendable, Equatable {
    public enum Shelf: String, Sendable, Equatable {
        case songs
        case videos
        case topResult
        case other
    }

    public static let maxStringLength = 200
    public static let maxRows = 60

    public var videoID: String
    public var title: String
    public var artist: String
    public var album: String?
    public var durationSeconds: Double?
    public var playsText: String?
    public var shelf: Shelf

    public init(videoID: String, title: String, artist: String, album: String? = nil,
                durationSeconds: Double? = nil, playsText: String? = nil, shelf: Shelf = .songs) {
        self.videoID = videoID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.playsText = playsText
        self.shelf = shelf
    }

    /// Exactly 11 characters of [A-Za-z0-9_-].
    public static func isValidVideoID(_ id: String) -> Bool {
        guard id.utf8.count == 11 else { return false }
        return id.utf8.allSatisfy { c in
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 95
        }
    }

    /// "m:ss" or "h:mm:ss" to seconds. Anything else (including "0:00") gives nil.
    public static func parseDuration(_ text: String?) -> Double? {
        guard let text else { return nil }
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.utf8.count <= 10 else { return nil }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for (i, p) in parts.enumerated() {
            // Seconds (and minutes after an hour) are exactly two digits; the leading part is 1 to 3 digits.
            let isLeading = i == 0
            guard !p.isEmpty, isLeading ? p.count <= (parts.count == 2 ? 3 : 2) : p.count == 2,
                  p.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(p) else { return nil }
            numbers.append(n)
        }
        let seconds = numbers[numbers.count - 1]
        let minutes = numbers[numbers.count - 2]
        guard seconds < 60 else { return nil }
        let hours = parts.count == 3 ? numbers[0] : 0
        if parts.count == 3, minutes >= 60 { return nil }
        let total = hours * 3600 + minutes * 60 + seconds
        return total > 0 ? Double(total) : nil
    }

    /// One row from a decoded JSON object (`videoID`, `title`, `artist`, `album`, `durationText`,
    /// `playsText`, `shelf`). Nil when the ID or title is unusable.
    public static func decode(_ object: Any) -> SearchRow? {
        guard let dict = object as? [String: Any] else { return nil }
        guard let rawID = dict["videoID"] as? String, isValidVideoID(rawID) else { return nil }
        let title = ResolverText.cleanField(dict["title"] as? String, max: maxStringLength)
        guard !title.isEmpty else { return nil }
        let artist = ResolverText.cleanField(dict["artist"] as? String, max: maxStringLength)
        let album = ResolverText.cleanField(dict["album"] as? String, max: maxStringLength)
        let plays = ResolverText.cleanField(dict["playsText"] as? String, max: 40)
        let shelf = (dict["shelf"] as? String).flatMap(Shelf.init(rawValue:)) ?? .other
        return SearchRow(videoID: rawID, title: title, artist: artist,
                         album: album.isEmpty ? nil : album,
                         durationSeconds: parseDuration(dict["durationText"] as? String),
                         playsText: plays.isEmpty ? nil : plays, shelf: shelf)
    }

    /// Rows from a JSON array (text or data). Invalid rows are dropped; at most `maxRows` are kept.
    public static func decodeRows(_ json: Any) -> [SearchRow] {
        guard let array = json as? [Any] else { return [] }
        var rows: [SearchRow] = []
        for element in array {
            if rows.count >= maxRows { break }
            if let row = decode(element) { rows.append(row) }
        }
        return rows
    }
}

/// What the page script reports on each poll.
public struct SearchPageSnapshot: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case loading
        case ready
        case empty
        /// A consent or sign-in page (or any host other than music.youtube.com).
        case interstitial
    }

    public var state: State
    /// The `q` parameter of the page the script ran on (stale pages are told apart by it).
    public var query: String?
    public var rows: [SearchRow]

    public init(state: State, query: String? = nil, rows: [SearchRow] = []) {
        self.state = state
        self.query = query
        self.rows = rows
    }

    /// Decodes the script's JSON text (`{"state":..., "q":..., "rows":[...]}`). Garbage gives nil.
    public static func decode(_ text: String?) -> SearchPageSnapshot? {
        guard let text, text.utf8.count <= 400_000, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stateText = object["state"] as? String, let state = State(rawValue: stateText) else { return nil }
        let q = (object["q"] as? String).map { ResolverText.cleanField($0, max: 400) }
        return SearchPageSnapshot(state: state, query: q, rows: SearchRow.decodeRows(object["rows"] ?? []))
    }
}

/// Decides, poll by poll, when a search page has produced its result shelves.
/// Pure logic so the polling rules can be tested without a web view.
public struct SearchPollTracker: Sendable {
    public enum Outcome: Sendable, Equatable {
        case wait
        case rows([SearchRow])
        /// Consent or sign-in page: give up at once.
        case blocked
        case noResults
    }

    private let expectedQuery: String
    private let requiredStablePolls: Int
    private var lastCount = -1
    private var stablePolls = 0
    private var best: [SearchRow] = []

    public init(expectedQuery: String, requiredStablePolls: Int = 2) {
        self.expectedQuery = Self.normalizeQuery(expectedQuery)
        self.requiredStablePolls = max(1, requiredStablePolls)
    }

    private static func normalizeQuery(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    public mutating func ingest(_ snapshot: SearchPageSnapshot?) -> Outcome {
        guard let snapshot else { return .wait }
        if snapshot.state == .interstitial { return .blocked }
        // A page for another query (the previous search) is stale: keep waiting.
        if let q = snapshot.query, Self.normalizeQuery(q) != expectedQuery { return .wait }
        switch snapshot.state {
        case .loading, .interstitial:
            return .wait
        case .empty:
            return .noResults
        case .ready:
            guard !snapshot.rows.isEmpty else { return .wait }
            best = snapshot.rows
            if snapshot.rows.count == lastCount { stablePolls += 1 } else { stablePolls = 1 }
            lastCount = snapshot.rows.count
            return stablePolls >= requiredStablePolls ? .rows(snapshot.rows) : .wait
        }
    }

    /// The best rows seen so far when time runs out (nil when the page never produced any).
    public var rowsAtTimeout: [SearchRow]? { best.isEmpty ? nil : best }
}

/// Spacing between searches.
public enum SearchSpacing {
    /// Seconds still to wait before the next search may start (0 when enough time has passed).
    public static func remaining(since last: Date?, now: Date, gap: TimeInterval) -> TimeInterval {
        guard let last else { return 0 }
        let elapsed = now.timeIntervalSince(last)
        if elapsed < 0 { return gap }
        return max(0, gap - elapsed)
    }
}
