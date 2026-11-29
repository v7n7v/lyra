import Foundation

// Overhaul ownership: E1 (wave 1). Genre inference without an AI key: file and service tags, the artists the genre
// profiles name, and the writing system of titles and artists (Ethiopic script means Ethiopian). Pure and
// deterministic, so the continuation says the same thing for the same songs and tests can pin it.

/// One song's evidence for one genre.
public struct AIDJGenreVote: Sendable, Equatable {
    public var genre: AIDJGenre
    /// 0...1: how strongly this kind of evidence points at the genre.
    public var weight: Double
    public var evidence: AIDJGenreEvidence

    public init(genre: AIDJGenre, weight: Double, evidence: AIDJGenreEvidence) {
        self.genre = genre
        self.weight = weight
        self.evidence = evidence
    }
}

/// Genre inference without an AI key (`AIDJGenreInferring`): tags, known artists, script.
public struct AIDJOfflineGenreInference: AIDJGenreInferring {
    public init() {}

    public func inferGenre(from recent: [AIDJRecentPlay]) async -> AIDJGenreGuess { Self.guess(from: recent) }

    // MARK: Tuning

    /// How many of the newest plays count.
    public static let window = 8
    /// Older plays count a little less (0.85 per step back).
    static let recencyDecay = 0.85
    /// The share of the recent plays the winning genre must explain before the guess is believed.
    public static let minimumConfidence = 0.3
    /// The winner must beat the runner-up by this factor (a pop and R&B mix is "unknown", not a coin toss).
    static let minimumMargin = 1.25

    static let scriptWeight = 0.9
    static let tagWeight = 0.85
    static let artistWeight = 0.75

    // MARK: Guess

    /// The genre of the newest plays, with how sure the evidence is and what it was.
    public static func guess(from recent: [AIDJRecentPlay]) -> AIDJGenreGuess {
        let plays = Array(recent.suffix(window))
        guard !plays.isEmpty else { return .unknown }
        var totals: [AIDJGenre: Double] = [:]
        var byEvidence: [AIDJGenre: [AIDJGenreEvidence: Double]] = [:]
        var totalWeight = 0.0
        for (step, play) in plays.reversed().enumerated() {
            let recency = pow(recencyDecay, Double(step))
            totalWeight += recency
            let votes = votes(title: play.item.title, artist: play.item.artist, tags: play.tags)
            guard !votes.isEmpty else { continue }
            // A song that fits several genres (Beyonce: pop and R&B) shares its weight.
            let share = recency / Double(votes.count)
            for vote in votes {
                totals[vote.genre, default: 0] += vote.weight * share
                byEvidence[vote.genre, default: [:]][vote.evidence, default: 0] += vote.weight * share
            }
        }
        let ranked = AIDJGenre.allCases.compactMap { genre in totals[genre].map { (genre, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : ($0.0.rawValue < $1.0.rawValue) }
        guard let winner = ranked.first, totalWeight > 0 else { return .unknown }
        let confidence = winner.1 / totalWeight
        if let second = ranked.dropFirst().first, winner.1 < second.1 * minimumMargin { return .unknown }
        guard confidence >= minimumConfidence else { return .unknown }
        let evidence = (byEvidence[winner.0] ?? [:])
            .max { $0.value != $1.value ? $0.value < $1.value : $0.key.rawValue > $1.key.rawValue }?.key ?? .none
        return AIDJGenreGuess(genre: winner.0, confidence: confidence, evidence: evidence)
    }

    // MARK: Per-song evidence

    /// Every genre one song points at, strongest evidence per genre. Empty when there is nothing to go on.
    public static func votes(title: String, artist: String, tags: [String] = []) -> [AIDJGenreVote] {
        var best: [AIDJGenre: AIDJGenreVote] = [:]
        func add(_ genre: AIDJGenre, _ weight: Double, _ evidence: AIDJGenreEvidence) {
            if let existing = best[genre], existing.weight >= weight { return }
            best[genre] = AIDJGenreVote(genre: genre, weight: weight, evidence: evidence)
        }
        if containsEthiopic(title) || containsEthiopic(artist) {
            add(.ethiopian, scriptWeight, .script)
        }
        for tag in tags.prefix(12) {
            for genre in genres(forTag: tag) { add(genre, tagWeight, .tags) }
        }
        for genre in genres(forArtist: artist) { add(genre, artistWeight, .artists) }
        return AIDJGenre.allCases.compactMap { best[$0] }
    }

    /// The single genre a song clearly belongs to, or nil when it points at none or at several.
    public static func soleGenre(title: String, artist: String, tags: [String] = []) -> AIDJGenreVote? {
        let all = votes(title: title, artist: artist, tags: tags)
        return all.count == 1 ? all[0] : nil
    }

    /// Ethiopic script (the Ge'ez syllables and their supplements): Amharic, Tigrinya and Oromo titles.
    public static func containsEthiopic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x1200...0x139F).contains($0.value) || (0x2D80...0x2DDF).contains($0.value) }
    }

    // MARK: Tags

    private static let tagKeywords: [AIDJGenre: [String]] = [
        .ethiopian: ["ethiopian", "ethiopia", "ethio", "ethiopiques", "amharic", "tigrinya", "oromo", "eskista",
                     "azmari", "habesha", "gurage", "ethio jazz", "ethiojazz"],
        .pop: ["pop", "k pop", "synthpop", "synth pop", "electropop"],
        .hipHop: ["hip hop", "hiphop", "rap", "trap", "drill", "grime", "boom bap"],
        .rnb: ["r&b", "rnb", "rhythm and blues", "soul", "neo soul", "motown"],
        .dance: ["dance", "edm", "house", "techno", "trance", "electro", "electronic", "dubstep", "drum and bass",
                 "dnb", "disco"],
        .rock: ["rock", "metal", "punk", "grunge", "alternative", "hard rock", "indie rock"],
    ]

    /// Lowercased words with every symbol but "&" turned into a space, padded so a keyword matches whole words only.
    static func paddedWords(_ text: String) -> String {
        var out = " "
        var lastWasSpace = true
        for scalar in text.lowercased().unicodeScalars {
            let keep = CharacterSet.alphanumerics.contains(scalar) || scalar == "&"
            if keep {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out += " "
                lastWasSpace = true
            }
        }
        if !lastWasSpace { out += " " }
        return out
    }

    /// The genres one tag names ("Ethiopian Jazz", "genre:hipHop"; "plays:12" gives none).
    public static func genres(forTag tag: String) -> [AIDJGenre] {
        let trimmed = String(tag.prefix(60))
        // The resolver's own scoped tag: "genre:ethiopian" is exact.
        if trimmed.lowercased().hasPrefix("genre:") {
            let name = trimmed.dropFirst(6).lowercased()
            if let genre = AIDJGenre.allCases.first(where: { $0.rawValue.lowercased() == name }) { return [genre] }
        }
        let words = paddedWords(trimmed)
        guard words.count > 2 else { return [] }
        return AIDJGenre.allCases.filter { genre in
            (tagKeywords[genre] ?? []).contains { words.contains(" \($0) ") }
        }
    }

    // MARK: Artists

    /// Artist names per genre, read from the profiles' guidance text (the same list the genre gate trusts).
    private static let artistsByGenre: [AIDJGenre: Set<String>] = {
        var table: [AIDJGenre: Set<String>] = [:]
        for genre in AIDJGenre.allCases {
            table[genre] = artistNames(in: GenreProfileCatalog.profile(for: genre).seedHints)
        }
        return table
    }()

    /// Names in a guidance text: its comma, colon and sentence separated phrases, folded for comparison.
    static func artistNames(in hints: String) -> Set<String> {
        var text = hints.replacingOccurrences(of: "(", with: ",").replacingOccurrences(of: ")", with: ",")
        for separator in [":", ";", "\n"] { text = text.replacingOccurrences(of: separator, with: ",") }
        // A sentence end (three letters, a full stop, a space) splits; "Dr. Dre" and "B.I.G." do not.
        text = text.replacingOccurrences(of: #"(?<=[A-Za-z]{3})\. "#, with: ",", options: .regularExpression)
        var names = Set<String>()
        for piece in text.split(separator: ",") {
            let key = foldedName(String(piece))
            if key.count >= 3 { names.insert(key) }
        }
        return names
    }

    static func foldedName(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: ".", with: "")
        return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The names credited on a song ("A feat. B", "A & B", "A, B" give A and B).
    static func creditedNames(_ artist: String) -> [String] {
        var text = String(artist.prefix(200))
        for separator in [" feat. ", " feat ", " featuring ", " ft. ", " ft ", " with ", " & ", " x ", " and ", ";", "/", ","] {
            text = text.replacingOccurrences(of: separator, with: "|", options: .caseInsensitive)
        }
        return text.split(separator: "|").map { foldedName(String($0)) }.filter { $0.count >= 3 }
    }

    /// The genres whose profiles name this artist (any credited name counts).
    public static func genres(forArtist artist: String) -> [AIDJGenre] {
        let names = creditedNames(artist) + [foldedName(artist)]
        return AIDJGenre.allCases.filter { genre in
            guard let known = artistsByGenre[genre] else { return false }
            return names.contains { known.contains($0) }
        }
    }
}
