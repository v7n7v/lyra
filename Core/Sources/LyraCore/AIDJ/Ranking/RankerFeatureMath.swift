import Foundation

/// Pure feature maths for `CandidateRanker`. Every function returns a value in 0...1 (1 = best).
public enum RankerFeatureMath {
    /// Popularity used when a song has no signals at all.
    public static let unknownPopularity = 0.35
    /// Neutral value for "no information".
    public static let neutral = 0.5

    // MARK: Text

    /// Case- and diacritic-insensitive, whitespace-collapsed form of an artist name.
    public static func normalizedArtist(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The first credited artist ("A feat. B", "A & B", "A, B" give "a").
    public static func primaryArtist(_ name: String) -> String {
        let full = normalizedArtist(name)
        let separators = [" feat.", " feat ", " featuring ", " ft.", " ft ", " with ", " & ", " x ", ",", ";", "/", " and "]
        var cut = full.endIndex
        for separator in separators {
            if let range = full.range(of: separator), range.lowerBound < cut { cut = range.lowerBound }
        }
        let primary = full[..<cut].trimmingCharacters(in: .whitespaces)
        return primary.isEmpty ? full : primary
    }

    public static func sameArtist(_ a: String, _ b: String) -> Bool {
        let fa = normalizedArtist(a), fb = normalizedArtist(b)
        if fa.isEmpty || fb.isEmpty { return false }
        return fa == fb || primaryArtist(a) == primaryArtist(b)
    }

    // MARK: Features

    /// 1 - |energy - target| / 9 (energy and target are 1...10); 0.5 when the energy is unknown.
    /// The term lives in `MixFit`, shared with the crate's best-fit sort.
    public static func energyFit(energy: Double?, target: Double) -> Double {
        MixFit.energyTerm(energy: energy, target: target)
    }

    /// Tempo fit against the previous song, allowing half and double time: within 3 % gives 1, decaying
    /// linearly to 0 at 25 %. 0.5 when either tempo is unknown. The term lives in `MixFit`.
    public static func tempoFit(previousBPM: Double?, candidateBPM: Double?) -> Double {
        MixFit.tempoTerm(previousBPM: previousBPM, candidateBPM: candidateBPM)
    }

    /// Camelot key fit of `candidate` after `previous` (`MixFit.keyTerm`): 0.5 unless both keys have a
    /// detector confidence of at least 0.3.
    public static func keyFit(previous: MusicalKey?, candidate: MusicalKey?) -> Double {
        MixFit.keyTerm(from: previous, to: candidate)
    }

    /// 0 when the artist is among the last 3 of `recentArtists` (newest last), 0.5 among the last 6, else 1.
    public static func artistSpacing(artist: String, recentArtists: [String]) -> Double {
        let recent = Array(recentArtists.suffix(6))
        let newest = recent.suffix(3)
        let older = recent.dropLast(newest.count)
        if newest.contains(where: { sameArtist($0, artist) }) { return 0 }
        if older.contains(where: { sameArtist($0, artist) }) { return 0.5 }
        return 1
    }

    /// Closeness of the candidate's year position within the era span to `eraBias` (-1 oldest ... +1 newest).
    /// Bias 0 gives 1 for every song; an unknown year gives 0.5 otherwise. Moderate biases fade in smoothly.
    public static func eraBalance(year: Int?, span: ClosedRange<Int>?, eraBias: Double) -> Double {
        let bias = eraBias.isFinite ? min(max(eraBias, -1), 1) : 0
        if bias == 0 { return 1 }
        guard let year else { return neutral }
        guard let span, span.upperBound > span.lowerBound else { return 1 }
        let position = min(max(Double(year - span.lowerBound) / Double(span.upperBound - span.lowerBound), 0), 1)
        let signed = position * 2 - 1
        let strength = min(1, abs(bias) * 2)
        return clamp01(1 - strength * abs(signed - bias) / 2)
    }

    /// Per-genre percentile of log10 plays/views (and Last.fm listeners as a second signal), computed within
    /// the candidate's era bucket when its year is known and at least 3 songs with that signal share the
    /// bucket, otherwise across the pool. Likes/views adds a small bonus. No signals: `unknownPopularity`.
    public static func popularity(of candidates: [TrackCandidate], profile: GenreProfile) -> [Double] {
        let buckets = candidates.map { profile.eraBucketIndex(for: $0.year) }
        let primary: [Double?] = candidates.map { c in
            let best = max(c.popularity.youtubeViews ?? 0, c.popularity.youtubePlays ?? 0)
            return best > 0 ? log10(1 + Double(best)) : nil
        }
        let listeners: [Double?] = candidates.map { c in
            let n = c.popularity.lastFMListeners ?? 0
            return n > 0 ? log10(1 + Double(n)) : nil
        }
        let primaryPct = percentiles(primary, buckets: buckets)
        let listenerPct = percentiles(listeners, buckets: buckets)

        return candidates.indices.map { i in
            let base: Double
            switch (primaryPct[i], listenerPct[i]) {
            case let (a?, b?): base = 0.7 * a + 0.3 * b
            case let (a?, nil): base = a
            case let (nil, b?): base = b
            case (nil, nil): return unknownPopularity
            }
            var bonus = 0.0
            let p = candidates[i].popularity
            if let views = p.youtubeViews, let likes = p.youtubeLikes, views > 0, likes > 0 {
                bonus = min(Double(likes) / Double(views) / 0.04, 1) * 0.1
            }
            return clamp01(base + bonus)
        }
    }

    /// Mid-rank percentile of each present value within its era bucket (when at least 3 present values share
    /// the bucket) or within all present values.
    static func percentiles(_ values: [Double?], buckets: [Int?]) -> [Double?] {
        let present = values.indices.filter { values[$0] != nil }
        func percentile(of index: Int, among group: [Int]) -> Double {
            guard let v = values[index] else { return unknownPopularity }
            var less = 0.0, equal = 0.0
            for j in group {
                guard let w = values[j] else { continue }
                if w < v { less += 1 } else if w == v { equal += 1 }
            }
            return (less + 0.5 * equal) / Double(max(group.count, 1))
        }
        return values.indices.map { i -> Double? in
            guard values[i] != nil else { return nil }
            if let bucket = buckets[i] {
                let group = present.filter { buckets[$0] == bucket }
                if group.count >= 3 { return percentile(of: i, among: group) }
            }
            return percentile(of: i, among: present)
        }
    }

    // MARK: Helpers

    public static func clamp01(_ x: Double) -> Double {
        guard x.isFinite else { return 0 }
        return min(max(x, 0), 1)
    }

    /// Weighted sum of features, 0...1 when the weights sum to 1.
    static func weightedSum(_ features: RankerFeatures, weights: RankerWeights) -> Double {
        zip(featureVector(features), weights.vector).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// Feature values in `RankerWeights.vector` order, each clamped to 0...1.
    static func featureVector(_ f: RankerFeatures) -> [Double] {
        [f.popularity, f.energyFit, f.artistSpacing, f.tempoFit, f.eraBalance, f.feedback, f.keyFit].map(clamp01)
    }
}
