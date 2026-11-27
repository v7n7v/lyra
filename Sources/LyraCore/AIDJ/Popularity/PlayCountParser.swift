import Foundation

/// Parses the play and view counts YouTube Music shows next to a song ("1.2B plays", "345K views",
/// "12,345 plays", "3.4M"). Anything else gives nil. Page text is untrusted, so the grammar is strict.
public enum PlayCountParser {
    /// Counts above this are treated as garbage (the most-viewed video ever is well under 1e11).
    static let maxPlausible: Int64 = 1_000_000_000_000

    public static func parse(_ text: String?) -> Int64? {
        guard var s = text else { return nil }
        guard s.utf8.count <= 60 else { return nil }
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let range = NSRange(s.startIndex..., in: s)
        guard let match = pattern.firstMatch(in: s, options: [], range: range),
              let numberRange = Range(match.range(at: 1), in: s) else { return nil }
        let number = String(s[numberRange])
        var suffix = ""
        if match.range(at: 2).location != NSNotFound, let r = Range(match.range(at: 2), in: s) {
            suffix = String(s[r]).uppercased()
        }
        let hasWord = match.range(at: 3).location != NSNotFound

        // A bare number could be a year or a duration fragment: it needs a suffix or a "plays"/"views" word.
        guard !suffix.isEmpty || hasWord else { return nil }
        // Decimals only make sense with K/M/B ("1.5 plays" is nonsense).
        if number.contains("."), suffix.isEmpty { return nil }

        let cleaned = number.replacingOccurrences(of: ",", with: "")
        guard let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let multiplier: Decimal
        switch suffix {
        case "K": multiplier = 1_000
        case "M": multiplier = 1_000_000
        case "B": multiplier = 1_000_000_000
        default: multiplier = 1
        }
        var product = value * multiplier
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .plain)
        let doubleValue = NSDecimalNumber(decimal: rounded).doubleValue
        guard doubleValue.isFinite, doubleValue >= 0, doubleValue < Double(maxPlausible) else { return nil }
        return Int64(doubleValue)
    }

    // digits with thousands commas or a decimal part, optional K/M/B, optional plays/views word.
    private static let pattern: NSRegularExpression = {
        let p = #"^(\d{1,3}(?:,\d{3})+|\d+(?:\.\d+)?)\s*([KMBkmb])?(?:\s*(plays?|views?))?$"#
        // The pattern is a constant, so this cannot fail at runtime.
        return try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }()
}
