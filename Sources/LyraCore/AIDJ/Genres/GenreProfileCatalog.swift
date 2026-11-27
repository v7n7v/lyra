import Foundation

// B3 owns this file. SCAFFOLD PLACEHOLDER: B3 writes the six real profiles.

public enum GenreProfileCatalog {
    public static func profile(for genre: AIDJGenre) -> GenreProfile {
        GenreProfile(genre: genre, minBPM: 60, maxBPM: 180, subStyles: [], seedTags: [], seedHints: "",
                     usesKeyMatching: genre != .ethiopian, minGridConfidenceForLongBlend: 0.8,
                     playbook: [PlaybookEntry(kind: .crossfade, weight: 1, minBeats: 8, maxBeats: 32)],
                     momentsPer10Minutes: 1, moments: [], energyArc: [ArcPoint(position: 0, energy: 5), ArcPoint(position: 1, energy: 5)],
                     eras: [], matchesGeEzScript: genre == .ethiopian)
    }
}
