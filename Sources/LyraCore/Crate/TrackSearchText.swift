import Foundation

// Overhaul ownership: E2 (wave 1). The text side of the crate's one search (crate plan §3 Search, §5): folding,
// per-song search keys and the fuzzy word matcher. Everything here is pure, allocation-light and built for
// "under 10 ms for 10,000 songs": a 64-bit character mask per song rejects almost every non-match with one
// instruction before any word is compared, and the typo matcher only runs on the few songs that survive it.

/// The folded, searchable form of one song (title words, then artist words).
struct TrackSearchKey: Sendable, Equatable {
    /// Folded words joined by single spaces (title first), as UTF-16 units.
    var text: [UInt16]
    /// Start offset of each word in `text`.
    var wordStarts: [Int32]
    /// How many leading words belong to the title.
    var titleWords: Int
    /// The same words as Latin transliteration keys (spelling variants collapse: "tezeta" ~ "tizita").
    var translit: [UInt16]
    var translitStarts: [Int32]
}

enum TrackSearchText {
    /// Longest query word the matcher looks at.
    static let maxTokenLength = 32
    /// At most this many query words are used.
    static let maxTokens = 6
    /// Words are compared up to this many units.
    static let maxWordLength = 48

    /// Folded words of `text`: lowercase, diacritics and apostrophes gone, split on everything that is not a
    /// letter or digit (Ethiopic letters count as letters).
    static func words(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let stripped = text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
        return ResolverText.rawTokens(stripped)
    }

    static func units(_ word: String) -> [UInt16] { Array(word.utf16.prefix(maxWordLength)) }

    /// 64-bit set of the characters in `units` (bit = unit & 63).
    static func mask(_ units: [UInt16]) -> UInt64 {
        var m: UInt64 = 0
        for u in units where u != 0x20 { m |= 1 << UInt64(u & 63) }
        return m
    }

    /// The search key and the two masks (folded text, transliteration) of one song.
    static func key(title: String, artist: String) -> (key: TrackSearchKey, mask: UInt64, translitMask: UInt64) {
        let titleWords = words(title)
        let artistWords = words(artist)
        var text: [UInt16] = [], starts: [Int32] = []
        var translit: [UInt16] = [], translitStarts: [Int32] = []
        for (i, word) in (titleWords + artistWords).enumerated() {
            if i > 0 { text.append(0x20); translit.append(0x20) }
            starts.append(Int32(text.count))
            text.append(contentsOf: units(word))
            translitStarts.append(Int32(translit.count))
            translit.append(contentsOf: units(ResolverText.translitKey(word)))
        }
        return (TrackSearchKey(text: text, wordStarts: starts, titleWords: titleWords.count,
                               translit: translit, translitStarts: translitStarts),
                mask(text), mask(translit))
    }

    /// A key that sorts like the text (lowercase, diacritics folded) for the Title / Artist columns.
    static func sortKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// First 8 bytes of the sort key, big-endian: a cheap integer compare that settles almost every pair.
    static func sortPrefix(_ key: String) -> UInt64 {
        var value: UInt64 = 0
        var count = 0
        for byte in key.utf8.prefix(8) {
            value = (value << 8) | UInt64(byte)
            count += 1
        }
        return value << UInt64(8 * (8 - count))
    }
}

/// A parsed query: words, their masks and their transliteration forms.
struct TrackQueryPlan {
    struct Token {
        var units: [UInt16]
        var mask: UInt64
        var translit: [UInt16]
        var translitMask: UInt64
        /// Edits allowed: 0 for short words, 1 from 4 letters, 2 from 8.
        var allowedEdits: Int
    }

    var tokens: [Token]
    /// The query as one string of folded words (for the "starts with the whole query" bonus).
    var joined: [UInt16]

    init?(text: String) {
        let words = TrackSearchText.words(text).prefix(TrackSearchText.maxTokens)
        guard !words.isEmpty else { return nil }
        var tokens: [Token] = []
        var joined: [UInt16] = []
        for (i, word) in words.enumerated() {
            let u = Array(word.utf16.prefix(TrackSearchText.maxTokenLength))
            let t = Array(ResolverText.translitKey(word).utf16.prefix(TrackSearchText.maxTokenLength))
            let edits = u.count >= 8 ? 2 : (u.count >= 4 ? 1 : 0)
            tokens.append(Token(units: u, mask: TrackSearchText.mask(u), translit: t,
                                translitMask: TrackSearchText.mask(t), allowedEdits: edits))
            if i > 0 { joined.append(0x20) }
            joined.append(contentsOf: u)
        }
        self.tokens = tokens
        self.joined = joined
    }
}

/// Scores one song against a plan. Not thread-safe (it owns scratch rows); make one per search.
struct TrackMatcher {
    private let plan: TrackQueryPlan
    private var rows: [Int32]

    init(plan: TrackQueryPlan) {
        self.plan = plan
        rows = [Int32](repeating: 0, count: 3 * (TrackSearchText.maxWordLength + 2))
    }

    /// 0...1 when every query word matches the song (exact word, word start, inside a word, transliteration or a
    /// typo); nil otherwise. Title words weigh a little more than artist words.
    mutating func score(key: TrackSearchKey, mask: UInt64, translitMask: UInt64) -> Double? {
        var total = 0.0
        for token in plan.tokens {
            let missing = (token.mask & ~mask).nonzeroBitCount
            var best = 0.0
            if missing == 0 { best = Self.wordScore(token.units, in: key) }
            if best < 0.85, token.units.count >= 3, (token.translitMask & ~translitMask) == 0 {
                best = max(best, Self.translitScore(token.translit, in: key))
            }
            if best == 0, token.allowedEdits > 0, missing <= token.allowedEdits {
                best = typoScore(token, in: key)
            }
            if best == 0 { return nil }
            total += best
        }
        var score = total / Double(plan.tokens.count)
        if key.text.count >= plan.joined.count, plan.joined.count > 1 || score >= 0.9,
           key.text.starts(with: plan.joined) {
            score = min(1, score + 0.04)
        }
        return score
    }

    // MARK: Tiers

    /// 0.96 a whole word, 0.88 the start of a word, 0.6 inside a word (3+ letters); artist words 5 % lower.
    private static func wordScore(_ token: [UInt16], in key: TrackSearchKey) -> Double {
        let n = token.count
        var best = 0.0
        key.text.withUnsafeBufferPointer { text in
            token.withUnsafeBufferPointer { q in
                for (i, start) in key.wordStarts.enumerated() {
                    let s = Int(start)
                    let e = i + 1 < key.wordStarts.count ? Int(key.wordStarts[i + 1]) - 1 : text.count
                    let len = e - s
                    if len < n { continue }
                    let weight = i < key.titleWords ? 1.0 : 0.95
                    if startsWith(text, at: s, q) {
                        best = max(best, (len == n ? 0.96 : 0.88) * weight)
                        if len == n && weight == 1.0 { return }
                    } else if n >= 3, best < 0.6 * weight, contains(text, from: s, to: e, q) {
                        best = max(best, 0.6 * weight)
                    }
                }
            }
        }
        return best
    }

    /// 0.55 when a word has the same transliteration key as the query word, 0.5 when it starts with it.
    private static func translitScore(_ token: [UInt16], in key: TrackSearchKey) -> Double {
        let n = token.count
        guard n > 0 else { return 0 }
        var best = 0.0
        key.translit.withUnsafeBufferPointer { text in
            token.withUnsafeBufferPointer { q in
                for (i, start) in key.translitStarts.enumerated() {
                    let s = Int(start)
                    let e = i + 1 < key.translitStarts.count ? Int(key.translitStarts[i + 1]) - 1 : text.count
                    let len = e - s
                    if len < n || !startsWith(text, at: s, q) { continue }
                    best = max(best, len == n ? 0.55 : (n >= 4 ? 0.5 : 0))
                }
            }
        }
        return best
    }

    /// 0.5 for one typo, 0.4 for two (transpositions count once). Compared with the whole word and with its
    /// first `token.count` letters, so a word still being typed with a slip in it keeps matching.
    private mutating func typoScore(_ token: TrackQueryPlan.Token, in key: TrackSearchKey) -> Double {
        let n = token.units.count
        let limit = token.allowedEdits
        var best = limit + 1
        rows.withUnsafeMutableBufferPointer { scratch in
            key.text.withUnsafeBufferPointer { text in
                token.units.withUnsafeBufferPointer { q in
                    for (i, start) in key.wordStarts.enumerated() {
                        let s = Int(start)
                        let e = i + 1 < key.wordStarts.count ? Int(key.wordStarts[i + 1]) - 1 : text.count
                        let len = e - s
                        if len + limit < n { continue }
                        let whole = UnsafeBufferPointer(rebasing: text[s..<e])
                        var d = Self.editDistance(q, whole, limit: min(limit, best - 1), scratch: scratch)
                        if len > n {
                            let head = UnsafeBufferPointer(rebasing: text[s..<(s + n)])
                            d = min(d, Self.editDistance(q, head, limit: min(limit, best - 1), scratch: scratch))
                        }
                        best = min(best, d)
                        if best <= 1 { return }
                    }
                }
            }
        }
        if best > limit { return 0 }
        return best <= 1 ? 0.5 : 0.4
    }

    // MARK: Primitives

    private static func startsWith(_ text: UnsafeBufferPointer<UInt16>, at start: Int, _ q: UnsafeBufferPointer<UInt16>) -> Bool {
        if start + q.count > text.count { return false }
        for i in 0..<q.count where text[start + i] != q[i] { return false }
        return true
    }

    private static func contains(_ text: UnsafeBufferPointer<UInt16>, from s: Int, to e: Int, _ q: UnsafeBufferPointer<UInt16>) -> Bool {
        let n = q.count
        if e - s < n { return false }
        var i = s
        let last = e - n
        while i <= last {
            if text[i] == q[0] {
                var j = 1
                while j < n, text[i + j] == q[j] { j += 1 }
                if j == n { return true }
            }
            i += 1
        }
        return false
    }

    /// Optimal-string-alignment distance with an early exit above `limit` (returns `limit + 1`).
    private static func editDistance(_ a: UnsafeBufferPointer<UInt16>, _ b: UnsafeBufferPointer<UInt16>, limit: Int,
                                     scratch: UnsafeMutableBufferPointer<Int32>) -> Int {
        let n = a.count, m = b.count
        if abs(n - m) > limit { return limit + 1 }
        if n == 0 { return m }
        if m == 0 { return n }
        let stride = TrackSearchText.maxWordLength + 2
        guard m < stride, n < stride else { return limit + 1 }
        // Three rows: before-previous (for transpositions), previous, current.
        var p2 = 0, p1 = stride, cur = 2 * stride
        for j in 0...m { scratch[p1 + j] = Int32(j) }
        for i in 1...n {
            scratch[cur] = Int32(i)
            var rowMin = scratch[cur]
            for j in 1...m {
                let cost: Int32 = a[i - 1] == b[j - 1] ? 0 : 1
                var v = min(scratch[p1 + j] + 1, scratch[cur + j - 1] + 1, scratch[p1 + j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    v = min(v, scratch[p2 + j - 2] + 1)
                }
                scratch[cur + j] = v
                rowMin = min(rowMin, v)
            }
            if Int(rowMin) > limit { return limit + 1 }
            (p2, p1, cur) = (p1, cur, p2)
        }
        return Int(scratch[p1 + m])
    }
}
