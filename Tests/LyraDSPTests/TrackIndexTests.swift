import XCTest
@testable import LyraCore

/// E2: the crate's one search index (fuzzy match, filter chips, sorts, the 10,000-song budget) and the pure
/// record builders that feed it.
final class TrackIndexTests: XCTestCase {
    // MARK: Helpers

    private func key(_ camelot: String, confidence: Double = 1) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor, confidence: confidence)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot")
    }

    private func song(_ path: String, _ title: String, _ artist: String = "", bpm: Double? = nil, key: MusicalKey? = nil,
                      energy: Double? = nil, genres: [String] = [], origin: TrackOrigin? = nil,
                      duration: Double? = nil, played: Date? = nil) -> TrackRecord {
        TrackRecord(source: .local(path: path), origin: origin, title: title, artist: artist, durationSeconds: duration,
                    bpm: bpm, key: key, energy: energy, genreTags: genres, lastPlayedAt: played)
    }

    private func titles(_ results: [TrackSearchResult]) -> [String] { results.map(\.record.title) }

    private func search(_ index: TrackIndex, _ text: String, filters: TrackFilters = TrackFilters(),
                        sort: TrackSort = TrackSort(), limit: Int = 0, reference: MixFitTrack? = nil) -> [TrackSearchResult] {
        index.search(TrackSearchQuery(text: text, filters: filters, sort: sort, limit: limit), reference: reference)
    }

    private lazy var library: TrackIndex = TrackIndex(records: [
        song("/1", "Tizita", "Aster Aweke", bpm: 96, key: key("8A"), energy: 0.4, genres: ["Ethiopian"], duration: 281),
        song("/2", "Addis Sunrise", "Lij Dawit", bpm: 124, key: key("9A"), energy: 0.7, genres: ["Ethiopian", "Jazz"], duration: 240),
        song("/3", "Blue Monday", "New Order", bpm: 130, key: key("2A"), energy: 0.9, genres: ["Dance"], duration: 450),
        song("/4", "Don't Stop Believin'", "Journey", bpm: 119, key: key("8B"), energy: 0.6, genres: ["Rock"], duration: 251),
        song("/5", "Café del Mar", "Energy 52", bpm: 126, key: key("8A"), energy: 0.8, genres: ["Dance"], duration: 480),
        TrackRecord(source: .youtube(videoID: "dQw4w9WgXcQ"), origin: .history, title: "Never Gonna Give You Up",
                    artist: "Rick Astley", durationSeconds: 213, bpm: 113, key: key("8B"), energy: 0.7, genreTags: ["Pop"]),
    ])

    // MARK: Matching

    func testEmptyQueryReturnsEverythingInInsertionOrder() {
        XCTAssertEqual(search(library, "").count, 6)
        XCTAssertEqual(Array(titles(search(library, "   ", sort: TrackSort(key: .position))).prefix(2)),
                       ["Tizita", "Addis Sunrise"])
    }

    func testWordPrefixInfixAndArtistMatches() {
        XCTAssertEqual(titles(search(library, "tizita")), ["Tizita"])
        XCTAssertEqual(titles(search(library, "TIZ")), ["Tizita"])               // start of a word, any case
        XCTAssertEqual(titles(search(library, "aweke")), ["Tizita"])             // the artist
        XCTAssertEqual(titles(search(library, "unrise")), ["Addis Sunrise"])     // inside a word (3+ letters)
        XCTAssertTrue(search(library, "xyz").isEmpty)
        XCTAssertTrue(search(library, "un").isEmpty, "two letters only match the start of a word")
    }

    func testEveryWordMustMatchAndOrderDoesNotMatter() {
        XCTAssertEqual(titles(search(library, "sunrise addis")), ["Addis Sunrise"])
        XCTAssertEqual(titles(search(library, "blue order")), ["Blue Monday"])   // title word + artist word
        XCTAssertTrue(search(library, "blue dawit").isEmpty)
    }

    func testDiacriticsApostrophesAndPunctuationAreIgnored() {
        XCTAssertEqual(titles(search(library, "cafe")), ["Café del Mar"])
        XCTAssertEqual(titles(search(library, "café")), ["Café del Mar"])
        XCTAssertEqual(titles(search(library, "dont stop")), ["Don't Stop Believin'"])
        XCTAssertEqual(titles(search(library, "believin")), ["Don't Stop Believin'"])
        XCTAssertEqual(titles(search(library, "energy-52")), ["Café del Mar"])
    }

    func testTyposAndTransliterationStillFind() {
        XCTAssertEqual(titles(search(library, "tizta")), ["Tizita"])             // a missing letter
        XCTAssertEqual(titles(search(library, "tizitaa")), ["Tizita"])           // an extra letter
        XCTAssertEqual(titles(search(library, "tzita")), ["Tizita"])             // a transposition-style slip
        XCTAssertEqual(titles(search(library, "sunrsie")), ["Addis Sunrise"])    // swapped letters count as one edit
        XCTAssertEqual(titles(search(library, "tezeta")), ["Tizita"])            // Ethiopian spelling variants
        XCTAssertEqual(titles(search(library, "asther awekey")), ["Tizita"])
        XCTAssertTrue(search(library, "tzx").isEmpty, "short words get no typo budget")
    }

    func testEthiopicScriptMatches() {
        let index = TrackIndex(records: [song("/g", "ትዝታ", "አስቴር አወቀ"), song("/h", "Other", "Someone")])
        XCTAssertEqual(titles(search(index, "ትዝታ")), ["ትዝታ"])
        XCTAssertEqual(titles(search(index, "አወቀ")), ["ትዝታ"])
    }

    func testBetterMatchesComeFirstAndScoresAreUnitRange() {
        let index = TrackIndex(records: [
            song("/a", "Some Love Story", "X"),
            song("/b", "Love", "Y"),
            song("/c", "Lovely Day", "Z"),
            song("/d", "Glove Box", "W"),
        ])
        let results = search(index, "love")
        XCTAssertEqual(titles(results), ["Love", "Some Love Story", "Lovely Day", "Glove Box"])
        XCTAssertTrue(results.allSatisfy { $0.matchScore > 0 && $0.matchScore <= 1 })
        XCTAssertGreaterThan(results[0].matchScore, results[3].matchScore)
        XCTAssertEqual(search(index, "").first?.matchScore, 1)
    }

    func testQueryTextIsCappedAndGarbageDoesNotCrash() {
        let long = String(repeating: "tizita ", count: 200)
        XCTAssertNoThrow(_ = search(library, long))
        XCTAssertNoThrow(_ = search(library, "\u{0}\u{1}\u{7F} \u{200B}"))
        XCTAssertNoThrow(_ = search(library, String(repeating: "ab", count: 500)))
        XCTAssertTrue(search(library, "!!! ???").count == 6, "text with no letters is no query")
    }

    // MARK: Filters

    func testOriginFilter() {
        XCTAssertEqual(search(library, "", filters: TrackFilters(origins: [.history])).count, 1)
        XCTAssertEqual(search(library, "", filters: TrackFilters(origins: [.library, .youTubeMusic])).count, 5)
        XCTAssertEqual(search(library, "", filters: TrackFilters(origins: [.spotify])).count, 0)
    }

    func testBPMRangeFilterExcludesUnknownTempo() {
        var index = library
        index.upsert([song("/nobpm", "Mystery")])
        let range = TrackFilters.tempoWindow(around: 125, tolerance: 0.04)
        XCTAssertEqual(range?.lowerBound ?? 0, 120, accuracy: 1e-9)
        XCTAssertEqual(range?.upperBound ?? 0, 130, accuracy: 1e-9)
        XCTAssertEqual(Set(titles(search(index, "", filters: TrackFilters(bpmRange: range)))),
                       ["Addis Sunrise", "Blue Monday", "Café del Mar"])     // 124, 130 (inclusive), 126
        XCTAssertNil(TrackFilters.tempoWindow(around: nil))
        XCTAssertNil(TrackFilters.tempoWindow(around: 0))
    }

    func testGenreFilterIsCaseAndDiacriticInsensitive() {
        XCTAssertEqual(Set(titles(search(library, "", filters: TrackFilters(genre: "ethiopian")))), ["Tizita", "Addis Sunrise"])
        XCTAssertEqual(titles(search(library, "", filters: TrackFilters(genre: "JAZZ"))), ["Addis Sunrise"])
        XCTAssertTrue(search(library, "", filters: TrackFilters(genre: "metal")).isEmpty)
        XCTAssertEqual(search(library, "", filters: TrackFilters(genre: "  ")).count, 6, "a blank genre is no filter")
    }

    func testEnergyFilter() {
        XCTAssertEqual(Set(titles(search(library, "", filters: TrackFilters(energyRange: 0.75...1.0)))),
                       ["Blue Monday", "Café del Mar"])
        var index = library
        index.upsert([song("/noenergy", "No energy")])
        XCTAssertFalse(titles(search(index, "", filters: TrackFilters(energyRange: 0...1))).contains("No energy"))
    }

    func testFitsDeckKeepsOnlySongsThatMixWithTheReference() {
        let reference = MixFitTrack(bpm: 125, key: key("8A"), energy: 0.7)
        let fits = search(library, "", filters: TrackFilters(fitsDeck: .a), reference: reference)
        // 124 bpm + 9A (match), 126 bpm + 8A; 130 bpm / 2A clashes and is too far; 96 and 119 bpm are off tempo.
        XCTAssertEqual(Set(titles(fits)), ["Addis Sunrise", "Café del Mar"])
        XCTAssertTrue(fits.allSatisfy { $0.fit != nil })
    }

    func testFitsDeckWithNothingToCompareIsIgnored() {
        XCTAssertEqual(search(library, "", filters: TrackFilters(fitsDeck: .b), reference: nil).count, 6)
        XCTAssertEqual(search(library, "", filters: TrackFilters(fitsDeck: .b), reference: MixFitTrack()).count, 6)
    }

    func testFiltersCombineWithText() {
        let filters = TrackFilters(bpmRange: 110...130, genre: "dance", origins: [.library])
        XCTAssertEqual(titles(search(library, "monday", filters: filters)), ["Blue Monday"])
        XCTAssertEqual(titles(search(library, "energy", filters: filters)), ["Café del Mar"])
        XCTAssertTrue(search(library, "tizita", filters: filters).isEmpty, "the text matches but the chips do not")
        XCTAssertTrue(search(library, "monday", filters: TrackFilters(genre: "rock")).isEmpty)
    }

    // MARK: Sorting

    func testBestFitSortOrdersByTheSharedScore() {
        let reference = MixFitTrack(bpm: 125, key: key("8A"), energy: 0.7)
        let results = search(library, "", reference: reference)
        XCTAssertEqual(titles(results).first, "Café del Mar", "126 bpm, same key")
        let scores = results.compactMap { $0.fit?.score }
        XCTAssertEqual(scores, scores.sorted(by: >), "best first")
        XCTAssertEqual(titles(results).last, "Tizita", "96 bpm is the worst tempo fit")
        let worstFirst = search(library, "", sort: TrackSort(key: .bestFit, ascending: false), reference: reference)
        XCTAssertEqual(titles(worstFirst), titles(results).reversed().map { $0 })
    }

    func testBestFitWithoutAReferenceKeepsTheOrder() {
        XCTAssertEqual(titles(search(library, "")), ["Tizita", "Addis Sunrise", "Blue Monday", "Don't Stop Believin'",
                                                      "Café del Mar", "Never Gonna Give You Up"])
    }

    func testBestFitWithTextLetsTheMatchLead() {
        let reference = MixFitTrack(bpm: 125, key: key("8A"), energy: 0.7)
        let index = TrackIndex(records: [
            song("/1", "Midnight Train", "A", bpm: 90),      // a poor fit
            song("/2", "Midnight", "B", bpm: 125, key: key("8A")),
        ])
        XCTAssertEqual(titles(search(index, "midnight", reference: reference)), ["Midnight", "Midnight Train"])
    }

    func testColumnSortsAscendingAndDescendingWithMissingValuesLast() {
        var index = library
        index.upsert([song("/none", "Zzz Unknown")])
        func order(_ key: TrackSortKey, _ ascending: Bool = true) -> [String] {
            titles(search(index, "", sort: TrackSort(key: key, ascending: ascending)))
        }
        XCTAssertEqual(Array(order(.bpm).prefix(3)), ["Tizita", "Never Gonna Give You Up", "Don't Stop Believin'"])
        XCTAssertEqual(order(.bpm).last, "Zzz Unknown")
        XCTAssertEqual(Array(order(.bpm, false).prefix(2)), ["Blue Monday", "Café del Mar"])
        XCTAssertEqual(order(.bpm, false).last, "Zzz Unknown", "songs with no tempo stay last in both directions")
        XCTAssertEqual(order(.time).first, "Never Gonna Give You Up")
        XCTAssertEqual(order(.time, false).first, "Café del Mar")
        XCTAssertEqual(order(.energy).first, "Tizita")
        XCTAssertEqual(order(.energy, false).first, "Blue Monday")
        XCTAssertEqual(order(.key).first, "Blue Monday", "2A is the lowest Camelot number")
        XCTAssertEqual(order(.source).last, "Never Gonna Give You Up", "library songs before history")
        XCTAssertEqual(order(.position, false).first, "Zzz Unknown")
    }

    func testTitleAndArtistSortsIgnoreCaseAndDiacritics() {
        let index = TrackIndex(records: [song("/1", "banana", "Zed"), song("/2", "Äpple", "Amy"), song("/3", "Cherry", "amy")])
        XCTAssertEqual(titles(search(index, "", sort: TrackSort(key: .title))), ["Äpple", "banana", "Cherry"])
        XCTAssertEqual(titles(search(index, "", sort: TrackSort(key: .title, ascending: false))), ["Cherry", "banana", "Äpple"])
        XCTAssertEqual(titles(search(index, "", sort: TrackSort(key: .artist))), ["Äpple", "Cherry", "banana"],
                       "same artist (any case) falls back to the title")
    }

    func testLimitAppliesAfterSorting() {
        let reference = MixFitTrack(bpm: 125, key: key("8A"))
        let top = search(library, "", limit: 2, reference: reference)
        XCTAssertEqual(top.count, 2)
        XCTAssertEqual(titles(top), Array(titles(search(library, "", reference: reference)).prefix(2)))
    }

    func testSearchWithinAnOrderedSubsetUsesThatOrder() {
        let results = library.search(TrackSearchQuery(sort: TrackSort(key: .position)), reference: nil,
                                     within: ["/3", "/1", "missing", "/3", "/2"])
        XCTAssertEqual(titles(results), ["Blue Monday", "Tizita", "Addis Sunrise"])
        XCTAssertEqual(titles(library.search(TrackSearchQuery(text: "tiz"), reference: nil, within: ["/2", "/3"])), [])
    }

    // MARK: Storage

    func testUpsertKeepsPositionAndRemoveReindexes() {
        var index = library
        index.upsert([song("/2", "Addis Sunrise (Remix)", "Lij Dawit")])
        XCTAssertEqual(index.count, 6)
        XCTAssertEqual(index.records[1].title, "Addis Sunrise (Remix)")
        XCTAssertEqual(titles(search(index, "remix")), ["Addis Sunrise (Remix)"])
        XCTAssertTrue(search(index, "sunrise").count == 1)
        index.remove(ids: ["/1", "/3", "nope"])
        XCTAssertEqual(index.count, 4)
        XCTAssertNil(index.record(id: "/1"))
        XCTAssertEqual(index.record(id: "/4")?.title, "Don't Stop Believin'")
        XCTAssertTrue(search(index, "tizita").isEmpty)
        XCTAssertEqual(titles(search(index, "")).count, 4)
        XCTAssertEqual(index.records.map(\.id), ["/2", "/4", "/5", "dQw4w9WgXcQ"])
    }

    func testIndexesAreEqualWhenTheyHoldTheSameSongs() {
        XCTAssertEqual(library, TrackIndex(records: library.records))
        var other = library
        other.remove(ids: ["/1"])
        XCTAssertNotEqual(library, other)
    }

    func testCountsAndTopGenres() {
        XCTAssertEqual(library.countsByOrigin()[.library], 5)
        XCTAssertEqual(library.countsByOrigin()[.history], 1)
        XCTAssertEqual(library.topGenres(limit: 2), ["Dance", "Ethiopian"], "two songs each, then by name")
        XCTAssertEqual(library.topGenres(limit: 0), [])
    }

    func testRecordsAreCappedAndValidated() {
        let record = TrackRecord(source: .local(path: "/x"), title: String(repeating: "t", count: 1_000), artist: "",
                                 durationSeconds: -3, bpm: .nan, energy: 4)
        XCTAssertEqual(record.title.count, TrackRecord.maxTextLength)
        XCTAssertNil(record.durationSeconds)
        XCTAssertNil(record.bpm)
        XCTAssertEqual(record.energy, 1)
    }

    // MARK: Budget

    /// A reproducible library of `count` songs with the usual spread of tempo, key, energy and genre.
    private func bigLibrary(_ count: Int) -> TrackIndex {
        var generator = SystemRandomNumberGeneratorSeeded(seed: 42)
        let first = ["midnight", "golden", "blue", "electric", "silent", "wild", "lonely", "sweet", "broken", "shining",
                     "tizita", "addis", "ethiopia", "summer", "winter", "dancing", "burning", "falling", "rising", "secret"]
        let second = ["love", "dream", "river", "city", "heart", "fire", "rain", "night", "morning", "road", "sky",
                      "garden", "mountain", "ocean", "shadow", "light", "voice", "echo", "storm", "paradise"]
        let artists = ["Aster Aweke", "Mulatu Astatke", "Teddy Afro", "Gigi", "Hamelmal Abate", "Neway Debebe",
                       "The Midnight Band", "Blue Orchid", "Kora Collective", "Selam", "Nova", "Ember Hill"]
        let genres = ["Ethiopian", "Dance", "Pop", "Rock", "Jazz", "Hip-Hop", "R&B"]
        var records: [TrackRecord] = []
        records.reserveCapacity(count)
        for i in 0..<count {
            let title = "\(first[Int(generator.next() % 20)]) \(second[Int(generator.next() % 20)]) \(i % 97)"
            records.append(TrackRecord(
                source: .local(path: "/Music/\(i).mp3"), origin: i % 9 == 0 ? .history : .library, title: title,
                artist: artists[Int(generator.next() % 12)], durationSeconds: 150 + Double(generator.next() % 200),
                bpm: 70 + Double(generator.next() % 100), key: key("\(1 + Int(generator.next() % 12))\(generator.next() % 2 == 0 ? "A" : "B")"),
                energy: Double(generator.next() % 100) / 100, genreTags: [genres[Int(generator.next() % 7)]]))
        }
        return TrackIndex(records: records)
    }

    /// The fuzzy search over 10,000 songs stays under 10 ms (crate plan §5). An unoptimised debug build (which is
    /// what `swift test` runs) is given 15x as long (it measures 40-60 ms there; at -O every search takes about 1 ms).
    func testSearchOver10000SongsStaysUnderTheBudget() {
        let index = bigLibrary(10_000)
        XCTAssertEqual(index.count, 10_000)
        let reference = MixFitTrack(bpm: 124, key: key("8A"), energy: 0.7)
        #if DEBUG
        let budget = 0.150
        #else
        let budget = 0.010
        #endif
        let clock = ContinuousClock()
        func best(of runs: Int = 7, _ body: () -> Int) -> (seconds: Double, count: Int) {
            var fastest = Double.infinity
            var count = 0
            for _ in 0..<runs {
                var n = 0
                let elapsed = clock.measure { n = body() }
                fastest = min(fastest, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
                count = n
            }
            return (fastest, count)
        }

        // Text with a typo (the slow path), a transliteration, filters, and the fit sort.
        let typo = best { index.search(TrackSearchQuery(text: "midnght love"), reference: reference).count }
        let prefix = best { index.search(TrackSearchQuery(text: "tiz love", limit: 200), reference: reference).count }
        let translit = best { index.search(TrackSearchQuery(text: "asther awekey"), reference: reference).count }
        let filtered = best {
            index.search(TrackSearchQuery(text: "love", filters: TrackFilters(bpmRange: 110...140, genre: "dance", origins: [.library])),
                         reference: reference).count
        }
        let bestFit = best { index.search(TrackSearchQuery(sort: TrackSort(key: .bestFit)), reference: reference).count }
        let bpmSort = best { index.search(TrackSearchQuery(sort: TrackSort(key: .bpm, ascending: false)), reference: nil).count }
        let titleSort = best(of: 3) { index.search(TrackSearchQuery(sort: TrackSort(key: .title)), reference: nil).count }

        XCTAssertGreaterThan(typo.count, 0)
        XCTAssertGreaterThan(prefix.count, 0)
        XCTAssertGreaterThan(translit.count, 0)
        XCTAssertEqual(bestFit.count, 10_000)
        XCTAssertEqual(bpmSort.count, 10_000)
        XCTAssertLessThan(typo.seconds, budget, "typo search")
        XCTAssertLessThan(prefix.seconds, budget, "prefix search with limit")
        XCTAssertLessThan(translit.seconds, budget, "transliteration search")
        XCTAssertLessThan(filtered.seconds, budget, "filtered search")
        XCTAssertLessThan(bestFit.seconds, budget * 2, "best-fit sort of everything")
        XCTAssertLessThan(bpmSort.seconds, budget * 2, "numeric sort of everything")
        XCTAssertLessThan(titleSort.seconds, budget * 6, "title sort of everything")
    }

    func testBuildingTheIndexOf10000SongsIsFastEnoughToIngestInChunks() {
        let clock = ContinuousClock()
        var index = TrackIndex()
        let records = bigLibrary(2_000).records
        let elapsed = clock.measure { index.upsert(records) }
        // 2,000 records in well under a second even unoptimised: the app ingests 400 at a time.
        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertEqual(index.count, 2_000)
    }

    // MARK: Record builders

    func testFilenamePartsMatchTheQueueIntakeRule() {
        XCTAssertEqual(TrackRecordBuilder.filenameParts(path: "/Music/Aster Aweke - Tizita.mp3").artist, "Aster Aweke")
        XCTAssertEqual(TrackRecordBuilder.filenameParts(path: "/Music/Aster Aweke - Tizita.mp3").title, "Tizita")
        XCTAssertEqual(TrackRecordBuilder.filenameParts(path: "/Music/Just A Title.m4a").title, "Just A Title")
        XCTAssertEqual(TrackRecordBuilder.filenameParts(path: "/Music/Just A Title.m4a").artist, "")
        XCTAssertEqual(TrackRecordBuilder.filenameParts(path: "/Music/A - B - C.wav").title, "B - C")
        XCTAssertEqual(TrackRecordBuilder.filenameParts(path: "/Music/ - Lonely.wav").title, " - Lonely")
    }

    func testLocalRecordCombinesTagsAnalysisAndMemory() {
        var analysis = TrackAnalysis(source: .offline, durationSeconds: 200,
                                     grid: BeatGrid(bpm: 62, firstBeatSeconds: 0, confidence: 0.9), key: key("8A"),
                                     energy: EnergyProfile(score: 10, curve: [], vocalPresence: [], curveIsPerBar: true))
        var memory = TrackMemory(trackID: "/Music/x.mp3", lastPlayed: Date(timeIntervalSince1970: 1_700_000_000))
        memory.tempoMultiplier = 2
        let tags = LocalTrackTags(title: "  Real\u{0} Title ", artist: "Real Artist", genre: "Hip-Hop/Rap;(17)", durationSeconds: 199)
        var record = TrackRecordBuilder.localRecord(path: "/Music/x.mp3", tags: tags, analysis: analysis, memory: memory,
                                                    hasWaveform: true)
        XCTAssertEqual(record.title, "Real Title")
        XCTAssertEqual(record.artist, "Real Artist")
        XCTAssertEqual(record.origin, .library)
        XCTAssertEqual(record.bpm ?? 0, 124, accuracy: 1e-9, "the half-time correction applies")
        XCTAssertEqual(record.energy ?? 0, 1, accuracy: 1e-9, "score 10 is full energy")
        XCTAssertEqual(record.genreTags, ["Hip-Hop", "Rap"], "numeric ID3v1 codes are dropped")
        XCTAssertEqual(record.durationSeconds, 199)
        XCTAssertEqual(record.lastPlayedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue(record.hasWaveform)

        memory.bpmOverride = 128
        record = TrackRecordBuilder.localRecord(path: "/Music/x.mp3", analysis: analysis, memory: memory)
        XCTAssertEqual(record.bpm, 128, "an exact override wins")
        XCTAssertEqual(record.title, "x", "no tags: the file name")
        analysis.energy = EnergyProfile(score: 1, curve: [], vocalPresence: [], curveIsPerBar: true)
        XCTAssertEqual(TrackRecordBuilder.localRecord(path: "/a.mp3", analysis: analysis).energy, 0)
        XCTAssertNil(TrackRecordBuilder.localRecord(path: "/a.mp3", memory: TrackMemory(trackID: "/a.mp3", lastPlayed: Date(timeIntervalSince1970: 0))).lastPlayedAt,
                     "analysis creates memories stamped at the epoch: not a play")
    }

    func testGenreTagsFromEthiopicScriptAndTheGenreGuidance() {
        XCTAssertTrue(TrackRecordBuilder.genreTags(fileGenre: nil, title: "ትዝታ", artist: "").contains("Ethiopian"))
        XCTAssertTrue(TrackRecordBuilder.genreTags(fileGenre: nil, title: "Tizita", artist: "Aster Aweke").contains("Ethiopian"),
                      "an artist the Ethiopian guidance names")
        XCTAssertEqual(TrackRecordBuilder.genreTags(fileGenre: "Pop; pop ,POP", title: "x", artist: "y"), ["Pop"])
        XCTAssertEqual(TrackRecordBuilder.genreTags(fileGenre: nil, title: "x", artist: "nobody known").count, 0)
        XCTAssertLessThanOrEqual(TrackRecordBuilder.genreTags(fileGenre: (0..<40).map { "g\($0)" }.joined(separator: "/"),
                                                              title: "", artist: "").count, 12)
    }

    func testHistoryRecordsKeepTheSourceKindAndPlayTime() {
        let when = Date(timeIntervalSince1970: 1_700_000_500)
        let yt = MixHistoryEntry(deck: .a, track: TrackMetadata(id: "dQw4w9WgXcQ", title: "Never Gonna", artist: "Rick",
                                                                 artworkURL: "https://i.ytimg.com/vi/x.jpg", duration: 213,
                                                                 source: .youtubeMusic(videoID: "dQw4w9WgXcQ", url: "u"),
                                                                 detectedBPM: 113), playedAt: when)
        let record = TrackRecordBuilder.historyRecord(yt, memory: nil)
        XCTAssertEqual(record?.origin, .history)
        XCTAssertEqual(record?.source, .youtube(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(record?.bpm, 113)
        XCTAssertEqual(record?.lastPlayedAt, when)
        XCTAssertEqual(record?.artworkURL, "https://i.ytimg.com/vi/x.jpg")
        var learned = TrackMemory(trackID: "dQw4w9WgXcQ")
        learned.learnedWaveform = [WaveformSlice(low: 0.5, mid: 0.5, high: 0.5, peak: 0.5)]
        XCTAssertEqual(TrackRecordBuilder.historyRecord(yt, memory: learned)?.hasWaveform, true)
        XCTAssertEqual(TrackRecordBuilder.historyRecord(yt, memory: nil)?.hasWaveform, false)

        let sp = MixHistoryEntry(deck: .b, track: TrackMetadata(id: "sp:" + String(repeating: "a", count: 22), title: "S", artist: "",
                                                                 duration: 0, source: .stream(service: .spotify,
                                                                                              trackID: String(repeating: "a", count: 22), url: "u")))
        XCTAssertEqual(TrackRecordBuilder.historyRecord(sp, memory: nil)?.source,
                       .stream(service: .spotify, trackID: String(repeating: "a", count: 22)))
        XCTAssertNil(TrackRecordBuilder.historyRecord(MixHistoryEntry(deck: .a, track: TrackMetadata(id: "x", title: "t", artist: "")), memory: nil))
        let bad = MixHistoryEntry(deck: .a, track: TrackMetadata(id: "x", title: "t", artist: "", source: .youtubeMusic(videoID: "short", url: "u")))
        XCTAssertNil(TrackRecordBuilder.historyRecord(bad, memory: nil), "an invalid video ID is never indexed")
        let relative = MixHistoryEntry(deck: .a, track: TrackMetadata(id: "x", title: "t", artist: "", source: .localFile(path: "relative.mp3")))
        XCTAssertNil(TrackRecordBuilder.historyRecord(relative, memory: nil))
    }

    func testKeysFromMemoriesAndRecordsFromThem() {
        XCTAssertEqual(TrackRecordBuilder.source(fromTrackID: "/Music/a.mp3"), .local(path: "/Music/a.mp3"))
        XCTAssertEqual(TrackRecordBuilder.source(fromTrackID: "dQw4w9WgXcQ"), .youtube(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(TrackRecordBuilder.source(fromTrackID: "sp:" + String(repeating: "Z", count: 22)),
                       .stream(service: .spotify, trackID: String(repeating: "Z", count: 22)))
        XCTAssertEqual(TrackRecordBuilder.source(fromTrackID: "am:12345"), .stream(service: .appleMusic, trackID: "12345"))
        XCTAssertNil(TrackRecordBuilder.source(fromTrackID: "sp:short"))
        XCTAssertNil(TrackRecordBuilder.source(fromTrackID: "garbage"))
        XCTAssertNil(TrackRecordBuilder.source(fromTrackID: ""))

        let played = TrackMemory(trackID: "/Music/a.mp3", title: "A", artist: "B", lastPlayed: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(TrackRecordBuilder.memoryRecord(played)?.origin, .history)
        XCTAssertNil(TrackRecordBuilder.memoryRecord(TrackMemory(trackID: "/Music/a.mp3", title: "A", lastPlayed: Date(timeIntervalSince1970: 0))),
                     "never played")
        XCTAssertNil(TrackRecordBuilder.memoryRecord(TrackMemory(trackID: "/Music/a.mp3", title: "", lastPlayed: Date())), "no title")
    }

    func testMergingKeepsTheStrongestOriginAndFillsGaps() {
        let library = TrackRecord(source: .local(path: "/a"), origin: .library, title: "Tagged Title", artist: "Tagged", bpm: nil)
        let history = TrackRecord(source: .local(path: "/a"), origin: .history, title: "File Name", artist: "", durationSeconds: 100,
                                  bpm: 120, lastPlayedAt: Date(timeIntervalSince1970: 5_000), hasWaveform: true)
        let merged = TrackRecordBuilder.merging(library, with: history)
        XCTAssertEqual(merged.origin, .library)
        XCTAssertEqual(merged.title, "Tagged Title")
        XCTAssertEqual(merged.bpm, 120)
        XCTAssertEqual(merged.durationSeconds, 100)
        XCTAssertEqual(merged.lastPlayedAt, Date(timeIntervalSince1970: 5_000))
        XCTAssertTrue(merged.hasWaveform)

        let stream = TrackRecord(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Crate", artist: "", artworkURL: "https://x/y.jpg")
        let played = TrackRecord(source: .youtube(videoID: "dQw4w9WgXcQ"), origin: .history, title: "Played", artist: "A")
        let both = TrackRecordBuilder.merging(stream, with: played)
        XCTAssertEqual(both.origin, .history)
        XCTAssertEqual(both.title, "Played")
        XCTAssertEqual(both.artworkURL, "https://x/y.jpg")
        XCTAssertEqual(TrackRecordBuilder.merging(nil, with: played), played)
    }

    func testRefreshedFillsAnalysisWithoutLosingKnownFacts() {
        let record = TrackRecord(source: .local(path: "/a"), title: "A", artist: "B", bpm: 100, genreTags: ["Pop"])
        let analysis = TrackAnalysis(source: .offline, durationSeconds: 180, grid: nil, key: key("5A"))
        let refreshed = TrackRecordBuilder.refreshed(record, analysis: analysis, memory: nil, hasWaveform: true)
        XCTAssertEqual(refreshed.bpm, 100, "no new tempo: the old one stays")
        XCTAssertEqual(refreshed.key?.camelot, "5A")
        XCTAssertEqual(refreshed.durationSeconds, 180)
        XCTAssertTrue(refreshed.hasWaveform)
        XCTAssertEqual(refreshed.genreTags, ["Pop"])
        XCTAssertTrue(TrackRecordBuilder.refreshed(refreshed, analysis: nil, memory: nil, hasWaveform: nil).hasWaveform,
                      "a known waveform is never forgotten")
    }

    func testStreamingArtworkMustBeHTTPS() {
        XCTAssertNil(TrackRecordBuilder.safeArtwork("http://x.com/a.jpg"))
        XCTAssertNil(TrackRecordBuilder.safeArtwork("javascript:alert(1)"))
        XCTAssertNil(TrackRecordBuilder.safeArtwork("https://x.com/a b.jpg"))
        XCTAssertNil(TrackRecordBuilder.safeArtwork("https://" + String(repeating: "a", count: 3_000)))
        XCTAssertEqual(TrackRecordBuilder.safeArtwork("https://i.ytimg.com/vi/x/hq.jpg"), "https://i.ytimg.com/vi/x/hq.jpg")
    }
}

/// SplitMix64, so the big library is the same on every run.
private struct SystemRandomNumberGeneratorSeeded {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// E2 fix: an analysis that came from `AnalysisService` already carries the half / double-time correction; the
/// record must take its tempo as it is (never apply the memory's multiplier a second time).
final class TrackRecordCorrectedTempoTests: XCTestCase {
    private func raw(_ bpm: Double) -> TrackAnalysis {
        TrackAnalysis(source: .offline, durationSeconds: 200,
                      grid: BeatGrid(bpm: bpm, firstBeatSeconds: 0.1, confidence: 0.9))
    }

    private func check(multiplier: Double, expected: Double, file: StaticString = #filePath, line: UInt = #line) {
        var memory = TrackMemory(trackID: "/a")
        memory.tempoMultiplier = multiplier
        let corrected = raw(87).applyingTempoMultiplier(multiplier)
        XCTAssertEqual(corrected.grid?.bpm ?? 0, expected, accuracy: 0.01, file: file, line: line)
        let existing = TrackRecord(source: .local(path: "/a"), title: "A", artist: "B", bpm: expected)

        let record = TrackRecordBuilder.refreshed(existing, analysis: corrected, memory: memory, hasWaveform: nil,
                                                  analysisIsCorrected: true)
        XCTAssertEqual(record.bpm ?? 0, expected, accuracy: 0.01, "corrected analysis, correction not repeated", file: file, line: line)

        // The raw path (stored analysis + memory) agrees with it.
        let fromRaw = TrackRecordBuilder.refreshed(existing, analysis: raw(87), memory: memory, hasWaveform: nil)
        XCTAssertEqual(fromRaw.bpm ?? 0, expected, accuracy: 0.01, file: file, line: line)
    }

    func testDoubleTimeIsNotAppliedTwice() { check(multiplier: 2, expected: 174) }

    func testHalfTimeIsNotAppliedTwice() { check(multiplier: 0.5, expected: 43.5) }

    func testExactOverrideStillWinsOnCorrectedAnalysis() {
        var memory = TrackMemory(trackID: "/a")
        memory.bpmOverride = 120
        memory.tempoMultiplier = 2
        let existing = TrackRecord(source: .local(path: "/a"), title: "A", artist: "B")
        let record = TrackRecordBuilder.refreshed(existing, analysis: raw(87), memory: memory, hasWaveform: nil,
                                                  analysisIsCorrected: true)
        XCTAssertEqual(record.bpm, 120)
    }
}
