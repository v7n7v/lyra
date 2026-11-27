import XCTest
@testable import LyraCore

/// AI DJ B3: the six genre profiles, their default ranker weights and the energy arc.
final class GenreProfileTests: XCTestCase {
    func testEverySixGenresHasAProfileForItself() {
        XCTAssertEqual(AIDJGenre.allCases.count, 6)
        for genre in AIDJGenre.allCases {
            XCTAssertEqual(GenreProfileCatalog.profile(for: genre).genre, genre)
        }
        XCTAssertEqual(GenreProfileCatalog.all.map(\.genre), AIDJGenre.allCases)
    }

    func testEveryProfileIsValid() {
        for profile in GenreProfileCatalog.all {
            let name = profile.genre.rawValue
            XCTAssertGreaterThan(profile.minBPM, 0, name)
            XCTAssertLessThan(profile.minBPM, profile.maxBPM, name)
            XCTAssertFalse(profile.subStyles.isEmpty, name)
            XCTAssertFalse(profile.seedTags.isEmpty, name)
            XCTAssertTrue(profile.seedTags.allSatisfy { !$0.isEmpty && $0 == $0.lowercased() }, name)
            XCTAssertFalse(profile.seedHints.isEmpty, name)
            XCTAssertLessThan(profile.seedHints.count, 2500, "\(name): hints must stay compact for the prompt")
            XCTAssertTrue((0...1).contains(profile.minGridConfidenceForLongBlend), name)
            XCTAssertGreaterThanOrEqual(profile.momentsPer10Minutes, 0, name)
            if profile.momentsPer10Minutes > 0 { XCTAssertFalse(profile.moments.isEmpty, name) }

            // Playbook: non-empty, positive weights, sane beat ranges, no duplicate kinds.
            XCTAssertFalse(profile.playbook.isEmpty, name)
            XCTAssertEqual(Set(profile.playbook.map(\.kind)).count, profile.playbook.count, "\(name): duplicate kinds")
            for entry in profile.playbook {
                XCTAssertGreaterThan(entry.weight, 0, "\(name) \(entry.kind)")
                XCTAssertGreaterThan(entry.minBeats, 0, "\(name) \(entry.kind)")
                XCTAssertLessThanOrEqual(entry.minBeats, entry.maxBeats, "\(name) \(entry.kind)")
            }

            // Energy arc: points sorted, within 0...1, covers the whole set, energy 1...10.
            let arc = profile.energyArc
            XCTAssertGreaterThanOrEqual(arc.count, 6, name)
            XCTAssertEqual(arc.map(\.position), arc.map(\.position).sorted(), name)
            XCTAssertEqual(arc.first?.position, 0, name)
            XCTAssertEqual(arc.last?.position, 1, name)
            XCTAssertTrue(arc.allSatisfy { (0...1).contains($0.position) && (1...10).contains($0.energy) }, name)
            // Two peaks with a breather between them.
            let peak = arc.map(\.energy).max() ?? 0
            XCTAssertGreaterThan(peak, (arc.first?.energy ?? 0) + 2, name)
            XCTAssertLessThan(arc.first?.energy ?? 10, peak, name)
            XCTAssertLessThan(arc.last?.energy ?? 10, peak, name)

            // Eras: ordered, non-overlapping at the start of each, years sane.
            XCTAssertFalse(profile.eras.isEmpty, name)
            XCTAssertTrue(profile.eras.allSatisfy { $0.fromYear <= $0.toYear && $0.fromYear >= 1900 }, name)
            XCTAssertEqual(profile.eras.map(\.fromYear), profile.eras.map(\.fromYear).sorted(), name)
            XCTAssertNotNil(profile.eraSpan, name)
        }
    }

    func testEthiopianProfileFollowsThePlan() throws {
        let p = GenreProfileCatalog.profile(for: .ethiopian)
        XCTAssertFalse(p.usesKeyMatching)
        XCTAssertTrue(p.matchesGeEzScript)
        XCTAssertGreaterThanOrEqual(p.minGridConfidenceForLongBlend, 0.8)
        XCTAssertTrue(p.seedTags.contains("ethiopian"))
        XCTAssertTrue(p.seedTags.contains("ethio-jazz"))
        XCTAssertTrue(p.seedTags.contains("amharic"))
        for term in ["Ge'ez", "eskista", "Oromo", "Tigrinya", "Gurage", "Ethio-jazz", "1960s"] {
            XCTAssertTrue(p.seedHints.contains(term), "seed hints should mention \(term)")
        }
        let weight = { (k: TransitionKind) in p.playbook.first { $0.kind == k }?.weight ?? 0 }
        XCTAssertGreaterThan(weight(.echoOut), weight(.eqBlend))
        XCTAssertGreaterThan(weight(.quickCut), weight(.eqBlend))
        XCTAssertGreaterThan(weight(.filterSweep), weight(.eqBlend))
        XCTAssertGreaterThan(weight(.crossfade), weight(.eqBlend))
        let filter = try XCTUnwrap(p.playbook.first { $0.kind == .filterSweep })
        XCTAssertLessThanOrEqual(filter.maxBeats, 16, "Ethiopian filter sweeps stay short")
        XCTAssertEqual(p.subStyles.count, Set(p.subStyles).count)
        XCTAssertGreaterThanOrEqual(p.eras.count, 3)
    }

    func testOnlyEthiopianMatchesGeEzScript() {
        for profile in GenreProfileCatalog.all {
            XCTAssertEqual(profile.matchesGeEzScript, profile.genre == .ethiopian)
        }
    }

    func testKeyMatchingIsOffForEthiopianAndRockOnlyAndThoseNeedMoreGridConfidence() {
        for profile in GenreProfileCatalog.all {
            let off = profile.genre == .ethiopian || profile.genre == .rock
            XCTAssertEqual(profile.usesKeyMatching, !off, profile.genre.rawValue)
        }
        let higher = [AIDJGenre.ethiopian, .rock].map { GenreProfileCatalog.profile(for: $0).minGridConfidenceForLongBlend }
        for genre in [AIDJGenre.pop, .hipHop, .rnb, .dance] {
            XCTAssertGreaterThan(higher.min()!, GenreProfileCatalog.profile(for: genre).minGridConfidenceForLongBlend)
        }
    }

    func testPlaybooksMatchTheGenreCharacter() throws {
        let hip = GenreProfileCatalog.profile(for: .hipHop)
        for kind in [TransitionKind.quickCut, .echoOut, .spinback] {
            let entry = try XCTUnwrap(hip.playbook.first { $0.kind == kind })
            XCTAssertEqual(entry.minBeats, 4)
            XCTAssertEqual(entry.maxBeats, 8)
        }
        XCTAssertEqual(topKinds(hip, 3), Set([.quickCut, .echoOut, .spinback]))

        let rnb = GenreProfileCatalog.profile(for: .rnb)
        XCTAssertEqual(topKinds(rnb, 3), Set([.eqBlend, .filterSweep, .reverbWash]))
        for kind in [TransitionKind.eqBlend, .filterSweep, .reverbWash] {
            let entry = try XCTUnwrap(rnb.playbook.first { $0.kind == kind })
            XCTAssertGreaterThanOrEqual(entry.minBeats, 16, "R&B blends are smooth, 16 beats or more")
        }

        let dance = GenreProfileCatalog.profile(for: .dance)
        let eq = try XCTUnwrap(dance.playbook.first { $0.kind == .eqBlend })
        XCTAssertEqual(eq.minBeats, 32)
        XCTAssertEqual(eq.maxBeats, 64)
        XCTAssertTrue(dance.playbook.contains { $0.kind == .riserBuild })
        XCTAssertTrue(dance.playbook.contains { $0.kind == .loopRoll })
        XCTAssertTrue(dance.moments.contains(.dropSwap))
        XCTAssertGreaterThan(dance.momentsPer10Minutes, GenreProfileCatalog.profile(for: .rnb).momentsPer10Minutes)

        let rock = GenreProfileCatalog.profile(for: .rock)
        XCTAssertEqual(topKinds(rock, 3), Set([.quickCut, .echoOut, .crossfade]))
        XCTAssertTrue(rock.playbook.allSatisfy { $0.kind != .eqBlend && $0.kind != .tempoRampBlend })
        XCTAssertLessThanOrEqual(rock.momentsPer10Minutes, 1, "rock keeps effects minimal")

        let pop = GenreProfileCatalog.profile(for: .pop)
        XCTAssertEqual(pop.playbook.max { $0.weight < $1.weight }?.kind, .eqBlend)
        XCTAssertEqual(pop.minBPM, 95)
        XCTAssertEqual(pop.maxBPM, 130)
    }

    private func topKinds(_ profile: GenreProfile, _ n: Int) -> Set<TransitionKind> {
        Set(profile.playbook.sorted { $0.weight > $1.weight }.prefix(n).map(\.kind))
    }

    func testDefaultWeightsAreValidForEveryGenre() {
        for genre in AIDJGenre.allCases {
            let w = GenreProfileCatalog.defaultWeights(for: genre)
            XCTAssertEqual(w.sum, 1, accuracy: 1e-9, genre.rawValue)
            XCTAssertTrue(w.isValid(), genre.rawValue)
            XCTAssertEqual(w.projected(), w, "\(genre.rawValue): defaults are already projected")
        }
        let pop = GenreProfileCatalog.defaultWeights(for: .pop)
        XCTAssertGreaterThan(pop.popularity, pop.energyFit)
        XCTAssertGreaterThan(GenreProfileCatalog.defaultWeights(for: .dance).tempoFit,
                             GenreProfileCatalog.defaultWeights(for: .ethiopian).tempoFit)
    }

    func testProfileRoundTripsThroughJSON() throws {
        for profile in GenreProfileCatalog.all {
            let data = try JSONEncoder().encode(profile)
            XCTAssertEqual(try JSONDecoder().decode(GenreProfile.self, from: data), profile)
        }
    }

    // MARK: - Energy arc

    func testTargetEnergyInterpolatesLinearly() {
        let profile = GenreProfile(genre: .pop, minBPM: 90, maxBPM: 130, subStyles: [], seedTags: [], seedHints: "",
                                   usesKeyMatching: true, minGridConfidenceForLongBlend: 0.7,
                                   playbook: [PlaybookEntry(kind: .crossfade, weight: 1, minBeats: 8, maxBeats: 16)],
                                   momentsPer10Minutes: 0, moments: [],
                                   energyArc: [ArcPoint(position: 0, energy: 4), ArcPoint(position: 0.5, energy: 8),
                                               ArcPoint(position: 1, energy: 2)],
                                   eras: [])
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0, profile: profile), 4, accuracy: 1e-9)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0.25, profile: profile), 6, accuracy: 1e-9)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0.5, profile: profile), 8, accuracy: 1e-9)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0.75, profile: profile), 5, accuracy: 1e-9)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 1, profile: profile), 2, accuracy: 1e-9)
        XCTAssertEqual(profile.targetEnergy(at: 0.25), 6, accuracy: 1e-9)
    }

    func testTargetEnergyClampsAndHandlesOddArcs() {
        var profile = GenreProfileCatalog.profile(for: .dance)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: -3, profile: profile), profile.energyArc.first!.energy)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 9, profile: profile), profile.energyArc.last!.energy)
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: .nan, profile: profile), profile.energyArc.first!.energy)

        profile.energyArc = [ArcPoint(position: 1, energy: 3), ArcPoint(position: 0, energy: 7)]   // unsorted
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0.5, profile: profile), 5, accuracy: 1e-9)
        profile.energyArc = [ArcPoint(position: 0.3, energy: 6)]
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0.9, profile: profile), 6)
        profile.energyArc = []
        XCTAssertEqual(GenreProfileCatalog.targetEnergy(at: 0.5, profile: profile), 5)
    }

    func testRealArcsStayInRangeAndPeakTwice() {
        for profile in GenreProfileCatalog.all {
            var previous = GenreProfileCatalog.targetEnergy(at: 0, profile: profile)
            var rises = 0, falls = 0
            var wasRising = true
            for i in 1...100 {
                let e = GenreProfileCatalog.targetEnergy(at: Double(i) / 100, profile: profile)
                XCTAssertTrue((1...10).contains(e))
                if e > previous + 1e-9 { if !wasRising { rises += 1 }; wasRising = true }
                if e < previous - 1e-9 { if wasRising { falls += 1 }; wasRising = false }
                previous = e
            }
            XCTAssertGreaterThanOrEqual(falls, 2, "\(profile.genre.rawValue): breather and close")
            XCTAssertGreaterThanOrEqual(rises, 1, "\(profile.genre.rawValue): second peak builds again")
        }
    }

    // MARK: - Era helpers

    func testEraBucketLookup() {
        let p = GenreProfileCatalog.profile(for: .ethiopian)
        XCTAssertEqual(p.eraBucketIndex(for: 1972), 0)
        XCTAssertEqual(p.eraBucketIndex(for: 1990), 1)
        XCTAssertEqual(p.eraBucketIndex(for: 2020), 3)
        XCTAssertNil(p.eraBucketIndex(for: 1930))
        XCTAssertNil(p.eraBucketIndex(for: nil))
        XCTAssertEqual(p.eraSpan, 1960...2035)
    }
}
