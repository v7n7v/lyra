import Foundation

/// The six AI DJ genre profiles (plan section 5.4). Data, not logic: every value here can be tuned without
/// touching the ranker, planner or advisor. Playbooks use only existing `TransitionKind` cases.
///
/// Playbook beat ranges are guidance for the advisor; `TransitionSelector` still clamps them to what the
/// constraints and `RecipeValidator` allow.
public enum GenreProfileCatalog {
    public static func profile(for genre: AIDJGenre) -> GenreProfile {
        switch genre {
        case .ethiopian: return ethiopian
        case .pop: return pop
        case .hipHop: return hipHop
        case .rnb: return rnb
        case .dance: return dance
        case .rock: return rock
        }
    }

    /// All six profiles, in `AIDJGenre.allCases` order.
    public static var all: [GenreProfile] { AIDJGenre.allCases.map { profile(for: $0) } }

    /// Starting ranker weights for a genre (they then learn from feedback, see `CandidateRanker`).
    public static func defaultWeights(for genre: AIDJGenre) -> RankerWeights {
        switch genre {
        // Ethiopian: tempo drifts on live-band records and key detection is unreliable, so those count less;
        // era balance counts more because the catalogue spans 60 years.
        case .ethiopian:
            return RankerWeights(popularity: 0.33, energyFit: 0.20, artistSpacing: 0.15, tempoFit: 0.05,
                                 eraBalance: 0.15, feedback: 0.10, keyFit: 0.02)
        case .pop:
            return RankerWeights(popularity: 0.32, energyFit: 0.20, artistSpacing: 0.15, tempoFit: 0.10,
                                 eraBalance: 0.08, feedback: 0.10, keyFit: 0.05)
        case .hipHop:
            return RankerWeights(popularity: 0.32, energyFit: 0.20, artistSpacing: 0.17, tempoFit: 0.08,
                                 eraBalance: 0.10, feedback: 0.10, keyFit: 0.03)
        case .rnb:
            return RankerWeights(popularity: 0.28, energyFit: 0.18, artistSpacing: 0.15, tempoFit: 0.10,
                                 eraBalance: 0.10, feedback: 0.10, keyFit: 0.09)
        // Dance: tempo and key decide whether a long blend sounds good.
        case .dance:
            return RankerWeights(popularity: 0.24, energyFit: 0.20, artistSpacing: 0.10, tempoFit: 0.16,
                                 eraBalance: 0.05, feedback: 0.15, keyFit: 0.10)
        case .rock:
            return RankerWeights(popularity: 0.32, energyFit: 0.20, artistSpacing: 0.15, tempoFit: 0.06,
                                 eraBalance: 0.13, feedback: 0.12, keyFit: 0.02)
        }
    }

    // MARK: - Ethiopian

    private static let ethiopian = GenreProfile(
        genre: .ethiopian,
        minBPM: 70, maxBPM: 150,
        subStyles: [
            "golden age (1960s-70s)", "Ethio-jazz", "1980s-90s band era", "modern Ethiopian pop",
            "Ethio-electronic", "Amhara eskista", "Oromo", "Tigrinya", "Gurage", "traditional / azmari",
        ],
        seedTags: ["ethiopian", "ethio-jazz", "amharic", "ethiopia", "tigrinya", "oromo"],
        seedHints: """
        Ethiopian music, spanning about 60 years. Draw from all eras and name only songs you are certain exist. \
        Song titles on YouTube Music may be written in Ge'ez (Amharic) script or transliterated in Latin letters; \
        give the transliterated title and the artist, and the resolver will match either form. \
        Golden age 1960s-70s (Swinging Addis, big bands): Tilahun Gessesse, Mahmoud Ahmed, Alemayehu Eshete, \
        Muluken Melesse, Bezawork Asfaw, Hirut Bekele, Netsanet Mellesse, Getatchew Mekurya. \
        Ethio-jazz: Mulatu Astatke. \
        1980s-90s: Aster Aweke, Neway Debebe, Tamrat Desta, Ephrem Tamiru, Gossaye Tesfaye, Kuku Sebsibe. \
        Modern pop: Teddy Afro, Abby Lakew, Gigi (Ejigayehu Shibabaw), Zeritu Kebede, Jacky Gosee, Abdu Kiar. \
        Ethio-electronic: Rophnan. \
        Regional styles: Amhara eskista (fast shoulder-dance songs, great for peaks), Oromo (Hachalu Hundessa, \
        Ali Birra, Haile Roots, Tadele Roba), Tigrinya (Tigrinya-language pop and traditional), Gurage \
        (energetic regional dance music). Tizita is a slow, nostalgic mode: good for breathers. \
        Prefer well-known, widely loved songs; do not invent titles.
        """,
        usesKeyMatching: false,
        minGridConfidenceForLongBlend: 0.85,
        playbook: [
            PlaybookEntry(kind: .echoOut, weight: 0.28, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .quickCut, weight: 0.22, minBeats: 1, maxBeats: 4),
            PlaybookEntry(kind: .filterSweep, weight: 0.20, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .crossfade, weight: 0.20, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .reverbWash, weight: 0.05, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .eqBlend, weight: 0.05, minBeats: 16, maxBeats: 32),
        ],
        momentsPer10Minutes: 1,
        moments: [.echoFreeze, .brakeCut],
        energyArc: arc(5, 6, 8, 5.5, 8.5, 5),
        eras: [
            EraBucket(name: "Golden age", fromYear: 1960, toYear: 1979),
            EraBucket(name: "Band era", fromYear: 1980, toYear: 1999),
            EraBucket(name: "Modern pop", fromYear: 2000, toYear: 2014),
            EraBucket(name: "Contemporary", fromYear: 2015, toYear: 2035),
        ],
        matchesGeEzScript: true)

    // MARK: - Pop

    private static let pop = GenreProfile(
        genre: .pop,
        minBPM: 95, maxBPM: 130,
        subStyles: ["dance-pop", "synth-pop", "teen pop", "electropop", "indie pop", "pop rock", "acoustic pop"],
        seedTags: ["pop", "dance-pop", "synthpop", "electropop", "teen pop"],
        seedHints: """
        Mainstream pop hits that most people know and can sing along to. Mix eras (1980s to now) unless asked. \
        Representative artists: Michael Jackson, Madonna, Britney Spears, Beyonce, Rihanna, Katy Perry, \
        Lady Gaga, Taylor Swift, Ed Sheeran, Adele, Bruno Mars, Justin Timberlake, Ariana Grande, Dua Lipa, \
        Harry Styles, Billie Eilish, Olivia Rodrigo, The Weeknd. Name only songs you are certain exist.
        """,
        usesKeyMatching: true,
        minGridConfidenceForLongBlend: 0.7,
        playbook: [
            PlaybookEntry(kind: .eqBlend, weight: 0.32, minBeats: 16, maxBeats: 32),
            PlaybookEntry(kind: .filterSweep, weight: 0.22, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .quickCut, weight: 0.14, minBeats: 1, maxBeats: 4),
            PlaybookEntry(kind: .crossfade, weight: 0.12, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .echoOut, weight: 0.10, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .reverbWash, weight: 0.05, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .riserBuild, weight: 0.05, minBeats: 8, maxBeats: 16),
        ],
        momentsPer10Minutes: 1,
        moments: [.filterBuild, .echoFreeze],
        energyArc: arc(5, 6.5, 8.5, 6, 9, 6),
        eras: [
            EraBucket(name: "Classic pop", fromYear: 1970, toYear: 1999),
            EraBucket(name: "2000s", fromYear: 2000, toYear: 2009),
            EraBucket(name: "2010s", fromYear: 2010, toYear: 2019),
            EraBucket(name: "2020s", fromYear: 2020, toYear: 2035),
        ])

    // MARK: - Hip-Hop / Rap

    private static let hipHop = GenreProfile(
        genre: .hipHop,
        minBPM: 75, maxBPM: 105,
        subStyles: ["boom bap", "gangsta rap", "trap", "conscious rap", "pop rap", "southern hip-hop", "West Coast", "East Coast"],
        seedTags: ["hip-hop", "rap", "hip hop", "trap", "boom bap"],
        seedHints: """
        Hip-hop and rap staples with strong, recognisable hooks. Mix golden-age classics with modern hits. \
        Tempos sit around 75-105 BPM (many trap songs run double time). \
        Representative artists: The Notorious B.I.G., 2Pac, Jay-Z, Nas, Eminem, Dr. Dre, Snoop Dogg, 50 Cent, \
        OutKast, Kanye West, Lil Wayne, Nicki Minaj, Drake, Kendrick Lamar, J. Cole, Travis Scott, Cardi B. \
        Name only songs you are certain exist.
        """,
        usesKeyMatching: true,
        minGridConfidenceForLongBlend: 0.75,
        playbook: [
            PlaybookEntry(kind: .quickCut, weight: 0.30, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .echoOut, weight: 0.25, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .spinback, weight: 0.22, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .loopRoll, weight: 0.08, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .filterSweep, weight: 0.07, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .crossfade, weight: 0.05, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .eqBlend, weight: 0.03, minBeats: 8, maxBeats: 16),
        ],
        momentsPer10Minutes: 2,
        moments: [.brakeCut, .echoFreeze],
        energyArc: arc(5.5, 7, 8.5, 6.5, 9, 6),
        eras: [
            EraBucket(name: "Golden age", fromYear: 1985, toYear: 1999),
            EraBucket(name: "2000s", fromYear: 2000, toYear: 2009),
            EraBucket(name: "2010s", fromYear: 2010, toYear: 2019),
            EraBucket(name: "2020s", fromYear: 2020, toYear: 2035),
        ])

    // MARK: - R&B

    private static let rnb = GenreProfile(
        genre: .rnb,
        minBPM: 65, maxBPM: 100,
        subStyles: ["classic soul", "new jack swing", "contemporary R&B", "neo-soul", "slow jams", "alternative R&B"],
        seedTags: ["rnb", "r&b", "soul", "neo soul", "contemporary r&b"],
        seedHints: """
        Smooth R&B and soul that flows from song to song. Mix classic soul, 1990s R&B and current hits. \
        Representative artists: Stevie Wonder, Marvin Gaye, Whitney Houston, Mary J. Blige, Boyz II Men, \
        Usher, Aaliyah, Brandy, Alicia Keys, Beyonce, D'Angelo, Erykah Badu, Lauryn Hill, Frank Ocean, SZA, \
        Daniel Caesar, H.E.R. Name only songs you are certain exist.
        """,
        usesKeyMatching: true,
        minGridConfidenceForLongBlend: 0.7,
        playbook: [
            PlaybookEntry(kind: .eqBlend, weight: 0.34, minBeats: 16, maxBeats: 32),
            PlaybookEntry(kind: .filterSweep, weight: 0.24, minBeats: 16, maxBeats: 16),
            PlaybookEntry(kind: .reverbWash, weight: 0.22, minBeats: 16, maxBeats: 16),
            PlaybookEntry(kind: .crossfade, weight: 0.08, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .tempoRampBlend, weight: 0.06, minBeats: 16, maxBeats: 32),
            PlaybookEntry(kind: .echoOut, weight: 0.06, minBeats: 4, maxBeats: 8),
        ],
        momentsPer10Minutes: 1,
        moments: [.echoFreeze],
        energyArc: arc(4, 5.5, 7, 5, 7.5, 4),
        eras: [
            EraBucket(name: "Classic soul", fromYear: 1960, toYear: 1989),
            EraBucket(name: "1990s", fromYear: 1990, toYear: 1999),
            EraBucket(name: "2000s-2010s", fromYear: 2000, toYear: 2014),
            EraBucket(name: "Contemporary", fromYear: 2015, toYear: 2035),
        ])

    // MARK: - Dance / EDM

    private static let dance = GenreProfile(
        genre: .dance,
        minBPM: 118, maxBPM: 150,
        subStyles: ["house", "progressive house", "tech house", "trance", "big room EDM", "future bass", "dance-pop"],
        seedTags: ["house", "edm", "dance", "electronic", "progressive house", "techno"],
        seedHints: """
        Festival and club dance music: house (120-130 BPM) up to trance and big-room (up to about 150). \
        Pick songs with clear intros and outros that blend well. \
        Representative artists: Daft Punk, Calvin Harris, David Guetta, Avicii, Swedish House Mafia, \
        Martin Garrix, Tiesto, Kygo, Marshmello, Zedd, Disclosure, deadmau5, Eric Prydz, Skrillex, Fisher. \
        Name only songs you are certain exist.
        """,
        usesKeyMatching: true,
        minGridConfidenceForLongBlend: 0.6,
        playbook: [
            PlaybookEntry(kind: .eqBlend, weight: 0.38, minBeats: 32, maxBeats: 64),
            PlaybookEntry(kind: .riserBuild, weight: 0.18, minBeats: 16, maxBeats: 32),
            PlaybookEntry(kind: .loopRoll, weight: 0.12, minBeats: 8, maxBeats: 16),
            PlaybookEntry(kind: .filterSweep, weight: 0.12, minBeats: 16, maxBeats: 32),
            PlaybookEntry(kind: .tempoRampBlend, weight: 0.10, minBeats: 32, maxBeats: 64),
            PlaybookEntry(kind: .echoOut, weight: 0.05, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .quickCut, weight: 0.03, minBeats: 1, maxBeats: 4),
            PlaybookEntry(kind: .crossfade, weight: 0.02, minBeats: 8, maxBeats: 16),
        ],
        momentsPer10Minutes: 3,
        moments: [.dropSwap, .filterBuild, .echoFreeze],
        energyArc: arc(5, 7, 9, 7, 9.5, 6),
        eras: [
            EraBucket(name: "1990s", fromYear: 1990, toYear: 1999),
            EraBucket(name: "2000s", fromYear: 2000, toYear: 2009),
            EraBucket(name: "2010s", fromYear: 2010, toYear: 2019),
            EraBucket(name: "2020s", fromYear: 2020, toYear: 2035),
        ])

    // MARK: - Rock

    private static let rock = GenreProfile(
        genre: .rock,
        minBPM: 70, maxBPM: 180,
        subStyles: ["classic rock", "hard rock", "alternative rock", "indie rock", "pop rock", "grunge", "punk"],
        seedTags: ["rock", "classic rock", "alternative rock", "hard rock", "indie rock", "pop rock"],
        seedHints: """
        Rock anthems and favourites from classic rock to modern alternative. Live-band tempos drift, so songs \
        are mixed by feel rather than beat-matched. \
        Representative artists: Queen, Led Zeppelin, The Rolling Stones, Fleetwood Mac, AC/DC, Aerosmith, \
        Guns N' Roses, Bon Jovi, U2, Nirvana, Pearl Jam, Red Hot Chili Peppers, Green Day, Foo Fighters, \
        Coldplay, The Killers, Arctic Monkeys. Name only songs you are certain exist.
        """,
        usesKeyMatching: false,
        minGridConfidenceForLongBlend: 0.85,
        playbook: [
            PlaybookEntry(kind: .quickCut, weight: 0.30, minBeats: 1, maxBeats: 4),
            PlaybookEntry(kind: .echoOut, weight: 0.28, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .crossfade, weight: 0.26, minBeats: 4, maxBeats: 12),
            PlaybookEntry(kind: .filterSweep, weight: 0.08, minBeats: 4, maxBeats: 8),
            PlaybookEntry(kind: .spinback, weight: 0.05, minBeats: 2, maxBeats: 4),
            PlaybookEntry(kind: .reverbWash, weight: 0.03, minBeats: 8, maxBeats: 16),
        ],
        momentsPer10Minutes: 1,
        moments: [.brakeCut],
        energyArc: arc(5.5, 7, 8.5, 6.5, 9, 6.5),
        eras: [
            EraBucket(name: "1960s-70s", fromYear: 1960, toYear: 1979),
            EraBucket(name: "1980s-90s", fromYear: 1980, toYear: 1999),
            EraBucket(name: "2000s-2010s", fromYear: 2000, toYear: 2014),
            EraBucket(name: "Contemporary", fromYear: 2015, toYear: 2035),
        ])

    // MARK: - Arc helper

    /// Warm-up, build, peak, breather, second peak, close.
    private static func arc(_ warmUp: Double, _ build: Double, _ peak: Double, _ breather: Double,
                            _ secondPeak: Double, _ close: Double) -> [ArcPoint] {
        [ArcPoint(position: 0.00, energy: warmUp),
         ArcPoint(position: 0.18, energy: build),
         ArcPoint(position: 0.38, energy: peak),
         ArcPoint(position: 0.55, energy: breather),
         ArcPoint(position: 0.78, energy: secondPeak),
         ArcPoint(position: 1.00, energy: close)]
    }
}

public extension GenreProfile {
    /// Linear interpolation of the profile's energy arc at `position` (0...1, clamped), energy 1...10.
    /// An empty arc gives a neutral 5.
    func targetEnergy(at position: Double) -> Double {
        GenreProfileCatalog.targetEnergy(at: position, profile: self)
    }

    /// The index of the era bucket containing `year`, if any (first match).
    func eraBucketIndex(for year: Int?) -> Int? {
        guard let year else { return nil }
        return eras.firstIndex { year >= $0.fromYear && year <= $0.toYear }
    }

    /// Earliest and latest year the eras cover, if there are any.
    var eraSpan: ClosedRange<Int>? {
        guard let lo = eras.map(\.fromYear).min(), let hi = eras.map(\.toYear).max(), lo <= hi else { return nil }
        return lo...hi
    }
}

public extension GenreProfileCatalog {
    /// Target energy (1...10) at `position` (0...1 through the set), interpolated linearly on the profile's arc.
    /// Positions outside 0...1 (and NaN) are clamped; an empty arc gives 5.
    static func targetEnergy(at position: Double, profile: GenreProfile) -> Double {
        let points = profile.energyArc.sorted { $0.position < $1.position }
        guard let first = points.first, let last = points.last else { return 5 }
        let p = position.isFinite ? min(max(position, 0), 1) : 0
        if p <= first.position { return first.energy }
        if p >= last.position { return last.energy }
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            if p <= b.position {
                let span = b.position - a.position
                guard span > 0 else { return b.energy }
                return a.energy + (b.energy - a.energy) * ((p - a.position) / span)
            }
        }
        return last.energy
    }
}
