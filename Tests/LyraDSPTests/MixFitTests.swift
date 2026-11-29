import XCTest
@testable import LyraCore

/// E2: the shared fit scoring. The crate's best-fit sort and the AI DJ ranker must read the same tempo, key and
/// energy terms: the reference implementations below are the ranker's formulas exactly as they were before MixFit
/// existed, so a change that moves the ranker's numbers fails here.
final class MixFitTests: XCTestCase {
    private func key(_ camelot: String, confidence: Double = 1) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor, confidence: confidence)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot")
    }

    // The ranker's formulas before the move (RankerFeatureMath.tempoFit / energyFit, CandidateRanker's key term).
    private func oldTempoFit(_ p: Double?, _ c: Double?) -> Double {
        guard let p, let c, p.isFinite, c.isFinite, p > 0, c > 0 else { return 0.5 }
        let error = [0.5, 1.0, 2.0].map { abs(c / (p * $0) - 1) }.min() ?? 1
        if error <= 0.03 { return 1 }
        if error >= 0.25 { return 0 }
        return 1 - (error - 0.03) / (0.25 - 0.03)
    }

    private func oldEnergyFit(_ energy: Double?, _ target: Double) -> Double {
        guard let energy, energy.isFinite, target.isFinite else { return 0.5 }
        let x = 1 - abs(energy - target) / 9
        return x.isFinite ? min(max(x, 0), 1) : 0
    }

    private func oldKeyFit(_ a: MusicalKey?, _ b: MusicalKey?) -> Double {
        if let a, let b, min(a.confidence, b.confidence) >= 0.3 {
            return min(max(HarmonicRules.effectiveCompatibility(from: a, to: b), 0), 1)
        }
        return 0.5
    }

    // MARK: The ranker's terms

    func testTempoTermReproducesTheRankersTempoFit() {
        var checked = 0
        for p in stride(from: 60.0, through: 190.0, by: 7.3) {
            for c in stride(from: 40.0, through: 380.0, by: 3.1) {
                XCTAssertEqual(MixFit.tempoTerm(previousBPM: p, candidateBPM: c), oldTempoFit(p, c), accuracy: 1e-12, "\(p) -> \(c)")
                XCTAssertEqual(RankerFeatureMath.tempoFit(previousBPM: p, candidateBPM: c), oldTempoFit(p, c), accuracy: 1e-12)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 1_000)
        for odd in [nil, 0, -5, .nan, .infinity] as [Double?] {
            XCTAssertEqual(MixFit.tempoTerm(previousBPM: 120, candidateBPM: odd), 0.5)
            XCTAssertEqual(MixFit.tempoTerm(previousBPM: odd, candidateBPM: 120), 0.5)
        }
        XCTAssertEqual(MixFit.tempoTerm(error: 0.03), 1)
        XCTAssertEqual(MixFit.tempoTerm(error: 0.25), 0)
        XCTAssertEqual(MixFit.tempoTerm(error: 0.14), 0.5, accuracy: 1e-9)
        XCTAssertEqual(MixFit.tempoTerm(error: .nan), 0)
    }

    func testEnergyTermReproducesTheRankersEnergyFit() {
        for energy in stride(from: 1.0, through: 10.0, by: 0.37) {
            for target in [1.0, 4.5, 7, 10] {
                XCTAssertEqual(MixFit.energyTerm(energy: energy, target: target), oldEnergyFit(energy, target), accuracy: 1e-12)
                XCTAssertEqual(RankerFeatureMath.energyFit(energy: energy, target: target), oldEnergyFit(energy, target), accuracy: 1e-12)
                // The same difference on the 0...1 scale the crate uses.
                XCTAssertEqual(MixFit.energyTerm(delta: MixFit.energy(fromScore: energy) - MixFit.energy(fromScore: target)),
                               oldEnergyFit(energy, target), accuracy: 1e-12)
            }
        }
        XCTAssertEqual(MixFit.energyTerm(energy: nil, target: 7), 0.5)
        XCTAssertEqual(MixFit.energyTerm(delta: nil), 0.5)
        XCTAssertEqual(MixFit.energy(fromScore: 1), 0)
        XCTAssertEqual(MixFit.energy(fromScore: 10), 1)
        XCTAssertEqual(MixFit.energy(fromScore: 5.5), 0.5, accuracy: 1e-12)
        XCTAssertEqual(MixFit.energy(fromScore: .nan), 0)
    }

    func testKeyTermReproducesTheRankersKeyFit() {
        let names = ["1A", "2A", "8A", "9A", "10A", "3B", "8B", "12B"]
        for a in names {
            for b in names {
                for confidence in [1.0, 0.6, 0.3, 0.29] {
                    let from = key(a), to = key(b, confidence: confidence)
                    XCTAssertEqual(MixFit.keyTerm(from: from, to: to), oldKeyFit(from, to), accuracy: 1e-12, "\(a) -> \(b) @\(confidence)")
                    XCTAssertEqual(RankerFeatureMath.keyFit(previous: from, candidate: to), oldKeyFit(from, to), accuracy: 1e-12)
                }
            }
        }
        XCTAssertEqual(MixFit.keyTerm(from: nil, to: key("8A")), 0.5)
        XCTAssertEqual(MixFit.keyTerm(from: key("8A"), to: nil), 0.5)
        XCTAssertEqual(MixFit.keyTerm(from: key("8A"), to: key("8A")), 1)
    }

    // MARK: Evaluation

    func testLightsUseTheContractThresholds() {
        let ref = MixFitTrack(bpm: 100)
        func light(_ bpm: Double) -> TempoFitLight { MixFit.evaluate(MixFitTrack(bpm: bpm), against: ref).tempoLight }
        XCTAssertEqual(light(100), .green)
        XCTAssertEqual(light(102), .green)       // exactly 2 %
        XCTAssertEqual(light(102.5), .amber)
        XCTAssertEqual(light(103), .amber)       // exactly 3 %
        XCTAssertEqual(light(103.5), .grey)
        XCTAssertEqual(light(97.5), .amber)      // slower counts too
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(), against: ref).tempoLight, .unknown)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(bpm: 100), against: MixFitTrack()).tempoLight, .unknown)
    }

    func testHalfAndDoubleTimeAreUsedWhenTheyFitBetter() {
        let ref = MixFitTrack(bpm: 128)
        let half = MixFit.evaluate(MixFitTrack(bpm: 64), against: ref)
        XCTAssertTrue(half.usesHalving)
        XCTAssertEqual(half.bpmDifference ?? 1, 0, accuracy: 1e-12)
        XCTAssertEqual(half.tempoLight, .green)
        let double = MixFit.evaluate(MixFitTrack(bpm: 256), against: ref)
        XCTAssertTrue(double.usesHalving)
        let plain = MixFit.evaluate(MixFitTrack(bpm: 130), against: ref)
        XCTAssertFalse(plain.usesHalving)
        XCTAssertEqual(plain.bpmDifference ?? 0, 2.0 / 128, accuracy: 1e-12, "signed: faster is positive")
        XCTAssertLessThan(MixFit.evaluate(MixFitTrack(bpm: 126), against: ref).bpmDifference ?? 1, 0)
        // Equidistant between tempo and half time: the plain reading wins.
        XCTAssertFalse(MixFit.evaluate(MixFitTrack(bpm: 85.333333333333), against: MixFitTrack(bpm: 85.333333333333)).usesHalving)
    }

    func testKeyLightsFollowTheCamelotRelation() {
        let ref = MixFitTrack(key: key("8A"))
        func light(_ camelot: String?, confidence: Double = 1) -> KeyFitLight {
            MixFit.evaluate(MixFitTrack(key: camelot.map { key($0, confidence: confidence) }), against: ref).keyLight
        }
        XCTAssertEqual(light("8A"), .fits)
        XCTAssertEqual(light("9A"), .fits)
        XCTAssertEqual(light("8B"), .fits)       // relative major
        XCTAssertEqual(light("10A"), .lifts)     // up two steps: an energy lift
        XCTAssertEqual(light("2A"), .clashes)
        XCTAssertEqual(light(nil), .unknown)
        // The light compares the keys the Key column shows: no confidence gate (real songs detect at 0.02-0.3).
        XCTAssertEqual(light("8A", confidence: 0.4), .fits)
        XCTAssertEqual(light("8A", confidence: 0.02), .fits)
        XCTAssertEqual(light("2A", confidence: 0.1), .clashes)
    }

    func testEnergyDeltaIsSignedAndOptional() {
        let ref = MixFitTrack(energy: 0.5)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(energy: 0.8), against: ref).energyDelta ?? 0, 0.3, accuracy: 1e-12)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(energy: 0.2), against: ref).energyDelta ?? 0, -0.3, accuracy: 1e-12)
        XCTAssertNil(MixFit.evaluate(MixFitTrack(), against: ref).energyDelta)
        XCTAssertNil(MixFit.evaluate(MixFitTrack(energy: 0.8), against: MixFitTrack()).energyDelta)
    }

    func testScoreCombinesTheThreeTermsAndStaysInUnitRange() {
        let ref = MixFitTrack(bpm: 125, key: key("8A"), energy: 0.7)
        let perfect = MixFit.evaluate(MixFitTrack(bpm: 125, key: key("8A"), energy: 0.7), against: ref)
        XCTAssertEqual(perfect.score, 1, accuracy: 1e-12)
        let nothing = MixFit.evaluate(MixFitTrack(), against: ref)
        XCTAssertEqual(nothing.score, 0.5, accuracy: 1e-12, "no information is neutral, never zero")
        let worst = MixFit.evaluate(MixFitTrack(bpm: 90, key: key("2A"), energy: 0), against: MixFitTrack(bpm: 140, key: key("8A"), energy: 1))
        XCTAssertGreaterThanOrEqual(worst.score, 0)
        XCTAssertLessThan(worst.score, 0.2)
        // The weights are the documented ones and add up to 1.
        XCTAssertEqual(MixFit.tempoWeight + MixFit.keyWeight + MixFit.energyWeight, 1, accuracy: 1e-12)
        // Tempo leads: a bad tempo with a perfect key and energy scores below a good tempo with a clash.
        let badTempo = MixFit.evaluate(MixFitTrack(bpm: 90, key: key("8A"), energy: 0.7), against: ref)
        let clash = MixFit.evaluate(MixFitTrack(bpm: 125, key: key("2A"), energy: 0.7), against: ref)
        XCTAssertLessThan(badTempo.score, clash.score)
        // And the score is the weighted sum of the shared terms.
        let c = MixFitTrack(bpm: 118, key: key("9A"), energy: 0.4)
        let expected = MixFit.tempoWeight * oldTempoFit(125, 118) + MixFit.keyWeight * oldKeyFit(key("8A"), key("9A"))
            + MixFit.energyWeight * (1 - abs(0.4 - 0.7))
        XCTAssertEqual(MixFit.evaluate(c, against: ref).score, expected, accuracy: 1e-12)
    }

    func testFitsHelperNeedsNoClashAndOneGoodSign() {
        let ref = MixFitTrack(bpm: 125, key: key("8A"))
        XCTAssertTrue(MixFit.fits(MixFit.evaluate(MixFitTrack(bpm: 126, key: key("8A")), against: ref)))
        XCTAssertTrue(MixFit.fits(MixFit.evaluate(MixFitTrack(bpm: 126), against: ref)), "tempo alone is enough")
        XCTAssertTrue(MixFit.fits(MixFit.evaluate(MixFitTrack(key: key("9A")), against: ref)), "key alone is enough")
        XCTAssertTrue(MixFit.fits(MixFit.evaluate(MixFitTrack(key: key("10A")), against: ref)), "an energy lift is allowed")
        XCTAssertFalse(MixFit.fits(MixFit.evaluate(MixFitTrack(bpm: 126, key: key("2A")), against: ref)), "a clash")
        XCTAssertFalse(MixFit.fits(MixFit.evaluate(MixFitTrack(bpm: 150, key: key("8A")), against: ref)), "off tempo")
        XCTAssertFalse(MixFit.fits(MixFit.evaluate(MixFitTrack(), against: ref)), "nothing known is no evidence")
    }

    func testMixFitTrackInputsAreSanitised() {
        let t = MixFitTrack(bpm: -3, key: nil, energy: 7)
        XCTAssertNil(t.bpm)
        XCTAssertEqual(t.energy, 1)
        XCTAssertNil(MixFitTrack(bpm: .nan).bpm)
        let r = MixFitResult(bpmDifference: nil, usesHalving: false, tempoLight: .unknown, keyLight: .unknown, energyDelta: nil, score: .nan)
        XCTAssertEqual(r.score, 0)
    }

    // MARK: The ranker uses it

    @MainActor
    func testTheRankersFeaturesAreMixFitTerms() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mixfit-\(UUID().uuidString)/r.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let ranker = CandidateRanker(storageURL: url, randomSource: RankerSeededGenerator(seed: 3))
        ranker.exploration = 0
        let previous = TrackCandidate(videoID: "AAAAAAAAAAA", title: "P", artist: "P", estimatedBPM: 123)
        let candidate = TrackCandidate(videoID: "BBBBBBBBBBB", title: "C", artist: "C", estimatedEnergy: 4.5, estimatedBPM: 61)
        ranker.analysisLookup = { _ in TrackAnalysis(source: .offline, durationSeconds: 200, key: self.key("9A")) }
        let previousAnalysis = TrackAnalysis(source: .offline, durationSeconds: 200, key: key("8A"))
        let context = RankingContext(profile: GenreProfileCatalog.profile(for: .dance),
                                     request: AIDJSessionRequest(genre: .dance), targetEnergy: 7,
                                     previous: previous, previousAnalysis: previousAnalysis, playedVideoIDs: [], recentArtists: [])
        let f = ranker.features(for: [candidate], context: context)[0]
        XCTAssertEqual(f.tempoFit, MixFit.tempoTerm(previousBPM: 123, candidateBPM: 61), accuracy: 1e-12)
        XCTAssertEqual(f.energyFit, MixFit.energyTerm(energy: 4.5, target: 7), accuracy: 1e-12)
        XCTAssertEqual(f.keyFit, MixFit.keyTerm(from: key("8A"), to: key("9A")), accuracy: 1e-12)
        // And the crate reads the same song pair the same way: 61 against 123 is a half-time match for both.
        let fit = MixFit.evaluate(MixFitTrack(bpm: 61, key: key("9A"), energy: MixFit.energy(fromScore: 4.5)),
                                  against: MixFitTrack(bpm: 123, key: key("8A"), energy: MixFit.energy(fromScore: 7)))
        XCTAssertTrue(fit.usesHalving)
        XCTAssertEqual(fit.score, MixFit.tempoWeight * f.tempoFit + MixFit.keyWeight * f.keyFit + MixFit.energyWeight * f.energyFit,
                       accuracy: 1e-12)
    }
}
