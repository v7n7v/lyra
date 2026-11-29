import Foundation

/// Text normalisation shared by the resolver rules. All of it treats its input as untrusted.
public enum ResolverText {
    /// Control characters out, whitespace collapsed, trimmed, capped at `max` characters.
    public static func cleanField(_ text: String?, max: Int) -> String {
        guard let text else { return "" }
        var scalars = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            if u.value < 0x20 || u.value == 0x7F || (u.value >= 0x80 && u.value < 0xA0) || u.value == 0x2028 || u.value == 0x2029 {
                scalars.append(" ")
            } else {
                scalars.append(u)
            }
        }
        let collapsed = String(scalars).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(collapsed.prefix(max))
    }

    /// True when the text has a character in the Ethiopic block (U+1200 to U+137F).
    public static func containsEthiopic(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x1200 && $0.value <= 0x137F }
    }

    /// Lowercase, diacritics folded.
    static func fold(_ text: String) -> String {
        text.lowercased().folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// Letters and digits only, split on everything else (Ethiopic letters count as letters).
    static func rawTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in fold(text) {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static let stripPatterns: [NSRegularExpression] = [
        #"\[[^\]]*\]"#,                                   // [Official Video], [Remastered]
        #"\([^)]*\bofficial\b[^)]*\)"#,                   // (Official Audio)
        #"\((?:feat|ft|featuring)\b[^)]*\)"#,             // (feat. X)
        #"\b(?:feat|ft|featuring)\b\.?.*$"#               // feat. X ... to the end
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) } // constants: cannot fail

    private static let noiseWords: Set<String> = [
        "the", "and", "official", "video", "audio", "lyrics", "lyric", "hd", "hq", "visualizer",
        "remastered", "remaster", "topic", "vevo"
    ]

    /// Lowercase, diacritics folded, "(official ...)", "[...]" and "feat./ft. ..." removed, punctuation gone.
    public static func normalize(_ text: String) -> String {
        tokens(text).joined(separator: " ")
    }

    /// Normalised tokens (noise words such as "official" or "the" removed unless nothing else is left).
    public static func tokens(_ text: String) -> [String] {
        var s = fold(text)
        for regex in stripPatterns {
            s = regex.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        }
        let all = rawTokens(s)
        let kept = all.filter { !noiseWords.contains($0) }
        return kept.isEmpty ? all : kept
    }

    /// A rough Latin transliteration key for Ethiopian names: spelling variants of the same name
    /// ("Tizita", "Tezeta", "Gessesse", "Gesese", "Mahmoud", "Mahmud") collapse to one key.
    public static func translitKey(_ token: String) -> String {
        var s = token
        for (from, to) in [("ph", "f"), ("kh", "k"), ("ou", "u"), ("oo", "u"), ("ee", "i"), ("ie", "i"), ("ey", "i")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        var out = ""
        for ch in s {
            let mapped: Character
            switch ch {
            case "e": mapped = "i"
            case "o": mapped = "u"
            case "q": mapped = "k"
            case "y": mapped = "i"
            case "w": mapped = "u"
            case "z": mapped = "s"
            default: mapped = ch
            }
            if mapped == out.last { continue } // collapse doubled letters
            out.append(mapped)
        }
        // A trailing vowel or h is often dropped in spellings ("Aweke"/"Awek", "Bati"/"Batih").
        while out.count > 3, let last = out.last, last == "h" || last == "i" || last == "u" { out.removeLast() }
        return out
    }

    /// Edit distance with an early exit above `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > limit { return limit + 1 }
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + Array(repeating: 0, count: y.count)
            var rowMin = current[0]
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > limit { return limit + 1 }
            previous = current
        }
        return previous[y.count]
    }

    /// Whether two tokens are the same word. With `fuzzy` (Ethiopian queries) spelling variants also match.
    static func tokensMatch(_ a: String, _ b: String, fuzzy: Bool) -> Bool {
        if a == b { return true }
        guard fuzzy else { return false }
        let ka = translitKey(a), kb = translitKey(b)
        if ka == kb { return true }
        return min(ka.count, kb.count) >= 5 && editDistance(ka, kb, limit: 1) <= 1
    }

    /// Entities that appear in YouTube Data API titles.
    public static func decodeHTMLEntities(_ text: String) -> String {
        var s = text
        for (entity, plain) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: plain)
        }
        return s
    }

    /// Percent-encodes one query-string value: only unreserved characters stay as they are.
    public static func encodeQueryValue(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // `alphanumerics` is Unicode-wide: restrict to ASCII so everything else is percent-encoded as UTF-8.
        var out = ""
        for u in text.unicodeScalars {
            if u.isASCII, allowed.contains(u) {
                out.unicodeScalars.append(u)
            } else {
                for byte in String(u).utf8 { out += String(format: "%%%02X", byte) }
            }
        }
        return out
    }
}
