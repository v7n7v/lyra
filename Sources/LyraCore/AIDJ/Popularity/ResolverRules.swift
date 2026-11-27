import Foundation

/// Chooses the right YouTube Music row for a song query. Pure and deterministic.
///
/// Order of preference: the Songs shelf (clean studio audio), then the top result when it is a song,
/// then videos. Live, cover, karaoke, instrumental, sped-up, slowed, nightcore, 8D, reverb and remix
/// versions are rejected unless the query itself asks for that word. The artist must match and at
/// least half of the query title's words must appear in the row's title.
public enum ResolverRules {
    public static let durationRange: ClosedRange<Double> = 60...480
    public static let minimumTitleOverlap = 0.5

    /// One version word and the spellings that count as it.
    private struct VersionWord {
        let name: String
        let phrases: [String]   // matched on whole-word boundaries in the folded token stream
    }

    private static let versionWords: [VersionWord] = [
        VersionWord(name: "live", phrases: ["live"]),
        VersionWord(name: "cover", phrases: ["cover", "covers"]),
        VersionWord(name: "karaoke", phrases: ["karaoke"]),
        VersionWord(name: "instrumental", phrases: ["instrumental"]),
        VersionWord(name: "sped up", phrases: ["sped up", "speed up", "spedup", "speedup"]),
        VersionWord(name: "slowed", phrases: ["slowed"]),
        VersionWord(name: "nightcore", phrases: ["nightcore"]),
        VersionWord(name: "8d", phrases: ["8d"]),
        VersionWord(name: "reverb", phrases: ["reverb"]),
        VersionWord(name: "remix", phrases: ["remix", "rmx", "remixed"])
    ]

    /// Album titles that mark a live recording even when the song title looks plain.
    private static let liveAlbumPhrases = ["live at", "live in", "live from", "live on", "unplugged", "live session", "live sessions"]

    private static func padded(_ tokens: [String]) -> String { " " + tokens.joined(separator: " ") + " " }

    /// Version words found in `text`.
    private static func versionWordsIn(_ paddedTokens: String) -> Set<String> {
        var found: Set<String> = []
        for word in versionWords where word.phrases.contains(where: { paddedTokens.contains(" \($0) ") }) {
            found.insert(word.name)
        }
        return found
    }

    public static func pick(rows: [SearchRow], query: SongQuery, matchesGeEz: Bool) -> TrackCandidate? {
        let queryRaw = ResolverText.rawTokens(query.title + " " + query.artist)
        let queryVersionWords = versionWordsIn(padded(queryRaw))
        let queryTitleTokens = ResolverText.tokens(query.title)
        let queryArtistTokens = ResolverText.tokens(query.artist)
        guard !queryTitleTokens.isEmpty else { return nil }

        struct Scored {
            let row: SearchRow
            let priority: Int
            let score: Double
            let index: Int
        }
        var accepted: [Scored] = []

        for (index, row) in rows.enumerated() {
            guard let priority = priority(of: row.shelf) else { continue }
            guard SearchRow.isValidVideoID(row.videoID) else { continue }

            // Version words: rejected unless the query asks for them.
            var rowWords = versionWordsIn(padded(ResolverText.rawTokens(row.title)))
            if let album = row.album {
                let albumPadded = padded(ResolverText.rawTokens(album))
                if liveAlbumPhrases.contains(where: { albumPadded.contains(" \($0) ") }) { rowWords.insert("live") }
            }
            if !rowWords.subtracting(queryVersionWords).isEmpty { continue }

            if let duration = row.durationSeconds, !durationRange.contains(duration) { continue }

            if let score = matchScore(row: row, titleTokens: queryTitleTokens, artistTokens: queryArtistTokens, geez: matchesGeEz) {
                accepted.append(Scored(row: row, priority: priority, score: score, index: index))
            }
        }

        guard let best = accepted.min(by: { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }) else { return nil }
        return candidate(from: best.row, query: query)
    }

    /// The resolver's decision: needs no genre flag from the session.
    ///
    /// Pass 1 uses `contextGeEz` (or Ethiopic script in the query). When that finds nothing and pass 1 was not
    /// already Ethiopian-aware, pass 2 retries with Ge'ez/transliteration matching, but only on rows whose artist
    /// matches strongly (every query artist word, spelling variants allowed), so Latin transliterations such as
    /// "Tizita" by "Aster Aweke" against "Tezeta" by "Aster Awekey" resolve while unrelated songs stay rejected.
    public static func resolve(rows: [SearchRow], query: SongQuery, contextGeEz: Bool) -> TrackCandidate? {
        let first = contextGeEz || ResolverText.containsEthiopic(query.title + " " + query.artist)
        if let found = pick(rows: rows, query: query, matchesGeEz: first) { return found }
        guard !first else { return nil }
        let artistTokens = ResolverText.tokens(query.artist)
        guard !artistTokens.isEmpty else { return nil }
        let strong = rows.filter { row in
            var pool = ResolverText.tokens(row.artist)
            if row.shelf == .videos { pool += ResolverText.tokens(row.title) }
            return artistMatch(query: artistTokens, pool: pool, rowArtistTokens: ResolverText.tokens(row.artist), fuzzy: true).strong
        }
        guard !strong.isEmpty else { return nil }
        return pick(rows: strong, query: query, matchesGeEz: true)
    }

    /// Shelf order: Songs, then a top result that is a song, then videos. Other shelves are never used.
    private static func priority(of shelf: SearchRow.Shelf) -> Int? {
        switch shelf {
        case .songs: return 0
        case .topResult: return 1
        case .videos: return 2
        case .other: return nil
        }
    }

    /// nil when the row does not match; otherwise a 0...1 quality score.
    private static func matchScore(row: SearchRow, titleTokens: [String], artistTokens: [String], geez: Bool) -> Double? {
        let rowTitleTokens = ResolverText.tokens(row.title)
        var artistPool = ResolverText.tokens(row.artist)
        // Video titles usually carry the artist ("Artist - Song"), so on that shelf the title counts too.
        if row.shelf == .videos { artistPool += rowTitleTokens }

        let artist = artistMatch(query: artistTokens, pool: artistPool, rowArtistTokens: ResolverText.tokens(row.artist), fuzzy: geez)
        guard artist.matches else { return nil }

        let overlap = titleOverlap(query: titleTokens, row: rowTitleTokens, fuzzy: geez)
        if overlap >= minimumTitleOverlap {
            let precision = rowTitleTokens.isEmpty ? 0 : Double(overlap * Double(titleTokens.count)) / Double(rowTitleTokens.count)
            return 0.5 * overlap + 0.2 * min(1, precision) + 0.3 * (artist.strong ? 1 : 0.6)
        }
        // Ethiopian queries: a title written in Ge'ez script cannot be compared word for word with the
        // Latin query, so a strong artist match (in Latin script) has to carry it.
        if geez, ResolverText.containsEthiopic(row.title), artist.strong, !artistTokens.isEmpty,
           !ResolverText.containsEthiopic(row.artist) {
            return 0.4
        }
        return nil
    }

    /// Share of the query's title words found in the row's title.
    private static func titleOverlap(query: [String], row: [String], fuzzy: Bool) -> Double {
        guard !query.isEmpty else { return 0 }
        var available = row
        var matched = 0
        for q in query {
            if let i = available.firstIndex(where: { ResolverText.tokensMatch(q, $0, fuzzy: fuzzy) }) {
                matched += 1
                available.remove(at: i)
            }
        }
        return Double(matched) / Double(query.count)
    }

    private static func artistMatch(query: [String], pool: [String], rowArtistTokens: [String], fuzzy: Bool) -> (matches: Bool, strong: Bool) {
        // No artist in the query: nothing to verify.
        guard !query.isEmpty else { return (true, false) }
        guard !pool.isEmpty else { return (false, false) }
        let matchedQuery = query.filter { q in pool.contains { ResolverText.tokensMatch(q, $0, fuzzy: fuzzy) } }.count
        let strong = matchedQuery == query.count
        if strong { return (true, true) }
        // The row's artist is wholly inside the query's ("Artist & Guest" asked, "Artist" listed).
        if !rowArtistTokens.isEmpty,
           rowArtistTokens.allSatisfy({ r in query.contains { ResolverText.tokensMatch($0, r, fuzzy: fuzzy) } }) {
            return (true, false)
        }
        // Token overlap strictly above half of the longer name.
        let overlap = Double(matchedQuery) / Double(max(query.count, rowArtistTokens.count))
        return (overlap > 0.5, false)
    }

    private static func candidate(from row: SearchRow, query: SongQuery) -> TrackCandidate {
        var popularity = PopularitySignals()
        popularity.youtubePlays = PlayCountParser.parse(row.playsText)
        return TrackCandidate(videoID: row.videoID, title: row.title, artist: row.artist, album: row.album,
                              durationSeconds: row.durationSeconds,
                              artworkURL: "https://i.ytimg.com/vi/\(row.videoID)/hqdefault.jpg",
                              year: query.yearHint, popularity: popularity)
    }
}
