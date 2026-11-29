import XCTest
@testable import LyraCore

/// AI DJ B3: the candidate ranker (features, scoring, determinism) and its feedback learning.
@MainActor
final class CandidateRankerTests: XCTestCase {
    // MARK: - Helpers

    private func tempURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ranker-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("ai_ranker.json")
    }

    private func makeRanker(url: URL? = nil, exploration: Double = 0) -> CandidateRanker {
        let ranker = CandidateRanker(storageURL: url ?? tempURL(), randomSource: RankerSeededGenerator(seed: 7))
        ranker.exploration = exploration
        return ranker
    }

    private func context(_ genre: AIDJGenre = .pop, target: Double = 7, eraBias: Double = 0,
                         previous: TrackCandidate? = nil, previousAnalysis: TrackAnalysis? = nil,
                         played: Set<String> = [], recent: [String] = []) -> RankingContext {
        RankingContext(profile: GenreProfileCatalog.profile(for: genre),
                       request: AIDJSessionRequest(genre: genre, eraBias: eraBias), targetEnergy: target,
                       previous: previous, previousAnalysis: previousAnalysis, playedVideoIDs: played, recentArtists: recent)
    }

    private func song(_ n: Int, artist: String? = nil, plays: Int64? = nil, views: Int64? = nil, likes: Int64? = nil,
                      listeners: Int64? = nil, year: Int? = nil, energy: Double? = nil, bpm: Double? = nil) -> TrackCandidate {
        TrackCandidate(videoID: AIDJFixtures.videoID(n), title: "Song \(n)", artist: artist ?? "Artist \(n)",
                       durationSeconds: 200, year: year,
                       popularity: PopularitySignals(youtubePlays: plays, youtubeViews: views, youtubeLikes: likes,
                                                     lastFMListeners: listeners),
                       estimatedEnergy: energy, estimatedBPM: bpm)
    }

    private func features(_ ranker: CandidateRanker, _ c: TrackCandidate, _ ctx: RankingContext) -> RankerFeatures {
        features(ranker, c, in: [c], ctx)
    }

    private func features(_ ranker: CandidateRanker, _ c: TrackCandidate, in pool: [TrackCandidate],
                          _ ctx: RankingContext) -> RankerFeatures {
        ranker.rank(pool, context: ctx).first { $0.candidate.videoID == c.videoID }!.features
    }

    private func key(_ camelot: String, confidence: Double = 1) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor, confidence: confidence)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot")
    }

    private func analysis(bpm: Double? = nil, key: MusicalKey? = nil, energy: Double? = nil) -> TrackAnalysis {
        TrackAnalysis(source: .offline, durationSeconds: 200,
                      grid: bpm.map { BeatGrid(bpm: $0, firstBeatSeconds: 0, confidence: 0.9) }, key: key,
                      energy: energy.map { EnergyProfile(score: $0, curve: [], vocalPresence: [], curveIsPerBar: true) })
    }

    // MARK: - Popularity

    func testPopularityIsPercentileOfLogPlaysAcrossThePool() {
        let ranker = makeRanker()
        let pool = [song(1, plays: 1_000), song(2, plays: 100_000), song(3, plays: 10_000_000), song(4, plays: 10_000)]
        let ranked = ranker.rank(pool, context: context())
        let pop = Dictionary(uniqueKeysWithValues: ranked.map { ($0.candidate.videoID, $0.features.popularity) })
        XCTAssertLessThan(pop[AIDJFixtures.videoID(1)]!, pop[AIDJFixtures.videoID(4)]!)
        XCTAssertLessThan(pop[AIDJFixtures.videoID(4)]!, pop[AIDJFixtures.videoID(2)]!)
        XCTAssertLessThan(pop[AIDJFixtures.videoID(2)]!, pop[AIDJFixtures.videoID(3)]!)
        XCTAssertEqual(pop[AIDJFixtures.videoID(3)]!, 0.875, accuracy: 1e-9)   // mid-rank percentile of 4
        XCTAssertEqual(pop[AIDJFixtures.videoID(1)]!, 0.125, accuracy: 1e-9)
    }

    func testNoSignalsGivesPointThreeFive() {
        let ranker = makeRanker()
        let f = features(ranker, song(1), in: [song(1), song(2, plays: 500)], context())
        XCTAssertEqual(f.popularity, 0.35, accuracy: 1e-9)
    }

    func testBestOfViewsAndPlaysIsUsed() {
        let ranker = makeRanker()
        let pool = [song(1, plays: 1_000, views: 9_000_000), song(2, plays: 2_000_000), song(3, plays: 5_000)]
        let ranked = ranker.rank(pool, context: context())
        let pop = Dictionary(uniqueKeysWithValues: ranked.map { ($0.candidate.videoID, $0.features.popularity) })
        XCTAssertGreaterThan(pop[AIDJFixtures.videoID(1)]!, pop[AIDJFixtures.videoID(2)]!)
    }

    func testLikeRatioAddsASmallBonus() {
        let ranker = makeRanker()
        let pool = [song(1, views: 1_000_000, likes: 40_000), song(2, views: 1_000_000, likes: 1_000), song(3, views: 10)]
        let ranked = ranker.rank(pool, context: context())
        let pop = Dictionary(uniqueKeysWithValues: ranked.map { ($0.candidate.videoID, $0.features.popularity) })
        let a = pop[AIDJFixtures.videoID(1)]!, b = pop[AIDJFixtures.videoID(2)]!
        XCTAssertGreaterThan(a, b)
        XCTAssertLessThanOrEqual(a - b, 0.1 + 0.5 + 1e-9)   // bonus is small; equal views tie at the percentile
        XCTAssertTrue(ranked.allSatisfy { (0...1).contains($0.features.popularity) })
    }

    func testLastFMListenersAreASecondSignal() {
        let ranker = makeRanker()
        // Same plays; listeners separate them.
        let pool = [song(1, plays: 1_000_000, listeners: 500), song(2, plays: 1_000_000, listeners: 900_000),
                    song(3, plays: 1_000_000, listeners: 20_000)]
        let ranked = ranker.rank(pool, context: context())
        let pop = Dictionary(uniqueKeysWithValues: ranked.map { ($0.candidate.videoID, $0.features.popularity) })
        XCTAssertGreaterThan(pop[AIDJFixtures.videoID(2)]!, pop[AIDJFixtures.videoID(3)]!)
        XCTAssertGreaterThan(pop[AIDJFixtures.videoID(3)]!, pop[AIDJFixtures.videoID(1)]!)

        // Listeners alone still count.
        let only = ranker.rank([song(4, listeners: 10), song(5, listeners: 1_000_000), song(6, listeners: 5_000)], context: context())
        XCTAssertEqual(only.first?.candidate.videoID, AIDJFixtures.videoID(5))
    }

    func testOldSongsAreNotBuriedByEraBucketPercentiles() {
        let ranker = makeRanker()
        // Golden-age songs have far fewer plays than recent uploads.
        let old = [song(1, plays: 20_000, year: 1972), song(2, plays: 60_000, year: 1975), song(3, plays: 900_000, year: 1969)]
        let new = [song(4, plays: 30_000_000, year: 2019), song(5, plays: 80_000_000, year: 2021), song(6, plays: 900_000_000, year: 2018)]
        let ranked = ranker.rank(old + new, context: context(.ethiopian))
        let pop = Dictionary(uniqueKeysWithValues: ranked.map { ($0.candidate.videoID, $0.features.popularity) })
        // Pool-wide the best old song would be only 0.58 percentile (4th of 6 by plays); in its bucket it is the top.
        XCTAssertEqual(pop[AIDJFixtures.videoID(3)]!, pop[AIDJFixtures.videoID(6)]!, accuracy: 1e-9)
        XCTAssertGreaterThan(pop[AIDJFixtures.videoID(3)]!, 0.8)
        XCTAssertEqual(pop[AIDJFixtures.videoID(1)]!, pop[AIDJFixtures.videoID(4)]!, accuracy: 1e-9)
    }

    func testSmallEraBucketsFallBackToTheWholePool() {
        let ranker = makeRanker()
        // Only two songs share the bucket: percentiles come from the pool instead.
        let pool = [song(1, plays: 100, year: 1970), song(2, plays: 200, year: 1971), song(3, plays: 10_000, year: 2018),
                    song(4, plays: 20_000, year: 2019), song(5, plays: 30_000, year: 2020), song(6, plays: 40_000, year: 2021)]
        let ranked = ranker.rank(pool, context: context(.ethiopian))
        let pop = Dictionary(uniqueKeysWithValues: ranked.map { ($0.candidate.videoID, $0.features.popularity) })
        XCTAssertLessThan(pop[AIDJFixtures.videoID(2)]!, 0.4)
    }

    // MARK: - Energy and tempo

    func testEnergyFit() {
        let ranker = makeRanker()
        let ctx = context(target: 7)
        XCTAssertEqual(features(ranker, song(1, energy: 7), ctx).energyFit, 1, accuracy: 1e-9)
        XCTAssertEqual(features(ranker, song(2, energy: 4), ctx).energyFit, 1 - 3.0 / 9, accuracy: 1e-9)
        XCTAssertEqual(features(ranker, song(3, energy: 10), ctx).energyFit, 1 - 3.0 / 9, accuracy: 1e-9)
        XCTAssertEqual(features(ranker, song(4, energy: 1), context(target: 10)).energyFit, 0, accuracy: 1e-9)
        XCTAssertEqual(features(ranker, song(5), ctx).energyFit, 0.5, accuracy: 1e-9)
    }

    func testEnergyFitPrefersAnalysisWhenTheCallerProvidesIt() {
        let ranker = makeRanker()
        let c = song(1, energy: 2)
        ranker.analysisLookup = { id in id == c.videoID ? self.analysis(energy: 8) : nil }
        XCTAssertEqual(features(ranker, c, context(target: 8)).energyFit, 1, accuracy: 1e-9)
    }

    func testTempoFit() {
        let ranker = makeRanker()
        let prev = song(0, bpm: 100)
        let ctx = context(previous: prev)
        func fit(_ bpm: Double?) -> Double { features(ranker, song(1, bpm: bpm), ctx).tempoFit }
        XCTAssertEqual(fit(100), 1, accuracy: 1e-9)
        XCTAssertEqual(fit(103), 1, accuracy: 1e-9)           // within 3 %
        XCTAssertEqual(fit(200), 1, accuracy: 1e-9)           // double time
        XCTAssertEqual(fit(50), 1, accuracy: 1e-9)            // half time
        XCTAssertEqual(fit(114), 0.5, accuracy: 1e-9)         // 14 %: halfway down the decay
        XCTAssertEqual(fit(125), 0, accuracy: 1e-9)           // 25 % and beyond
        XCTAssertEqual(fit(150), 0, accuracy: 1e-9)
        XCTAssertEqual(fit(nil), 0.5, accuracy: 1e-9)
        XCTAssertEqual(features(ranker, song(2, bpm: 100), context()).tempoFit, 0.5, accuracy: 1e-9)   // no previous song
    }

    func testTempoFitPrefersThePreviousAnalysisGrid() {
        let ranker = makeRanker()
        let ctx = context(previous: song(0, bpm: 140), previousAnalysis: analysis(bpm: 90))
        XCTAssertEqual(features(ranker, song(1, bpm: 90), ctx).tempoFit, 1, accuracy: 1e-9)
        XCTAssertEqual(features(ranker, song(2, bpm: 125), ctx).tempoFit, 0, accuracy: 1e-9)
    }

    // MARK: - Key

    func testKeyFitUsesHarmonicRulesWhenTheProfileAllowsIt() {
        let ranker = makeRanker()
        let c = song(1)
        let prevAnalysis = analysis(key: key("8A"))
        ranker.analysisLookup = { _ in self.analysis(key: self.key("9A")) }
        let near = features(ranker, c, context(.dance, previousAnalysis: prevAnalysis)).keyFit
        XCTAssertEqual(near, HarmonicRules.compatibility(from: key("8A"), to: key("9A")), accuracy: 1e-9)

        ranker.analysisLookup = { _ in self.analysis(key: self.key("2A")) }
        let far = features(ranker, c, context(.dance, previousAnalysis: prevAnalysis)).keyFit
        XCTAssertLessThan(far, 0.3)
        XCTAssertGreaterThan(near, far)
    }

    func testKeyFitIsNeutralWhenOffUnknownOrNotConfident() {
        let ranker = makeRanker()
        let c = song(1)
        let prevAnalysis = analysis(key: key("8A"))
        ranker.analysisLookup = { _ in self.analysis(key: self.key("8A")) }
        // Ethiopian and rock do not use key matching.
        XCTAssertEqual(features(ranker, c, context(.ethiopian, previousAnalysis: prevAnalysis)).keyFit, 0.5)
        XCTAssertEqual(features(ranker, c, context(.rock, previousAnalysis: prevAnalysis)).keyFit, 0.5)
        // No analysis for the candidate, or no previous key.
        ranker.analysisLookup = nil
        XCTAssertEqual(features(ranker, c, context(.dance, previousAnalysis: prevAnalysis)).keyFit, 0.5)
        ranker.analysisLookup = { _ in self.analysis(key: self.key("8A")) }
        XCTAssertEqual(features(ranker, c, context(.dance)).keyFit, 0.5)
        // Low detector confidence.
        ranker.analysisLookup = { _ in self.analysis(key: self.key("8A", confidence: 0.1)) }
        XCTAssertEqual(features(ranker, c, context(.dance, previousAnalysis: prevAnalysis)).keyFit, 0.5)
    }

    // MARK: - Novelty and spacing

    func testPlayedSongsRankLastEvenWithTheBestScore() {
        let ranker = makeRanker()
        let pool = [song(1, plays: 900_000_000, energy: 7), song(2, plays: 100, energy: 1), song(3, plays: 5_000, energy: 3)]
        let ranked = ranker.rank(pool, context: context(played: [AIDJFixtures.videoID(1)]))
        XCTAssertEqual(ranked.last?.candidate.videoID, AIDJFixtures.videoID(1))
        XCTAssertEqual(ranked.last?.features.novelty, 0)
        XCTAssertEqual(ranked.last?.score, 0)
        XCTAssertTrue(ranked.dropLast().allSatisfy { $0.features.novelty == 1 && $0.score > 0 })
        XCTAssertEqual(ranked.count, 3, "played songs are ranked last, not dropped")
    }

    func testArtistSpacing() {
        let ranker = makeRanker()
        func spacing(_ artist: String, recent: [String]) -> Double {
            features(ranker, song(1, artist: artist), context(recent: recent)).artistSpacing
        }
        let recent = ["A", "B", "C", "D", "E", "F", "G"]   // newest last: E F G are the last three, B C D the three before
        XCTAssertEqual(spacing("G", recent: recent), 0)
        XCTAssertEqual(spacing("E", recent: recent), 0)
        XCTAssertEqual(spacing("D", recent: recent), 0.5)
        XCTAssertEqual(spacing("B", recent: recent), 0.5)
        XCTAssertEqual(spacing("A", recent: recent), 1)   // 7th back: out of range
        XCTAssertEqual(spacing("Z", recent: recent), 1)
        XCTAssertEqual(spacing("Z", recent: []), 1)
    }

    func testArtistSpacingIgnoresCaseDiacriticsAndFeaturedCredits() {
        let ranker = makeRanker()
        let recent = ["Beyoncé", "Sigur Rós", "Daft Punk"]
        func spacing(_ artist: String) -> Double { features(ranker, song(1, artist: artist), context(recent: recent)).artistSpacing }
        XCTAssertEqual(spacing("BEYONCE"), 0)
        XCTAssertEqual(spacing("  sigur   ros "), 0)
        XCTAssertEqual(spacing("Daft Punk feat. Pharrell Williams"), 0)
        XCTAssertEqual(spacing("Other Artist"), 1)
    }

    // MARK: - Era balance

    func testEraBalance() {
        let span = 1960...2035
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: 1980, span: span, eraBias: 0), 1)
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: nil, span: span, eraBias: 0), 1)
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: nil, span: span, eraBias: 1), 0.5)
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: 2035, span: span, eraBias: 1), 1, accuracy: 1e-9)
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: 1960, span: span, eraBias: -1), 1, accuracy: 1e-9)
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: 1960, span: span, eraBias: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: 2035, span: span, eraBias: -1), 0, accuracy: 1e-9)
        let newer = RankerFeatureMath.eraBalance(year: 2020, span: span, eraBias: 1)
        let older = RankerFeatureMath.eraBalance(year: 1975, span: span, eraBias: 1)
        XCTAssertGreaterThan(newer, older)
        // Moderate biases fade in: half bias already counts fully, a tiny bias hardly matters.
        XCTAssertEqual(RankerFeatureMath.eraBalance(year: 1960, span: span, eraBias: 0.5), 0.25, accuracy: 1e-9)
        XCTAssertGreaterThan(RankerFeatureMath.eraBalance(year: 1960, span: span, eraBias: 0.05), 0.9)
    }

    func testEraBiasChangesTheRanking() {
        let ranker = makeRanker()
        let pool = [song(1, plays: 1_000_000, year: 1965), song(2, plays: 1_000_000, year: 2022)]
        let classic = ranker.rank(pool, context: context(.ethiopian, eraBias: -1))
        let modern = ranker.rank(pool, context: context(.ethiopian, eraBias: 1))
        XCTAssertEqual(classic.first?.candidate.videoID, AIDJFixtures.videoID(1))
        XCTAssertEqual(modern.first?.candidate.videoID, AIDJFixtures.videoID(2))
    }

    // MARK: - Scoring and determinism

    func testScoreIsTheWeightedSumTimesNovelty() {
        let ranker = makeRanker()
        let ctx = context(.pop, target: 7)
        let ranked = ranker.rank([song(1, plays: 1_000_000, year: 2015, energy: 7, bpm: 110)], context: ctx)
        let f = ranked[0].features
        let w = GenreProfileCatalog.defaultWeights(for: .pop)
        let expected = w.popularity * f.popularity + w.energyFit * f.energyFit + w.artistSpacing * f.artistSpacing
            + w.tempoFit * f.tempoFit + w.eraBalance * f.eraBalance + w.feedback * f.feedback + w.keyFit * f.keyFit
        XCTAssertEqual(ranked[0].score, expected, accuracy: 1e-9)
        XCTAssertTrue((0...1).contains(ranked[0].score))
    }

    func testFeaturesAreAlwaysInUnitRange() {
        let ranker = makeRanker()
        let pool = (1...30).map { song($0, plays: Int64($0 * $0 * 1000), year: 1950 + $0 * 3, energy: Double($0 % 12), bpm: Double(40 + $0 * 5)) }
        for genre in AIDJGenre.allCases {
            for r in ranker.rank(pool, context: context(genre, eraBias: 0.6, previous: pool[0], recent: ["Artist 3"])) {
                let f = r.features
                for v in [f.popularity, f.energyFit, f.tempoFit, f.keyFit, f.novelty, f.artistSpacing, f.eraBalance, f.feedback, r.score] {
                    XCTAssertTrue((0...1).contains(v), "\(genre.rawValue) \(v)")
                }
            }
        }
    }

    func testRankingIsDeterministicWithoutExploration() {
        let pool = (1...25).map { song($0, plays: Int64(($0 * 7919) % 5000 + 100) * 1000, year: 1970 + $0, energy: Double($0 % 10) + 1) }
        let ctx = context(.hipHop)
        let first = makeRanker().rank(pool, context: ctx).map(\.candidate.videoID)
        for _ in 0..<5 {
            XCTAssertEqual(makeRanker().rank(pool, context: ctx).map(\.candidate.videoID), first)
            XCTAssertEqual(makeRanker().rank(pool.reversed(), context: ctx).map(\.candidate.videoID), first,
                           "input order must not matter")
        }
    }

    func testTiesBreakByVideoID() {
        let ranker = makeRanker()
        let pool = [song(5, artist: "Same"), song(2, artist: "Same"), song(9, artist: "Same"), song(1, artist: "Same")]
        let ranked = ranker.rank(pool, context: context())
        XCTAssertEqual(ranked.map(\.candidate.videoID), [1, 2, 5, 9].map(AIDJFixtures.videoID))
    }

    func testEmptyPool() {
        XCTAssertTrue(makeRanker().rank([], context: context()).isEmpty)
    }

    func testRankingFavoursPopularSongsThatFitTheEnergyTarget() {
        let ranker = makeRanker()
        let pool = [song(1, plays: 50_000_000, energy: 9), song(2, plays: 50_000_000, energy: 5), song(3, plays: 100_000, energy: 5)]
        let ranked = ranker.rank(pool, context: context(.pop, target: 5))
        XCTAssertEqual(ranked.map(\.candidate.videoID), [2, 1, 3].map(AIDJFixtures.videoID))
    }

    // MARK: - Exploration

    func testExplorationIsReproducibleWithTheSameSeedAndVariesWithAnother() {
        let pool = (1...12).map { song($0, plays: Int64($0) * 100_000, energy: Double($0 % 9) + 1) }
        let ctx = context(.pop)
        func scores(seed: UInt64, exploration: Double) -> [Double] {
            let r = CandidateRanker(storageURL: tempURL(), randomSource: RankerSeededGenerator(seed: seed))
            r.exploration = exploration
            return r.rank(pool, context: ctx).map(\.score)
        }
        XCTAssertEqual(scores(seed: 11, exploration: 0.5), scores(seed: 11, exploration: 0.5))
        XCTAssertNotEqual(scores(seed: 11, exploration: 0.5), scores(seed: 12, exploration: 0.5))
        XCTAssertNotEqual(scores(seed: 11, exploration: 0.5), scores(seed: 11, exploration: 0))
        // Exploration 0 ignores the random source entirely.
        XCTAssertEqual(scores(seed: 1, exploration: 0), scores(seed: 2, exploration: 0))
    }

    func testExplorationShrinksAsFeedbackAccumulates() {
        let pool = (1...10).map { song($0, plays: Int64($0) * 100_000, energy: Double($0)) }
        let ctx = context(.pop)
        let neutral = RankerFeatures(popularity: 0.5, energyFit: 0.5, tempoFit: 0.5, keyFit: 0.5, novelty: 1,
                                     artistSpacing: 0.5, eraBalance: 0.5, feedback: 0.5)
        func spread(feedbackEvents: Int) -> Double {
            let url = tempURL()
            let trained = CandidateRanker(storageURL: url, randomSource: RankerSeededGenerator(seed: 3))
            trained.exploration = 0
            // Neutral features keep the weights put while the feedback count grows.
            for i in 0..<feedbackEvents {
                trained.learn(from: AIDJFeedbackEvent(feedback: i % 2 == 0 ? .love : .skip), features: neutral, genre: .pop)
            }
            let clean = trained.rank(pool, context: ctx).map(\.score)
            trained.exploration = 0.3
            let noisy = trained.rank(pool, context: ctx).map(\.score)
            return zip(noisy, clean).map { abs($0 - $1) }.reduce(0, +)
        }
        let early = spread(feedbackEvents: 0), late = spread(feedbackEvents: 400)
        XCTAssertGreaterThan(early, 0)
        XCTAssertLessThan(late, early * 0.5)
    }

    // MARK: - Learning

    private let popularFeatures = RankerFeatures(popularity: 1, energyFit: 0.2, tempoFit: 0.2, keyFit: 0.2, novelty: 1,
                                                 artistSpacing: 0.2, eraBalance: 0.2, feedback: 0.2)

    func testLoveMovesWeightsTowardTheFeaturesOfTheSong() {
        let ranker = makeRanker()
        let before = ranker.weights(for: .pop)
        ranker.learn(from: AIDJFeedbackEvent(feedback: .love, videoID: "x"), features: popularFeatures, genre: .pop)
        let after = ranker.weights(for: .pop)
        XCTAssertGreaterThan(after.popularity, before.popularity)
        XCTAssertLessThan(after.energyFit, before.energyFit)
        XCTAssertTrue(after.isValid())
        XCTAssertEqual(ranker.feedbackCount(for: .pop), 1)
    }

    func testSkipMovesWeightsAwayFromTheFeaturesOfTheSong() {
        let ranker = makeRanker()
        let before = ranker.weights(for: .pop)
        ranker.learn(from: AIDJFeedbackEvent(feedback: .skip, videoID: "x"), features: popularFeatures, genre: .pop)
        let after = ranker.weights(for: .pop)
        XCTAssertLessThan(after.popularity, before.popularity)
        XCTAssertGreaterThan(after.energyFit, before.energyFit)
        XCTAssertTrue(after.isValid())
    }

    func testRewardMapping() {
        let positive: [AIDJFeedback] = [.love, .approve]
        let negative: [AIDJFeedback] = [.skip, .remove, .swap]
        let setLevel: [AIDJFeedback] = [.moreEnergy, .chill, .surpriseMe]
        XCTAssertTrue(positive.allSatisfy { CandidateRanker.reward(for: $0) == 1 })
        XCTAssertTrue(negative.allSatisfy { CandidateRanker.reward(for: $0) == 0 })
        XCTAssertTrue(setLevel.allSatisfy { CandidateRanker.reward(for: $0) == nil })
        XCTAssertEqual(positive.count + negative.count + setLevel.count, AIDJFeedback.allCases.count)
    }

    func testSetLevelFeedbackDoesNotTrain() {
        let ranker = makeRanker()
        let before = ranker.weights(for: .rock)
        for fb in [AIDJFeedback.moreEnergy, .chill, .surpriseMe] {
            ranker.learn(from: AIDJFeedbackEvent(feedback: fb, videoID: "x"), features: popularFeatures, genre: .rock)
        }
        XCTAssertEqual(ranker.weights(for: .rock), before)
        XCTAssertEqual(ranker.feedbackCount(for: .rock), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ranker.storageURL.path), "nothing learned, nothing written")
    }

    func testLearningIsPerGenre() {
        let ranker = makeRanker()
        let rockBefore = ranker.weights(for: .rock)
        ranker.learn(from: AIDJFeedbackEvent(feedback: .love), features: popularFeatures, genre: .pop)
        XCTAssertEqual(ranker.weights(for: .rock), rockBefore)
        XCTAssertNotEqual(ranker.weights(for: .pop), GenreProfileCatalog.defaultWeights(for: .pop))
    }

    func testWeightsStayClampedAndNormalisedUnderHeavyOneSidedTraining() {
        let ranker = makeRanker()
        let extreme = RankerFeatures(popularity: 1, energyFit: 0, tempoFit: 0, keyFit: 0, novelty: 1,
                                     artistSpacing: 0, eraBalance: 0, feedback: 0)
        for _ in 0..<600 {
            ranker.learn(from: AIDJFeedbackEvent(feedback: .love), features: extreme, genre: .dance)
            XCTAssertTrue(ranker.weights(for: .dance).isValid())
        }
        let high = ranker.weights(for: .dance)
        XCTAssertLessThanOrEqual(high.popularity, RankerWeights.maximum + 1e-9)
        XCTAssertGreaterThan(high.popularity, 0.5)
        XCTAssertTrue(high.vector.allSatisfy { $0 >= RankerWeights.minimum - 1e-9 })

        for _ in 0..<1200 {
            ranker.learn(from: AIDJFeedbackEvent(feedback: .skip), features: extreme, genre: .dance)
        }
        let low = ranker.weights(for: .dance)
        XCTAssertTrue(low.isValid())
        XCTAssertGreaterThanOrEqual(low.popularity, RankerWeights.minimum - 1e-9)
        XCTAssertLessThan(low.popularity, 0.1)
        XCTAssertEqual(low.sum, 1, accuracy: 1e-9)
    }

    func testNonsenseFeaturesDoNotBreakTheWeights() {
        let ranker = makeRanker()
        let nonsense = RankerFeatures(popularity: .nan, energyFit: 9, tempoFit: -4, keyFit: .infinity, novelty: 1,
                                      artistSpacing: 0.5, eraBalance: 0.5, feedback: 0.5)
        ranker.learn(from: AIDJFeedbackEvent(feedback: .love), features: nonsense, genre: .pop)
        XCTAssertTrue(ranker.weights(for: .pop).isValid())
    }

    func testLoveTeachesArtistAndSongPreferenceThatLiftsLaterRankings() {
        let ranker = makeRanker()
        let liked = song(1, artist: "Fave Artist", plays: 1_000_000)
        let sameArtist = song(2, artist: "Fave Artist feat. Someone", plays: 1_000_000)
        let disliked = song(3, artist: "Meh Artist", plays: 1_000_000)
        let other = song(4, artist: "Neutral", plays: 1_000_000)
        let pool = [liked, sameArtist, disliked, other]
        let ctx = context(.pop)
        let neutral = ranker.rank(pool, context: ctx)
        XCTAssertTrue(neutral.allSatisfy { $0.features.feedback == 0.5 })

        ranker.learn(from: AIDJFeedbackEvent(feedback: .love, videoID: liked.videoID), features: neutral[0].features, genre: .pop)
        ranker.learn(from: AIDJFeedbackEvent(feedback: .skip, videoID: disliked.videoID), features: neutral[0].features, genre: .pop)

        let after = ranker.rank(pool, context: ctx)
        let fb = Dictionary(uniqueKeysWithValues: after.map { ($0.candidate.videoID, $0.features.feedback) })
        XCTAssertGreaterThan(fb[liked.videoID]!, 0.6)
        XCTAssertGreaterThan(fb[sameArtist.videoID]!, 0.5, "the artist preference carries over to another song")
        XCTAssertLessThan(fb[sameArtist.videoID]!, fb[liked.videoID]!)
        XCTAssertLessThan(fb[disliked.videoID]!, 0.4)
        XCTAssertEqual(fb[other.videoID]!, 0.5, accuracy: 1e-9)
        XCTAssertGreaterThan(fb[liked.videoID]!, fb[other.videoID]!)
        XCTAssertEqual(ranker.songPreference(videoID: liked.videoID, genre: .pop), RankerPreferenceCount(positive: 1, negative: 0))
        XCTAssertEqual(ranker.artistPreference("FAVE ARTIST", genre: .pop).positive, 1)
        XCTAssertEqual(ranker.artistPreference("Meh Artist", genre: .pop).negative, 1)
    }

    func testPreferenceTablesAreBounded() {
        var table: [String: RankerPreferenceCount] = [:]
        for i in 0..<120 { table["k\(i)"] = RankerPreferenceCount(positive: i % 5, negative: 0) }
        table["keep"] = RankerPreferenceCount(positive: 50, negative: 0)
        CandidateRanker.trim(&table, to: 100)
        XCTAssertEqual(table.count, 100)
        XCTAssertNotNil(table["keep"], "the most-observed entries survive")
        XCTAssertTrue(CandidateRanker.maxSongEntries >= CandidateRanker.maxArtistEntries)
    }

    // MARK: - Persistence

    #if os(Windows)
    func testLearningSurvivesARestart() async throws {
        let url = tempURL()
        let first = makeRanker(url: url)
        let c = song(1, artist: "Fave", plays: 1_000)
        _ = first.rank([c], context: context(.pop))
        first.learn(from: AIDJFeedbackEvent(feedback: .love, videoID: c.videoID), features: popularFeatures, genre: .pop)
        first.learn(from: AIDJFeedbackEvent(feedback: .skip, videoID: "other"), features: popularFeatures, genre: .rock)

        let second = makeRanker(url: url)
        XCTAssertEqual(second.weights(for: .pop), first.weights(for: .pop))
        XCTAssertEqual(second.weights(for: .rock), first.weights(for: .rock))
        XCTAssertEqual(second.feedbackCount(for: .pop), 1)
        XCTAssertEqual(second.songPreference(videoID: c.videoID, genre: .pop).positive, 1)
        XCTAssertEqual(second.artistPreference("Fave", genre: .pop).positive, 1)
        XCTAssertEqual(second.weights(for: .dance), GenreProfileCatalog.defaultWeights(for: .dance))

        // Versioned JSON, written atomically (no temp files left behind).
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(json?["version"] as? Int, RankerStoredState.currentVersion)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["ai_ranker.json"])
    }
    #else
    func testLearningSurvivesARestart() throws {
        let url = tempURL()
        let first = makeRanker(url: url)
        let c = song(1, artist: "Fave", plays: 1_000)
        _ = first.rank([c], context: context(.pop))
        first.learn(from: AIDJFeedbackEvent(feedback: .love, videoID: c.videoID), features: popularFeatures, genre: .pop)
        first.learn(from: AIDJFeedbackEvent(feedback: .skip, videoID: "other"), features: popularFeatures, genre: .rock)

        let second = makeRanker(url: url)
        XCTAssertEqual(second.weights(for: .pop), first.weights(for: .pop))
        XCTAssertEqual(second.weights(for: .rock), first.weights(for: .rock))
        XCTAssertEqual(second.feedbackCount(for: .pop), 1)
        XCTAssertEqual(second.songPreference(videoID: c.videoID, genre: .pop).positive, 1)
        XCTAssertEqual(second.artistPreference("Fave", genre: .pop).positive, 1)
        XCTAssertEqual(second.weights(for: .dance), GenreProfileCatalog.defaultWeights(for: .dance))

        // Versioned JSON, written atomically (no temp files left behind).
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(json?["version"] as? Int, RankerStoredState.currentVersion)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["ai_ranker.json"])
    }
    #endif

    #if os(Windows)
    func testCorruptFileGivesDefaults() async throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ this is not json".utf8).write(to: url)
        let ranker = makeRanker(url: url)
        XCTAssertEqual(ranker.weights(for: .pop), GenreProfileCatalog.defaultWeights(for: .pop))
        XCTAssertEqual(ranker.feedbackCount(for: .pop), 0)
        // And it recovers by writing a good file on the next lesson.
        ranker.learn(from: AIDJFeedbackEvent(feedback: .love), features: popularFeatures, genre: .pop)
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .pop), 1)
    }
    #else
    func testCorruptFileGivesDefaults() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ this is not json".utf8).write(to: url)
        let ranker = makeRanker(url: url)
        XCTAssertEqual(ranker.weights(for: .pop), GenreProfileCatalog.defaultWeights(for: .pop))
        XCTAssertEqual(ranker.feedbackCount(for: .pop), 0)
        // And it recovers by writing a good file on the next lesson.
        ranker.learn(from: AIDJFeedbackEvent(feedback: .love), features: popularFeatures, genre: .pop)
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .pop), 1)
    }
    #endif

    #if os(Windows)
    func testUnknownVersionOrBadWeightsAreSanitised() async throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":99,"genres":{"pop":{"weights":{},"feedbackCount":5,"artists":{},"songs":{}}}}"#.utf8).write(to: url)
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .pop), 0, "a newer file format is ignored")

        let bad = RankerWeights(popularity: 5, energyFit: -2, artistSpacing: 0, tempoFit: 0, eraBalance: 0, feedback: 0, keyFit: 0)
        var state = RankerStoredState()
        state.genres["pop"] = RankerGenreLearning(weights: bad, feedbackCount: -3, artists: [:], songs: [:])
        state.genres["polka"] = RankerGenreLearning(weights: bad, feedbackCount: 1, artists: [:], songs: [:])
        try JSONEncoder().encode(state).write(to: url)
        let ranker = makeRanker(url: url)
        XCTAssertTrue(ranker.weights(for: .pop).isValid())
        XCTAssertEqual(ranker.feedbackCount(for: .pop), 0)
    }
    #else
    func testUnknownVersionOrBadWeightsAreSanitised() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":99,"genres":{"pop":{"weights":{},"feedbackCount":5,"artists":{},"songs":{}}}}"#.utf8).write(to: url)
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .pop), 0, "a newer file format is ignored")

        let bad = RankerWeights(popularity: 5, energyFit: -2, artistSpacing: 0, tempoFit: 0, eraBalance: 0, feedback: 0, keyFit: 0)
        var state = RankerStoredState()
        state.genres["pop"] = RankerGenreLearning(weights: bad, feedbackCount: -3, artists: [:], songs: [:])
        state.genres["polka"] = RankerGenreLearning(weights: bad, feedbackCount: 1, artists: [:], songs: [:])
        try JSONEncoder().encode(state).write(to: url)
        let ranker = makeRanker(url: url)
        XCTAssertTrue(ranker.weights(for: .pop).isValid())
        XCTAssertEqual(ranker.feedbackCount(for: .pop), 0)
    }
    #endif

    func testResetLearningForOneGenreOrAll() {
        let url = tempURL()
        let ranker = makeRanker(url: url)
        for genre in [AIDJGenre.pop, .rock] {
            ranker.learn(from: AIDJFeedbackEvent(feedback: .love, videoID: "v"), features: popularFeatures, genre: genre)
        }
        ranker.resetLearning(genre: .pop)
        XCTAssertEqual(ranker.weights(for: .pop), GenreProfileCatalog.defaultWeights(for: .pop))
        XCTAssertEqual(ranker.feedbackCount(for: .pop), 0)
        XCTAssertEqual(ranker.songPreference(videoID: "v", genre: .pop).total, 0)
        XCTAssertEqual(ranker.feedbackCount(for: .rock), 1, "other genres keep their learning")
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .pop), 0, "the reset is persisted")
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .rock), 1)

        ranker.resetLearning(genre: nil)
        XCTAssertEqual(ranker.feedbackCount(for: .rock), 0)
        XCTAssertEqual(ranker.weights(for: .rock), GenreProfileCatalog.defaultWeights(for: .rock))
        XCTAssertEqual(makeRanker(url: url).feedbackCount(for: .rock), 0)
    }

    func testLearningChangesTheRanking() {
        let ranker = makeRanker()
        // Song A: very popular, poor energy fit. Song B: modest popularity, perfect energy fit.
        let a = song(1, artist: "A", plays: 90_000_000, energy: 2)
        let b = song(2, artist: "B", plays: 600_000, energy: 7)
        let c = song(3, artist: "C", plays: 100_000, energy: 7)
        let ctx = context(.pop, target: 7)
        func gap() -> Double {
            let r = ranker.rank([a, b, c], context: ctx)
            return r.first { $0.candidate.videoID == a.videoID }!.score - r.first { $0.candidate.videoID == b.videoID }!.score
        }
        let before = gap()
        // The listener keeps loving songs that are popular but not especially on the energy target.
        for _ in 0..<5 {
            ranker.learn(from: AIDJFeedbackEvent(feedback: .love), features: popularFeatures, genre: .pop)
        }
        XCTAssertGreaterThan(ranker.weights(for: .pop).popularity, GenreProfileCatalog.defaultWeights(for: .pop).popularity)
        XCTAssertLessThan(ranker.weights(for: .pop).energyFit, GenreProfileCatalog.defaultWeights(for: .pop).energyFit)
        XCTAssertGreaterThan(gap(), before, "popularity now matters more relative to the energy fit")
    }
}
