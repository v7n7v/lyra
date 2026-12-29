import XCTest
import LyraCore

/// WP5: autopilot planner (HarmonicRules, TransitionScorer, SetPlanner, MixPointFinder,
/// TransitionSelector, RecipeFactory, RecipeValidator). Pure logic, no audio.
final class AutopilotPlannerTests: XCTestCase {
    // MARK: - Helpers

    /// Deterministic RNG so the tests never flake.
    struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    func key(_ camelot: String, confidence: Double = 1) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor, confidence: confidence)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot \(camelot)")
    }

    /// A well-formed analysis: 32-beat phrases from beat 0, intro of one phrase, outro one phrase before the last.
    func analysis(bpm: Double = 128, key camelot: String? = "8A", keyConfidence: Double = 1, energy: Double = 6,
                  duration: Double = 300, gridConfidence: Double = 0.9, source: AnalysisSource = .offline,
                  phrases: Bool = true, vocal: Float = 0.1, firstBeat: Double = 0.2) -> TrackAnalysis {
        let grid = BeatGrid(bpm: bpm, firstBeatSeconds: firstBeat, beatsPerBar: 4, downbeatPhase: 0, confidence: gridConfidence)
        let total = Int(grid.beatIndex(at: duration).rounded(.down))
        var map: PhraseMap?
        if phrases {
            let starts = Array(stride(from: 0, through: total - 32, by: 32))
            map = PhraseMap(phraseStartBeats: starts, introEndBeat: 32, outroStartBeat: max(32, (total / 32 - 1) * 32))
        }
        let bars = Int(duration / (grid.secondsPerBeat * 4))
        let profile = EnergyProfile(score: energy, curve: [Float](repeating: 0.5, count: bars),
                                    vocalPresence: [Float](repeating: vocal, count: bars), curveIsPerBar: true)
        return TrackAnalysis(source: source, durationSeconds: duration, grid: grid, phrases: map,
                             key: camelot.map { key($0, confidence: keyConfidence) }, energy: profile)
    }

    func track(_ id: String, artist: String? = nil, duration: Double = 300, _ analysis: TrackAnalysis?) -> PlannerTrack {
        PlannerTrack(id: id, title: "Track \(id)", artist: artist ?? "Artist \(id)", durationSeconds: duration, analysis: analysis)
    }

    func lane(_ recipe: TransitionRecipe, _ target: AutomationTarget) -> AutomationLane? {
        recipe.lanes.first { $0.target == target }
    }

    static let blendKinds: Set<TransitionKind> = [.eqBlend, .filterSweep, .tempoRampBlend, .reverbWash]

    // MARK: - HarmonicRules

    func testCamelotCompatibilityTable() {
        let a = key("8A")
        func c(_ s: String) -> Double { HarmonicRules.compatibility(from: a, to: key(s)) }
        XCTAssertEqual(c("8A"), 1.0)
        XCTAssertEqual(c("9A"), 0.9)
        XCTAssertEqual(c("7A"), 0.9)
        XCTAssertEqual(c("8B"), 0.85, "relative major")
        XCTAssertEqual(c("10A"), 0.6, "+2 energy boost")
        XCTAssertEqual(c("6A"), 0.5, "-2")
        XCTAssertLessThanOrEqual(c("3B"), 0.2)
        XCTAssertLessThanOrEqual(c("2A"), 0.2)
        XCTAssertLessThanOrEqual(c("9B"), 0.2, "diagonal is not compatible")
        // wrap-around: 12A -> 1A is a +1 step
        XCTAssertEqual(HarmonicRules.compatibility(from: key("12A"), to: key("1A")), 0.9)
        XCTAssertEqual(HarmonicRules.compatibility(from: key("12B"), to: key("2B")), 0.6)
        // everything not listed is <= 0.2 and ordering holds
        var listed = 0
        for n in 1...12 {
            for letter in ["A", "B"] {
                let v = c("\(n)\(letter)")
                if [1.0, 0.9, 0.85, 0.6, 0.5].contains(v) { listed += 1 } else { XCTAssertLessThanOrEqual(v, 0.2, "\(n)\(letter)") }
            }
        }
        XCTAssertEqual(listed, 6)   // 8A, 7A, 9A, 8B, 10A, 6A
    }

    func testEffectiveCompatibilityShrinksTowardsNeutralWhenUnsure() {
        let strong = HarmonicRules.effectiveCompatibility(from: key("8A"), to: key("8A"))
        XCTAssertEqual(strong, 1.0, accuracy: 1e-9)
        let unsure = HarmonicRules.effectiveCompatibility(from: key("8A", confidence: 0.2), to: key("8A", confidence: 0.2))
        XCTAssertLessThan(unsure, 0.85)
        XCTAssertGreaterThan(unsure, HarmonicRules.unknownCompatibility)
        XCTAssertEqual(HarmonicRules.effectiveCompatibility(from: nil, to: key("8A")), HarmonicRules.unknownCompatibility)
    }

    func testKeyShiftSuggestions() {
        // C major (8B) -> C# major (3B): shifting the incoming down one semitone gives C major again.
        let c = MusicalKey(pitchClass: 0, isMinor: false)
        let cSharp = MusicalKey(pitchClass: 1, isMinor: false)
        let suggestion = HarmonicRules.keyShiftSuggestion(outgoing: c, incoming: cSharp)
        XCTAssertEqual(suggestion?.semitones, -1)
        XCTAssertGreaterThanOrEqual(suggestion?.resultingCompatibility ?? 0, 0.85)
        // Opposite direction.
        XCTAssertEqual(HarmonicRules.keyShiftSuggestion(outgoing: cSharp, incoming: c)?.semitones, 1)
        // Already compatible: no suggestion.
        XCTAssertNil(HarmonicRules.keyShiftSuggestion(outgoing: c, incoming: c))
        // Never on a guess.
        XCTAssertNil(HarmonicRules.keyShiftSuggestion(outgoing: c, incoming: MusicalKey(pitchClass: 1, isMinor: false, confidence: 0.4)))
        // Every suggestion actually reaches 0.85.
        for pc in 0..<12 {
            for minor in [false, true] {
                let incoming = MusicalKey(pitchClass: pc, isMinor: minor)
                if let s = HarmonicRules.keyShiftSuggestion(outgoing: key("8A"), incoming: incoming) {
                    XCTAssertEqual(abs(s.semitones), 1)
                    XCTAssertGreaterThanOrEqual(HarmonicRules.compatibility(from: key("8A"), to: incoming.transposed(by: s.semitones)), 0.85)
                }
            }
        }
    }

    // MARK: - TransitionScorer

    func testScorerComponents() {
        let base = track("a", analysis(bpm: 128, key: "8A", energy: 6))
        let same = track("b", analysis(bpm: 128, key: "8A", energy: 6))
        let s = TransitionScorer.score(from: base, to: same)
        XCTAssertEqual(s.tempo, 1.0, accuracy: 1e-9)
        XCTAssertEqual(s.harmonic, 1.0, accuracy: 1e-9)
        XCTAssertEqual(s.energy, 1.0, accuracy: 1e-9)
        XCTAssertEqual(s.artist, 1)
        XCTAssertGreaterThan(s.total, 0.9)

        // Half-time is recognised (and slightly penalised: it cannot be beat-matched 1:1).
        let half = TransitionScorer.score(from: base, to: track("c", analysis(bpm: 64, key: "8A", energy: 6)))
        XCTAssertEqual(half.tempoFold, 2)
        XCTAssertEqual(half.tempoGapPercent ?? 99, 0, accuracy: 0.01)
        XCTAssertEqual(half.tempo, 0.85, accuracy: 1e-9)
        let dbl = TransitionScorer.score(from: track("x", analysis(bpm: 70)), to: track("y", analysis(bpm: 140)))
        XCTAssertEqual(dbl.tempoFold, 0.5)

        // Tempo falls off with distance.
        let near = TransitionScorer.score(from: base, to: track("d", analysis(bpm: 130)))
        let far = TransitionScorer.score(from: base, to: track("e", analysis(bpm: 140)))
        XCTAssertGreaterThan(near.tempo, far.tempo)
        XCTAssertLessThan(far.tempo, 0.3)

        // Artist repeat is a heavy penalty.
        let sameArtist = TransitionScorer.score(from: track("a", artist: "Daft Punk", analysis()), to: track("b", artist: " daft punk ", analysis()))
        let diffArtist = TransitionScorer.score(from: track("a", artist: "Daft Punk", analysis()), to: track("b", artist: "Justice", analysis()))
        XCTAssertEqual(sameArtist.artist, 0)
        XCTAssertEqual(sameArtist.total, diffArtist.total * 0.5, accuracy: 1e-9)

        // Vocal clash: vocals over vocals scores poorly, an instrumental incoming is fine.
        let vocalOut = track("v1", analysis(vocal: 0.9))
        let vocalIn = TransitionScorer.score(from: vocalOut, to: track("v2", analysis(vocal: 0.9)))
        let instrumentalIn = TransitionScorer.score(from: vocalOut, to: track("v3", analysis(vocal: 0.0)))
        XCTAssertLessThan(vocalIn.vocal, 0.25)
        XCTAssertEqual(instrumentalIn.vocal, 1.0, accuracy: 1e-9)

        // Energy follows the arc.
        let low = track("lo", analysis(energy: 4))
        let up = track("up", analysis(energy: 5))
        let down = track("dn", analysis(energy: 3))
        XCTAssertGreaterThan(TransitionScorer.score(from: low, to: up, arc: .build).energy,
                             TransitionScorer.score(from: low, to: down, arc: .build).energy)
        XCTAssertGreaterThan(TransitionScorer.score(from: low, to: down, arc: .peakThenCool, progress: 0.9).energy,
                             TransitionScorer.score(from: low, to: up, arc: .peakThenCool, progress: 0.9).energy)

        // Unknown analysis is neutral, never a crash.
        let blank = TransitionScorer.score(from: track("p", nil), to: track("q", nil))
        XCTAssertEqual(blank.tempo, 0.5)
        XCTAssertNil(blank.tempoGapPercent)
        XCTAssertTrue((0...1).contains(blank.total))
    }

    // MARK: - SetPlanner

    func makeLibrary(count: Int, seed: UInt64) -> [PlannerTrack] {
        var rng = SeededRNG(seed: seed)
        let letters = ["A", "B"]
        return (0..<count).map { i in
            let bpm = Double.random(in: 118...134, using: &rng)
            let cam = "\(Int.random(in: 1...12, using: &rng))\(letters.randomElement(using: &rng)!)"
            let energy = Double.random(in: 3...9, using: &rng)
            return track("t\(i)", artist: "Artist \(i % 7)", analysis(bpm: bpm, key: cam, energy: energy,
                                                                          vocal: Float.random(in: 0...0.9, using: &rng)))
        }
    }

    func testSmartOrderBeatsRandomByAtLeast20Percent() {
        for seed in [1, 2, 3] as [UInt64] {
            let library = makeLibrary(count: 12, seed: seed)
            let ordered = SetPlanner.smartOrder(tracks: library, arc: .steady)
            XCTAssertEqual(Set(ordered.map(\.id)), Set(library.map(\.id)), "must be a permutation")
            XCTAssertEqual(ordered.count, library.count)

            var rng = SeededRNG(seed: seed &+ 100)
            var randomMean = 0.0
            let trials = 300
            for _ in 0..<trials { randomMean += SetPlanner.meanPairScore(library.shuffled(using: &rng)) }
            randomMean /= Double(trials)
            let smartMean = SetPlanner.meanPairScore(ordered)
            XCTAssertGreaterThanOrEqual(smartMean, randomMean * 1.2,
                                        "seed \(seed): smart \(smartMean) vs random \(randomMean)")
        }
    }

    func testSmartOrderRespectsPinsAndStart() {
        let library = makeLibrary(count: 12, seed: 7)
        let pins: Set<Int> = [0, 4, 11]
        let ordered = SetPlanner.smartOrder(tracks: library, pins: pins, arc: .steady)
        for p in pins { XCTAssertEqual(ordered[p].id, library[p].id, "pin \(p) moved") }
        XCTAssertEqual(Set(ordered.map(\.id)), Set(library.map(\.id)))

        // Pinned set still beats random on average.
        var rng = SeededRNG(seed: 9)
        var randomMean = 0.0
        for _ in 0..<200 { randomMean += SetPlanner.meanPairScore(library.shuffled(using: &rng)) }
        randomMean /= 200
        XCTAssertGreaterThanOrEqual(SetPlanner.meanPairScore(ordered), randomMean * 1.2)

        // Explicit opener.
        let opener = library[6].id
        let opened = SetPlanner.smartOrder(tracks: library, start: opener)
        XCTAssertEqual(opened.first?.id, opener)

        // Pin on slot 0 wins over `start`.
        let conflict = SetPlanner.smartOrder(tracks: library, pins: [0], start: opener)
        XCTAssertEqual(conflict.first?.id, library[0].id)

        // Pin everything: untouched. Tiny inputs: untouched.
        XCTAssertEqual(SetPlanner.smartOrder(tracks: library, pins: Set(0..<12)).map(\.id), library.map(\.id))
        XCTAssertEqual(SetPlanner.smartOrder(tracks: [], pins: []).count, 0)
        XCTAssertEqual(SetPlanner.smartOrder(tracks: [library[0]]).map(\.id), [library[0].id])
        XCTAssertEqual(Set(SetPlanner.smartOrder(tracks: Array(library.prefix(2))).map(\.id)), Set(library.prefix(2).map(\.id)))
        // Out-of-range pins are ignored, not a crash.
        XCTAssertEqual(SetPlanner.smartOrder(tracks: library, pins: [99, -1]).count, 12)
    }

    func testSmartOrderFollowsBuildArc() {
        // Distinct energies, identical tempo/key: the build arc should mostly climb.
        let library = (0..<10).map { i in track("e\(i)", analysis(bpm: 126, key: "8A", energy: Double(i) + 1, vocal: 0)) }
            .shuffled(using: &seeded)
        let ordered = SetPlanner.smartOrder(tracks: library, arc: .build)
        let energies = ordered.map { $0.analysis!.energy!.score }
        let rises = zip(energies, energies.dropFirst()).filter { $1 > $0 }.count
        XCTAssertGreaterThanOrEqual(rises, 7, "energies \(energies)")
        XCTAssertLessThan(energies.first!, energies.last!)
    }
    var seeded = SeededRNG(seed: 42)

    func testSmartOrderAvoidsBackToBackArtists() {
        // Two artists with three tracks each, otherwise identical: no same-artist neighbours possible and found.
        var library: [PlannerTrack] = []
        for i in 0..<3 {
            library.append(track("a\(i)", artist: "A", analysis(bpm: 126, key: "8A", energy: 6)))
            library.append(track("b\(i)", artist: "B", analysis(bpm: 126, key: "8A", energy: 6)))
        }
        let ordered = SetPlanner.smartOrder(tracks: library)
        for (x, y) in zip(ordered, ordered.dropFirst()) { XCTAssertNotEqual(x.artist, y.artist) }
    }

    func testSmartOrderPerformanceFor200Tracks() {
        let library = makeLibrary(count: 200, seed: 11)
        let clock = ContinuousClock()
        var ordered: [PlannerTrack] = []
        let elapsed = clock.measure { ordered = SetPlanner.smartOrder(tracks: library, arc: .peakThenCool) }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        print("AUTOPILOT smartOrder(200 tracks) took \(String(format: "%.1f", seconds * 1000)) ms")
        XCTAssertEqual(Set(ordered.map(\.id)).count, 200)
        #if DEBUG
        // Unoptimised build (release measures ~8 ms): the 50 ms cap plus the unoptimised matrix build.
        XCTAssertLessThan(seconds, 0.15, "target is a 50 ms time cap for 200 tracks")
        #else
        XCTAssertLessThan(seconds, 0.075, "target is a 50 ms time cap for 200 tracks")
        #endif
        // The time cap must not make the result worse than plain nearest-neighbour: still far better than input order.
        XCTAssertGreaterThan(SetPlanner.meanPairScore(ordered, arc: .peakThenCool), SetPlanner.meanPairScore(library, arc: .peakThenCool))
        // A tiny budget still returns a complete permutation.
        let rushed = SetPlanner.smartOrder(tracks: library, timeBudget: 0)
        XCTAssertEqual(Set(rushed.map(\.id)).count, 200)
    }

    func testNextTrackForRollingMode() {
        let current = track("cur", artist: "X", analysis(bpm: 126, key: "8A", energy: 6))
        let good = track("good", artist: "Y", analysis(bpm: 127, key: "9A", energy: 6.5))
        let clash = track("clash", artist: "Z", analysis(bpm: 150, key: "2B", energy: 6))
        let sameArtist = track("same", artist: "X", analysis(bpm: 126, key: "8A", energy: 6))
        let played = track("played", artist: "W", analysis(bpm: 126, key: "8A", energy: 6))
        XCTAssertEqual(SetPlanner.nextTrack(after: current, candidates: [clash, good, sameArtist], history: [], arc: .steady)?.id, "good")
        // Already played tracks are skipped even when they score best.
        XCTAssertEqual(SetPlanner.nextTrack(after: current, candidates: [played, clash], history: [played])?.id, "clash")
        // Recently heard artists are penalised.
        let recent = track("h", artist: "Y", analysis())
        let altGood = track("alt", artist: "Q", analysis(bpm: 127, key: "9A", energy: 6.5))
        XCTAssertEqual(SetPlanner.nextTrack(after: current, candidates: [good, altGood], history: [recent])?.id, "alt")
        // Everything played: falls back instead of returning nil; nothing at all: nil.
        XCTAssertNotNil(SetPlanner.nextTrack(after: current, candidates: [played], history: [played]))
        XCTAssertNil(SetPlanner.nextTrack(after: current, candidates: [], history: []))
        XCTAssertNil(SetPlanner.nextTrack(after: current, candidates: [current], history: []))
    }

    // MARK: - MixPointFinder (R1, R2)

    func testMixPointIsPhraseAlignedAndEndsNearTheEnd() {
        let out = analysis(bpm: 128, duration: 300)       // 639 beats, outro starts at beat 576
        let inc = analysis(bpm: 128, duration: 280)
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        guard case .beatMatched(let outBeat, let outSeconds, let inBeat, let inSeconds) = MixPointFinder.find(outgoing: out, incoming: inc, layout: layout) else {
            return XCTFail("expected a beat-matched mix point")
        }
        XCTAssertTrue(out.phrases!.phraseStartBeats.contains(outBeat), "R1: outgoing mix-out is a phrase start")
        XCTAssertEqual(outBeat, 544, "first phrase start at/after outroStart - length")
        XCTAssertGreaterThanOrEqual(outBeat, 576 - 32)
        XCTAssertLessThanOrEqual(outBeat + 32, MixPointFinder.totalBeats(of: out, grid: out.grid!))
        XCTAssertTrue(inc.phrases!.phraseStartBeats.contains(inBeat), "R2: incoming enters on its own phrase start")
        XCTAssertEqual(inBeat, 0)
        XCTAssertEqual(outSeconds, out.grid!.time(ofBeat: 544), accuracy: 1e-9)
        XCTAssertEqual(inSeconds, inc.grid!.time(ofBeat: 0), accuracy: 1e-9)
    }

    func testMixPointUsesIntroStartAndSkipsToFirstPhraseWhenMapStartsLate() {
        var inc = analysis(bpm: 126)
        inc.phrases = PhraseMap(phraseStartBeats: [16, 48, 80], introEndBeat: 48, outroStartBeat: 400)
        let out = analysis(bpm: 126)
        guard case .beatMatched(_, _, let inBeat, _) = MixPointFinder.find(outgoing: out, incoming: inc, layout: RecipeFactory.layout(kind: .eqBlend, lengthBeats: 16)) else {
            return XCTFail()
        }
        XCTAssertEqual(inBeat, 16)
    }

    func testStreamingIncomingEntersAPhraseLateEnoughForAMutedRunUp() {
        let out = analysis(bpm: 130)
        let inc = analysis(bpm: 135, source: .live)
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 16)
        guard case .beatMatched(_, _, let first, _) = MixPointFinder.find(outgoing: out, incoming: inc, layout: layout),
              case .beatMatched(_, _, let late, let lateSeconds) = MixPointFinder.find(outgoing: out, incoming: inc, layout: layout,
                                                                                       minimumIncomingEntrySeconds: 12) else {
            return XCTFail("expected beat-matched mix points")
        }
        XCTAssertEqual(first, 0, "without the limit: the first phrase")
        XCTAssertEqual(late, 32, "the first phrase start at or after 12 s (beat 32 at 135 BPM = 14.4 s)")
        XCTAssertGreaterThanOrEqual(lateSeconds, 12)

        // The selector forwards the constraint, and the recipe's muted pre-roll starts well into the track.
        var constraints = TransitionConstraints()
        constraints.maxSyncRange = 0.08
        constraints.minimumIncomingEntrySeconds = 12
        let plan = TransitionSelector.plan(from: track("o", out), to: track("i", inc), style: .classic, history: [], arc: .steady,
                                           constraints: constraints, outgoingPlaybackRate: 1)
        XCTAssertTrue(plan.mixPoint.isBeatMatched)
        XCTAssertGreaterThan(plan.incomingStartSeconds, 8, "room for the stream to run muted before its start beat")

        // As stored live: no phrase map and no duration yet. The limit still applies (first downbeat >= 12 s).
        var bare = TrackAnalysis(source: .live, durationSeconds: 0,
                                 grid: BeatGrid(bpm: 135, firstBeatSeconds: 0.14, confidence: 0.99))
        bare.phrases = nil
        guard case .beatMatched(_, _, let bareBeat, let bareSeconds) = MixPointFinder.find(
            outgoing: out, incoming: bare, layout: layout, minimumIncomingEntrySeconds: 12) else {
            return XCTFail("expected a beat-matched mix point")
        }
        XCTAssertGreaterThanOrEqual(bareSeconds, 12)
        XCTAssertEqual(bareBeat % 4, 0, "on a downbeat")
    }

    func testMixPointOutroFartherFromEndAndTightFit() {
        // Outro starts early (beat 320): a 16-beat blend starts at the first phrase >= 304 -> 320.
        var out = analysis(bpm: 128)
        out.phrases = PhraseMap(phraseStartBeats: Array(stride(from: 0, to: 600, by: 32)), introEndBeat: 32, outroStartBeat: 320)
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 16)
        guard case .beatMatched(let beat, _, _, _) = MixPointFinder.find(outgoing: out, incoming: analysis(), layout: layout) else { return XCTFail() }
        XCTAssertEqual(beat, 320)

        // Outro beyond the end of the audio: choose the last phrase that still fits the whole blend.
        out.phrases = PhraseMap(phraseStartBeats: Array(stride(from: 0, to: 640, by: 32)), introEndBeat: 32, outroStartBeat: 2000)
        let total = MixPointFinder.totalBeats(of: out, grid: out.grid!)
        guard case .beatMatched(let late, _, _, _) = MixPointFinder.find(outgoing: out, incoming: analysis(), layout: RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)) else { return XCTFail() }
        XCTAssertLessThanOrEqual(late + 32, total)
        XCTAssertTrue(out.phrases!.phraseStartBeats.contains(late))
        XCTAssertEqual(late, 576, "608 + 32 would run past the last whole beat (\(total))")
    }

    func testMixPointWithoutPhraseMapUsesLastDownbeatAtLeast32BeatsFromEnd() {
        var out = analysis(bpm: 128, duration: 300, phrases: false)
        out.grid = BeatGrid(bpm: 128, firstBeatSeconds: 0.2, beatsPerBar: 4, downbeatPhase: 2, confidence: 0.9)
        let inc = analysis(phrases: false)
        let total = MixPointFinder.totalBeats(of: out, grid: out.grid!)
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        guard case .beatMatched(let beat, _, let inBeat, _) = MixPointFinder.find(outgoing: out, incoming: inc, layout: layout) else { return XCTFail() }
        XCTAssertTrue(out.grid!.isDownbeat(beat), "R1 fallback: a downbeat")
        XCTAssertLessThanOrEqual(beat, total - 32)
        XCTAssertEqual(beat, 606, "the last downbeat (phase 2) at least 32 beats before the end; no 8-bar boundary within 4 bars")
        XCTAssertTrue(inc.grid!.isDownbeat(inBeat))
        XCTAssertEqual(inBeat, 0, "first downbeat of the incoming grid")

        // When an 8-bar boundary (counted from the first downbeat) is within 4 bars, the mix snaps to it.
        var longer = analysis(bpm: 128, duration: 304.3, phrases: false)
        longer.grid = BeatGrid(bpm: 128, firstBeatSeconds: 0.2, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.9)
        let longerTotal = MixPointFinder.totalBeats(of: longer, grid: longer.grid!)
        guard case .beatMatched(let snapped, _, _, _) = MixPointFinder.find(outgoing: longer, incoming: inc, layout: layout) else { return XCTFail() }
        XCTAssertEqual(longerTotal, 648)
        XCTAssertEqual(snapped, 608)
        XCTAssertLessThanOrEqual(snapped + 32, longerTotal)
    }

    func testMixPointLowConfidenceOrMissingGridIsNonBeatmatched() {
        let layout = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16)
        let good = analysis(bpm: 128, duration: 300)
        for bad in [analysis(gridConfidence: 0.59), TrackAnalysis(source: .live, durationSeconds: 300)] {
            for pair in [(bad, good), (good, bad)] {
                guard case .nonBeatmatched(let outSeconds, let inSeconds) = MixPointFinder.find(outgoing: pair.0, incoming: pair.1, layout: layout) else {
                    return XCTFail("expected nonBeatmatched")
                }
                XCTAssertLessThan(outSeconds, 300, "mix time must be inside the track")
                XCTAssertGreaterThan(outSeconds, 300 - 60)
                XCTAssertEqual(inSeconds, 0)
            }
        }
        // Exactly at the threshold counts as confident.
        XCTAssertTrue(MixPointFinder.find(outgoing: analysis(gridConfidence: 0.6), incoming: good, layout: layout).isBeatMatched)
    }

    func testMixPointTooShortForABlendIsNonBeatmatched() {
        let tiny = analysis(bpm: 128, duration: 20)       // ~42 beats: cannot host a 32-beat blend after beat 0 plus entry
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 64)
        XCTAssertFalse(MixPointFinder.find(outgoing: tiny, incoming: analysis(), layout: layout).isBeatMatched)
    }

    // MARK: - RecipeFactory: reference template

    func testEqBlend32MatchesTheReferenceTemplate() throws {
        let r = RecipeFactory.eqBlend32(incomingPhraseStartBeat: 64)
        XCTAssertEqual(r.kind, .eqBlend)
        XCTAssertEqual(r.lengthBeats, 32)
        XCTAssertEqual(r.incomingEntryBeat, 64)
        XCTAssertEqual(r.incomingStartBeat, -8, "inaudible 8-beat pre-roll")
        XCTAssertTrue(r.requiresBeatMatch)
        XCTAssertTrue(r.fxEvents.isEmpty)
        XCTAssertTrue(r.summary.contains("32-beat EQ blend"))
        XCTAssertTrue(r.summary.contains("bass swap on beat 17"))

        func pts(_ t: AutomationTarget) throws -> [AutomationPoint] { try XCTUnwrap(lane(r, t), "\(t)").points }
        func check(_ p: AutomationPoint, _ beat: Double, _ value: Float, _ curve: AutomationCurve, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(p.beat, beat, file: file, line: line)
            XCTAssertEqual(p.value, value, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(p.curve, curve, file: file, line: line)
        }
        // Crossfader parked at the outgoing during pre-roll, centred for the overlap, thrown to the incoming at the end.
        let xf = try pts(.crossfaderToIncoming)
        check(xf[0], -8, 0, .step)
        check(xf[1], 0, 0.5, .step)
        check(xf.last!, 32, 1, .step)
        // Beats 0-8: incoming fader 0 -> 1 easeInOut.
        let fin = try pts(.channelFader(.incoming))
        check(fin[0], -8, 0, .step); check(fin[1], 0, 0, .linear); check(fin[2], 8, 1, .easeInOut)
        // Incoming low held at 0 until the swap; high 0.6, opening to 1 by beat 12.
        let lowIn = try pts(.eqLow(.incoming))
        check(lowIn[0], -8, 0, .step); check(lowIn[1], 16, 1, .step)
        let highIn = try pts(.eqHigh(.incoming))
        check(highIn[0], -8, 0.6, .step); check(highIn[1], 8, 0.6, .linear); check(highIn[2], 12, 1, .easeInOut)
        // Beats 12-16: outgoing mid dips to 0.6.
        let midOut = try pts(.eqMid(.outgoing))
        check(midOut[0], 12, 1, .linear); check(midOut[1], 16, 0.6, .easeInOut)
        // Beat 16: bass swap, a step on both decks at the same beat.
        let lowOut = try pts(.eqLow(.outgoing))
        check(lowOut[0], 16, 0, .step)
        XCTAssertEqual(lowIn[1].beat, lowOut[0].beat)
        // Beats 16-28: outgoing fader equalPower 1 -> 0, outgoing high eases to 0.5.
        let fout = try pts(.channelFader(.outgoing))
        check(fout[0], 16, 1, .linear); check(fout[1], 28, 0, .equalPower)
        let highOut = try pts(.eqHigh(.outgoing))
        check(highOut[0], 16, 1, .linear); check(highOut[1], 28, 0.5, .easeInOut)
        // Beat 32: outgoing reset once silent.
        check(lowOut.last!, 32, 1, .step)
        check(midOut.last!, 32, 1, .step)
        check(highOut.last!, 32, 1, .step)
        XCTAssertEqual(r.tempo.incomingRate, 1.0)
        XCTAssertEqual(r.tempo.returnToNativeBeats, 0)
        XCTAssertTrue(RecipeValidator.validate(r).isEmpty, "\(RecipeValidator.validate(r))")
    }

    func testPreRollIsLimitedByAvailableIntroAudio() {
        func start(_ phrase: Int) -> Double {
            RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingPhraseStartBeat: phrase)).incomingStartBeat
        }
        XCTAssertEqual(start(0), 0, "no audio before the phrase start: no pre-roll")
        XCTAssertEqual(start(3), 0)
        XCTAssertEqual(start(6), -4, "bar aligned")
        XCTAssertEqual(start(64), -8)
        for phrase in [0, 3, 6, 64] {
            let r = RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingPhraseStartBeat: phrase))
            XCTAssertTrue(RecipeValidator.validate(r).isEmpty, "phrase \(phrase): \(RecipeValidator.validate(r))")
        }
    }

    func testEqBlendScalesForSixteenAndEightBeats() throws {
        let r16 = RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 16, incomingPhraseStartBeat: 32))
        XCTAssertEqual(r16.lengthBeats, 16)
        XCTAssertEqual(try XCTUnwrap(lane(r16, .eqLow(.outgoing))).points.first?.beat, 8, "swap at the half-way downbeat")
        XCTAssertTrue(r16.summary.contains("16-beat EQ blend"))
        let r8 = RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 8, incomingPhraseStartBeat: 32, midsCut: true))
        XCTAssertEqual(r8.lengthBeats, 8)
        XCTAssertNotNil(lane(r8, .eqMid(.incoming)), "mids-cut variant thins the incoming mids")
        XCTAssertEqual(try XCTUnwrap(lane(r8, .eqMid(.outgoing))).points[1].value, 0.3, accuracy: 1e-6)
        XCTAssertTrue(r8.summary.contains("mids cut"))
        for r in [r16, r8] { XCTAssertTrue(RecipeValidator.validate(r).isEmpty, "\(RecipeValidator.validate(r))") }
    }

    // MARK: - RecipeFactory: every kind

    func testEveryKindEveryVariantPassesTheValidator() {
        let lengths: [Double] = [4, 6, 8, 10, 16, 18, 24, 32, 64]
        var built = 0
        for kind in TransitionKind.allCases {
            for length in lengths {
                for phrase in [0, 4, 8, 96] {
                    for midsCut in [false, true] {
                        for variant in 0..<3 {
                            let tempoArgs: (Double?, Double?, Double) = kind == .tempoRampBlend ? (128, 140, 128.0 / 140.0) : (nil, nil, 1.0)
                            let r = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length, incomingPhraseStartBeat: phrase,
                                                                     incomingRate: tempoArgs.2, outgoingBPM: tempoArgs.0, incomingBPM: tempoArgs.1,
                                                                     midsCut: midsCut, variant: variant))
                            let issues = RecipeValidator.validate(r, outgoingBPM: tempoArgs.0, incomingBPM: tempoArgs.1)
                            XCTAssertTrue(issues.isEmpty, "\(kind) L\(length) P\(phrase) mids\(midsCut) v\(variant): \(issues)")
                            XCTAssertFalse(r.summary.isEmpty)
                            XCTAssertEqual(r.lengthBeats, RecipeFactory.layout(kind: kind, lengthBeats: length).lengthBeats)
                            built += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(built, TransitionKind.allCases.count * lengths.count * 4 * 2 * 3)
    }

    func testRecipesAreCodableAndDeterministic() throws {
        for kind in TransitionKind.allCases {
            let req = RecipeRequest(kind: kind, lengthBeats: 16, incomingPhraseStartBeat: 32, variant: 1)
            let a = RecipeFactory.make(req)
            let b = RecipeFactory.make(req)
            XCTAssertEqual(a, b, "\(kind) must be deterministic")
            let data = try JSONEncoder().encode(a)
            XCTAssertEqual(try JSONDecoder().decode(TransitionRecipe.self, from: data), a)
        }
    }

    func testSlamKindsPutTheDropOnABarAndAlignTheIncomingGrid() throws {
        for kind in [TransitionKind.echoOut, .reverbWash, .loopRoll, .riserBuild, .spinback, .quickCut] {
            for length in [8.0, 10, 16, 18] {
                let layout = RecipeFactory.layout(kind: kind, lengthBeats: length)
                XCTAssertEqual(layout.audibleEntryBeat.truncatingRemainder(dividingBy: 4), 0, "\(kind): drop on a downbeat")
                XCTAssertEqual(layout.outgoingSourceTailBeats, 0)
                let r = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length, incomingPhraseStartBeat: 64))
                let entry = try XCTUnwrap(RecipeValidator.audibleEntryBeat(r))
                XCTAssertEqual(entry, layout.audibleEntryBeat, accuracy: 1e-9, "\(kind) \(length)")
                // R2: the incoming beat heard at the drop is its phrase start.
                XCTAssertEqual(Double(r.incomingEntryBeat) + entry, 64, accuracy: 1e-9)
                XCTAssertFalse(r.requiresBeatMatch)
                // No unsynced dry overlap at all.
                XCTAssertLessThanOrEqual(RecipeValidator.overlapBeats(r), 1.0)
            }
        }
        // Blends: incoming phrase start sits on transition beat 0.
        for kind in [TransitionKind.eqBlend, .filterSweep, .tempoRampBlend] {
            let r = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: 32, incomingPhraseStartBeat: 64))
            XCTAssertEqual(r.incomingEntryBeat, 64)
            XCTAssertEqual(try XCTUnwrap(RecipeValidator.audibleEntryBeat(r)), 0, accuracy: 1e-9)
            XCTAssertTrue(r.requiresBeatMatch)
        }
    }

    func testKindSpecificTimelines() throws {
        // echoOut: echo engages 4 beats before the drop at the requested fraction, killed source on the drop.
        let echo = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32))
        XCTAssertEqual(echo.fxEvents.first?.beat, 4)
        XCTAssertEqual(echo.fxEvents.first?.mode, .echoOut)
        XCTAssertEqual(echo.fxEvents.first?.beatFraction, 0.75)
        XCTAssertEqual(echo.fxEvents.last?.enabled, false)
        XCTAssertEqual(try XCTUnwrap(lane(echo, .eqLow(.outgoing))).points.first?.beat, 6, "bass out two beats before the drop")
        let snap = RecipeValidator.snapshot(of: echo, at: 8)
        XCTAssertEqual(snap.incomingGain, 1, accuracy: 1e-6)
        XCTAssertFalse(snap.sourceAudible(.outgoing))
        // variants rotate the delay flavour
        XCTAssertNotEqual(RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, variant: 0)).fxEvents.first?.mode,
                          RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, variant: 2)).fxEvents.first?.mode)

        // loopRoll: 1 -> 1/2 -> 1/4 repeat fractions then off on the one.
        let loop = RecipeFactory.make(RecipeRequest(kind: .loopRoll, lengthBeats: 10, incomingPhraseStartBeat: 32))
        XCTAssertEqual(loop.fxEvents.compactMap(\.beatFraction), [1.0, 0.5, 0.25])
        XCTAssertEqual(loop.fxEvents.map(\.beat), [4, 6, 7, 8])
        XCTAssertEqual(loop.fxEvents.first?.mode, .beatRepeat)
        XCTAssertEqual(loop.fxEvents.last?.enabled, false)
        XCTAssertEqual(loop.lengthBeats, 10)

        // riserBuild: riser on for 8 beats, off exactly on the drop; high-pass builds.
        let riser = RecipeFactory.make(RecipeRequest(kind: .riserBuild, lengthBeats: 10, incomingPhraseStartBeat: 32))
        XCTAssertEqual(riser.fxEvents.first?.mode, .noiseSweep)
        XCTAssertEqual(riser.fxEvents.first?.beat, 0)
        XCTAssertEqual(riser.fxEvents.last?.beat, 8)
        XCTAssertGreaterThan(try XCTUnwrap(lane(riser, .filter(.outgoing))).points[1].value, 0.5)

        // spinback: rate dives on the outgoing then resets while muted.
        let spin = RecipeFactory.make(RecipeRequest(kind: .spinback, lengthBeats: 8, incomingPhraseStartBeat: 32))
        let rate = try XCTUnwrap(lane(spin, .playbackRate(.outgoing))).points
        XCTAssertLessThan(rate[1].value, 0.2)
        XCTAssertEqual(rate.last?.value, 1.0)
        XCTAssertEqual(rate.last?.curve, .step)

        // reverbWash: reverb/hall flavour, soft incoming entry.
        let wash = RecipeFactory.make(RecipeRequest(kind: .reverbWash, lengthBeats: 16, incomingPhraseStartBeat: 32))
        XCTAssertTrue([DeckFXMode.darkHall, .reverb].contains(wash.fxEvents.first?.mode))
        XCTAssertEqual(try XCTUnwrap(lane(wash, .channelFader(.incoming))).points.last?.curve, .easeInOut)

        // quickCut: hard switch on the one, nothing else.
        let cut = RecipeFactory.make(RecipeRequest(kind: .quickCut, lengthBeats: 4, incomingPhraseStartBeat: 32))
        XCTAssertTrue(cut.fxEvents.isEmpty)
        XCTAssertEqual(try XCTUnwrap(lane(cut, .channelFader(.outgoing))).points, [AutomationPoint(beat: 0, value: 0, curve: .step)])

        // filterSweep: outgoing high-pass rises towards 1, incoming low-pass opens from -1 to 0, bass swap mid-way.
        let sweep = RecipeFactory.make(RecipeRequest(kind: .filterSweep, lengthBeats: 16, incomingPhraseStartBeat: 32))
        XCTAssertEqual(try XCTUnwrap(lane(sweep, .filter(.incoming))).points.first?.value, -1)
        XCTAssertEqual(try XCTUnwrap(lane(sweep, .filter(.outgoing))).points[1].value, 1)
        XCTAssertEqual(try XCTUnwrap(lane(sweep, .eqLow(.outgoing))).points.first?.beat, 8)
        XCTAssertEqual(try XCTUnwrap(lane(sweep, .eqLow(.incoming))).points.last?.beat, 8)
        XCTAssertEqual(sweep.fxEvents.first?.beat, 8)
        XCTAssertEqual(sweep.fxEvents.last?.beat, 15)
    }

    func testTempoRampBlendKeepsBothDecksLockedThroughoutTheGlide() {
        let r = RecipeFactory.make(RecipeRequest(kind: .tempoRampBlend, lengthBeats: 32, incomingPhraseStartBeat: 64,
                                                 incomingRate: 126.0 / 138.0, outgoingBPM: 126, incomingBPM: 138))
        XCTAssertEqual(r.tempo.incomingRate, 126.0 / 138.0, accuracy: 1e-9)
        XCTAssertEqual(r.tempo.rampOutgoingToRate ?? 0, 138.0 / 126.0, accuracy: 1e-9)
        XCTAssertTrue(r.requiresBeatMatch)
        XCTAssertTrue(r.summary.contains("126 → 138 BPM"))
        let issues = RecipeValidator.validate(r, outgoingBPM: 126, incomingBPM: 138)
        XCTAssertTrue(issues.isEmpty, "\(issues)")
        // Both tempos agree at several beats through the overlap, and the glide ends at the incoming's native tempo.
        let m = RecipeValidator.snapshot(of: r, at: 16)
        XCTAssertTrue(m.sourceAudible(.outgoing) || m.sourceAudible(.incoming))
        for beat in stride(from: 0.0, through: 28.0, by: 2.0) {
            let tOut = 126 * AutomationEvaluator.value(of: lane(r, .playbackRate(.outgoing))!, at: beat, baseline: 1)
            let tIn = 138 * AutomationEvaluator.value(of: lane(r, .playbackRate(.incoming))!, at: beat, baseline: r.tempo.incomingRate)
            XCTAssertEqual(tOut, tIn, accuracy: 126 * 0.001, "beat \(beat)")
        }
        let endIn = AutomationEvaluator.value(of: lane(r, .playbackRate(.incoming))!, at: 30, baseline: 1)
        XCTAssertEqual(endIn, 1.0, accuracy: 1e-6)
        // A broken glide (incoming not following the outgoing) is caught.
        var broken = r
        broken.lanes.removeAll { $0.target == .playbackRate(.incoming) }
        XCTAssertTrue(RecipeValidator.validate(broken, outgoingBPM: 126, incomingBPM: 138).contains { $0.rule == .tempo })
    }

    func testReturnToNativeGlideOnlyWhenRepitched() {
        XCTAssertEqual(RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingRate: 1.0)).tempo.returnToNativeBeats, 0)
        XCTAssertEqual(RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingRate: 1.012)).tempo.returnToNativeBeats, 32)
        XCTAssertEqual(RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingRate: 0.97)).tempo.returnToNativeBeats, 64)
        XCTAssertEqual(RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingRate: 1.02)).tempo.incomingRate, 1.0,
                       "non-beat-matched kinds play the incoming natively")
    }

    // MARK: - RecipeValidator: R4, R8 and structure

    func testR4BasslineOverlapMeasureAndViolation() {
        // Every blend the factory makes keeps both basslines up for at most one beat.
        for kind in [TransitionKind.eqBlend, .filterSweep, .tempoRampBlend] {
            for length in [8.0, 16, 32, 64] {
                let r = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length, incomingPhraseStartBeat: 64, midsCut: length == 8))
                XCTAssertLessThanOrEqual(RecipeValidator.bassOverlapBeats(r), 1.0, "\(kind) \(length)")
            }
        }
        // Low EQ of one deck <= 0.25 except on the swap beat: check directly through the whole blend.
        let r = RecipeFactory.eqBlend32(incomingPhraseStartBeat: 64)
        var beat = -8.0
        while beat <= 32 {
            let s = RecipeValidator.snapshot(of: r, at: beat)
            if s.outgoingGain > 0.05 && s.incomingGain > 0.05 {
                XCTAssertTrue(min(s.outgoingLow, s.incomingLow) <= 0.25, "beat \(beat): both basslines up")
            }
            beat += 0.0625
        }
        // A blend that leaves both lows at unity for 8 beats is rejected.
        var bad = r
        bad.lanes = bad.lanes.filter { $0.target != .eqLow(.incoming) && $0.target != .eqLow(.outgoing) }
        let issues = RecipeValidator.validate(bad)
        XCTAssertTrue(issues.contains { $0.rule == .bassOverlap }, "\(issues)")
        XCTAssertGreaterThan(RecipeValidator.bassOverlapBeats(bad), 8)
    }

    func testR8ClickAndZipperRules() {
        let good = RecipeFactory.eqBlend32(incomingPhraseStartBeat: 64)
        XCTAssertTrue(RecipeValidator.validate(good).isEmpty)

        // A step on a gain while both decks are playing is rejected.
        var badGain = good
        badGain.lanes = badGain.lanes.map { l in
            guard l.target == .channelFader(.outgoing) else { return l }
            return AutomationLane(target: l.target, points: [AutomationPoint(beat: 16, value: 1, curve: .linear),
                                                              AutomationPoint(beat: 20, value: 0.3, curve: .step),
                                                              AutomationPoint(beat: 28, value: 0, curve: .equalPower)])
        }
        XCTAssertTrue(RecipeValidator.validate(badGain).contains { $0.rule == .gainStep })

        // A step on mids of an audible deck is rejected (only a bass swap or a kill may jump).
        var badEQ = good
        badEQ.lanes = badEQ.lanes.map { l in
            guard l.target == .eqMid(.outgoing) else { return l }
            return AutomationLane(target: l.target, points: [AutomationPoint(beat: 12, value: 1, curve: .linear),
                                                              AutomationPoint(beat: 14, value: 0.6, curve: .step)])
        }
        XCTAssertTrue(RecipeValidator.validate(badEQ).contains { $0.rule == .parameterStep })

        // A bass step that is not part of a swap, on an audible deck while the other is playing, is rejected.
        var lonelyBass = good
        lonelyBass.lanes = lonelyBass.lanes.map { l in
            guard l.target == .eqLow(.outgoing) else { return l }
            return AutomationLane(target: l.target, points: [AutomationPoint(beat: 10, value: 0, curve: .step),
                                                              AutomationPoint(beat: 32, value: 1, curve: .step)])
        }
        XCTAssertTrue(RecipeValidator.validate(lonelyBass).contains { $0.rule == .parameterStep })

        // Too-short ramp (zipper noise).
        var zipper = good
        zipper.lanes = zipper.lanes.map { l in
            guard l.target == .eqHigh(.outgoing) else { return l }
            return AutomationLane(target: l.target, points: [AutomationPoint(beat: 16, value: 1, curve: .linear),
                                                              AutomationPoint(beat: 16.01, value: 0.5, curve: .linear)])
        }
        XCTAssertTrue(RecipeValidator.validate(zipper).contains { $0.rule == .ramp })

        // The legitimate cut: quick cut passes, with the gain step to/from silence.
        let cut = RecipeFactory.make(RecipeRequest(kind: .quickCut, lengthBeats: 4, incomingPhraseStartBeat: 32))
        XCTAssertTrue(RecipeValidator.validate(cut).isEmpty)
        // Cutting the incoming in while the outgoing source is still playing is not a clean cut.
        var overlapCut = cut
        overlapCut.lanes = overlapCut.lanes.filter { $0.target != .channelFader(.outgoing) }
        XCTAssertFalse(RecipeValidator.validate(overlapCut).isEmpty)
    }

    func testValidatorRejectsStructuralProblems() {
        let good = RecipeFactory.eqBlend32(incomingPhraseStartBeat: 64)
        func with(_ mutate: (inout TransitionRecipe) -> Void) -> [RecipeValidator.Issue] {
            var r = good
            mutate(&r)
            return RecipeValidator.validate(r)
        }
        XCTAssertTrue(with { $0.lengthBeats = 0 }.contains { $0.rule == .structure })
        XCTAssertTrue(with { $0.lengthBeats = .nan }.contains { $0.rule == .structure })
        XCTAssertTrue(with { $0.lanes = [] }.contains { $0.rule == .structure })
        XCTAssertTrue(with { $0.incomingStartBeat = 99 }.contains { $0.rule == .structure })
        XCTAssertTrue(with { $0.lanes[0].points = [AutomationPoint(beat: 0, value: 3)] }.contains { $0.rule == .range })
        XCTAssertTrue(with { $0.lanes.append($0.lanes[0]) }.contains { $0.rule == .structure }, "duplicate lane")
        XCTAssertTrue(with { r in
            r.lanes[0].points = [AutomationPoint(beat: 5, value: 0.5), AutomationPoint(beat: 5, value: 0.6)]
        }.contains { $0.rule == .order })
        XCTAssertTrue(with { r in r.lanes[0].points.append(AutomationPoint(beat: 40, value: 0.5)) }.contains { $0.rule == .structure }, "point past the end")
        XCTAssertTrue(with { $0.fxEvents = [FXEvent(beat: 4, role: .outgoing, enabled: true, beatFraction: 9)] }.contains { $0.rule == .range })
        XCTAssertTrue(with { $0.tempo.incomingRate = 1.6 }.contains { $0.rule == .range })
        // Incoming never audible, outgoing never leaving.
        XCTAssertTrue(with { $0.lanes = $0.lanes.filter { $0.target != .channelFader(.incoming) && $0.target != .crossfaderToIncoming } }
            .contains { $0.rule == .structure })
        XCTAssertTrue(with { r in
            r.lanes = r.lanes.filter { $0.target != .channelFader(.outgoing) }
            for i in r.lanes.indices where r.lanes[i].target == .crossfaderToIncoming { r.lanes[i].points[r.lanes[i].points.count - 1].value = 0.5 }
        }.contains { $0.rule == .endState })
        // Un-synced overlap is not allowed when the recipe does not beat-match.
        XCTAssertTrue(with { $0.requiresBeatMatch = false }.contains { $0.rule == .unsyncedOverlap })
    }

    func testAutomationEvaluatorCurves() {
        let l = AutomationLane(target: .channelFader(.incoming), points: [
            AutomationPoint(beat: 0, value: 0, curve: .step),
            AutomationPoint(beat: 8, value: 1, curve: .easeInOut),
            AutomationPoint(beat: 16, value: 0, curve: .equalPower),
            AutomationPoint(beat: 24, value: 1, curve: .step)])
        func v(_ b: Double) -> Double { AutomationEvaluator.value(of: l, at: b, baseline: 0.5) }
        XCTAssertEqual(v(-1), 0.5, "baseline before the first point")
        XCTAssertEqual(v(0), 0)
        XCTAssertEqual(v(4), 0.5, accuracy: 1e-9)
        XCTAssertEqual(v(8), 1, accuracy: 1e-9)
        XCTAssertEqual(v(12), cos(Double.pi / 4), accuracy: 1e-9, "falling equalPower follows cos")
        XCTAssertEqual(v(23.99), 0, accuracy: 0.01, "step holds until its beat")
        XCTAssertEqual(v(24), 1)
        XCTAssertEqual(v(100), 1)
        let rising = AutomationLane(target: .eqLow(.incoming), points: [AutomationPoint(beat: 0, value: 0), AutomationPoint(beat: 4, value: 1, curve: .equalPower)])
        XCTAssertEqual(AutomationEvaluator.value(of: rising, at: 2, baseline: 0), sin(Double.pi / 4), accuracy: 1e-9)
        let expo = AutomationLane(target: .filter(.outgoing), points: [AutomationPoint(beat: 0, value: 0), AutomationPoint(beat: 4, value: 1, curve: .exponential)])
        XCTAssertLessThan(AutomationEvaluator.value(of: expo, at: 2, baseline: 0), 0.3, "exponential sweeps slowly at first")
    }

    // MARK: - TransitionSelector

    func plan(_ out: TrackAnalysis, _ inc: TrackAnalysis, style: TransitionStyle = .smart, history: [TransitionSignature] = [],
              constraints: TransitionConstraints = TransitionConstraints(), arc: EnergyArc = .steady) -> TransitionPlan {
        TransitionSelector.plan(from: track("out", duration: out.durationSeconds, out), to: track("in", duration: inc.durationSeconds, inc),
                                style: style, history: history, arc: arc, constraints: constraints)
    }

    func testSmartSelectionTable() {
        func t(_ id: String, _ a: TrackAnalysis) -> PlannerTrack { track(id, a) }
        func choose(_ out: TrackAnalysis, _ inc: TrackAnalysis, constraints: TransitionConstraints = TransitionConstraints()) -> TransitionChoice {
            TransitionSelector.choose(from: t("o", out), to: t("i", inc), style: .smart, constraints: constraints)
        }

        // Compatible key + close BPM -> 32-beat EQ blend; shorter when there is no room.
        let a = choose(analysis(bpm: 126, key: "8A", energy: 6), analysis(bpm: 127, key: "9A", energy: 6.4))
        XCTAssertEqual(a.kind, .eqBlend); XCTAssertEqual(a.lengthBeats, 32)
        let shortIntro = analysis(bpm: 127, key: "9A", energy: 6.4, duration: 130)
        let shortChoice = TransitionSelector.choose(from: t("o", analysis(bpm: 126, key: "8A", energy: 6)),
                                                    to: track("i", duration: 130, shortIntro), style: .smart)
        XCTAssertEqual(shortChoice.kind, .eqBlend); XCTAssertEqual(shortChoice.lengthBeats, 16)
        // Workable (relative / +2) keys -> a 16-beat blend.
        let ok = choose(analysis(bpm: 126, key: "8A", energy: 6), analysis(bpm: 126, key: "10A", energy: 6))
        XCTAssertEqual(ok.kind, .eqBlend); XCTAssertEqual(ok.lengthBeats, 16)
        // Clash -> echo out (or another non-blend / short mids-cut option).
        let clash = choose(analysis(bpm: 126, key: "8A"), analysis(bpm: 126, key: "3B"))
        XCTAssertEqual(clash.kind, .echoOut)
        // Energy way up -> riser / loop roll; way down -> reverb wash / filter sweep.
        let up = choose(analysis(bpm: 126, key: "8A", energy: 4), analysis(bpm: 126, key: "8A", energy: 8))
        XCTAssertTrue([.riserBuild, .loopRoll].contains(up.kind), "\(up.kind)")
        let down = choose(analysis(bpm: 126, key: "8A", energy: 8), analysis(bpm: 126, key: "8A", energy: 4))
        XCTAssertTrue([.reverbWash, .filterSweep].contains(down.kind), "\(down.kind)")
        // Gap beyond the sync range (3% for local decks) but within 12% -> tempo ramp.
        let ramp = choose(analysis(bpm: 120, key: "8A"), analysis(bpm: 126, key: "8A"))   // 5%
        XCTAssertEqual(ramp.kind, .tempoRampBlend)
        // Gap > 12% -> the honest fallback: a plain crossfade (it used to be a cut or spinback).
        let wide = choose(analysis(bpm: 120, key: "8A"), analysis(bpm: 140, key: "8A"))
        XCTAssertEqual(wide.kind, .crossfade, "\(wide.kind)")
        // Half-time pair can't be beat-matched 1:1 -> echo out.
        XCTAssertEqual(choose(analysis(bpm: 128, key: "8A"), analysis(bpm: 64, key: "8A")).kind, .echoOut)
        // Low-confidence grid or no analysis -> a plain crossfade (it used to be an echo out or quick cut).
        let lowConf = choose(analysis(bpm: 126, key: "8A"), analysis(bpm: 126, key: "8A", gridConfidence: 0.3))
        XCTAssertEqual(lowConf.kind, .crossfade)
        let none = TransitionSelector.choose(from: track("x", nil), to: track("y", nil), style: .smart)
        XCTAssertEqual(none.kind, .crossfade)
        // YouTube (live) grids need more confidence before beat-matching.
        let live = choose(analysis(bpm: 126, key: "8A", gridConfidence: 0.7, source: .live), analysis(bpm: 126, key: "8A"))
        XCTAssertFalse(live.features.beatMatchable)
        // Unknown keys are treated as neutral: no 32-beat blend on a guess.
        let unknownKey = choose(analysis(bpm: 126, key: nil), analysis(bpm: 126, key: nil))
        XCTAssertEqual(unknownKey.kind, .eqBlend); XCTAssertEqual(unknownKey.lengthBeats, 16)
        XCTAssertFalse(a.reason.isEmpty)
    }

    func testClassicIsAlwaysEqBlendWhenABlendIsPossible() {
        var rng = SeededRNG(seed: 5)
        for i in 0..<60 {
            let out = analysis(bpm: 126, key: "\(Int.random(in: 1...12, using: &rng))A", energy: Double.random(in: 2...9, using: &rng))
            let inc = analysis(bpm: 126 + Double.random(in: -3...3, using: &rng), key: "\(Int.random(in: 1...12, using: &rng))\(["A", "B"].randomElement(using: &rng)!)",
                               energy: Double.random(in: 2...9, using: &rng))
            let choice = TransitionSelector.choose(from: track("o\(i)", out), to: track("i\(i)", inc), style: .classic)
            XCTAssertEqual(choice.kind, .eqBlend, "pair \(i)")
        }
        // When nothing can be beat-matched, even classic must not fake a blend (R10).
        let blind = TransitionSelector.choose(from: track("x", nil), to: track("y", analysis()), style: .classic)
        XCTAssertNotEqual(blind.kind, .eqBlend)
    }

    func testR1AndR2OnFullPlans() throws {
        var rng = SeededRNG(seed: 77)
        var beatMatched = 0
        for i in 0..<120 {
            let outBPM = Double.random(in: 100...150, using: &rng)
            let out = analysis(bpm: outBPM, key: "\(Int.random(in: 1...12, using: &rng))A", energy: Double.random(in: 3...9, using: &rng),
                               duration: Double.random(in: 150...420, using: &rng), firstBeat: Double.random(in: 0...1.2, using: &rng))
            var inc = analysis(bpm: outBPM * Double.random(in: 0.97...1.03, using: &rng), key: "\(Int.random(in: 1...12, using: &rng))A",
                               energy: Double.random(in: 3...9, using: &rng), duration: Double.random(in: 150...420, using: &rng),
                               firstBeat: Double.random(in: 0...1.2, using: &rng))
            // Intro starts at an arbitrary phrase for variety.
            inc.phrases = PhraseMap(phraseStartBeats: Array(stride(from: 32, to: 500, by: 32)), introEndBeat: 96, outroStartBeat: 400)
            for style in [TransitionStyle.smart, .variety, .classic] {
                let p = TransitionSelector.plan(from: track("o\(i)", out), to: track("i\(i)", inc), style: style)
                XCTAssertTrue(p.issues.isEmpty, "\(p.issues)")
                guard case .beatMatched(let outBeat, _, let inBeat, _) = p.mixPoint else { continue }
                beatMatched += 1
                // R1: transition lands on an outgoing phrase start (the drop for slam kinds; beat 0 for blends).
                XCTAssertTrue(out.phrases!.phraseStartBeats.contains(outBeat), "R1 \(p.choice.kind): beat \(outBeat)")
                if p.layout.audibleEntryBeat == 0 {
                    XCTAssertEqual(p.outgoingStartBeat, Double(outBeat), "blend starts on the phrase boundary")
                }
                // R2: incoming enters on its own phrase start; downbeat on downbeat.
                XCTAssertTrue(inc.phrases!.phraseStartBeats.contains(inBeat), "R2 \(p.choice.kind): incoming beat \(inBeat)")
                let entry = try XCTUnwrap(RecipeValidator.audibleEntryBeat(p.recipe))
                XCTAssertEqual(entry, p.layout.audibleEntryBeat, accuracy: 1e-9)
                XCTAssertEqual(Double(p.recipe.incomingEntryBeat) + entry, Double(inBeat), accuracy: 1e-9)
                XCTAssertEqual(entry.truncatingRemainder(dividingBy: 4), 0, "same bar position on both tracks")
                XCTAssertTrue(out.grid!.isDownbeat(outBeat))
                XCTAssertTrue(inc.grid!.isDownbeat(inBeat))
                // The blend finishes inside the outgoing audio.
                let total = MixPointFinder.totalBeats(of: out, grid: out.grid!)
                XCTAssertLessThanOrEqual(Double(outBeat) + p.layout.outgoingSourceTailBeats, Double(total))
                XCTAssertGreaterThanOrEqual(p.outgoingStartBeat ?? -1, 0)
                // Pre-roll never reaches before the incoming file start.
                XCTAssertGreaterThanOrEqual(Double(p.recipe.incomingEntryBeat) + p.recipe.incomingStartBeat, 0)
                XCTAssertGreaterThanOrEqual(p.incomingStartSeconds, 0)
                XCTAssertEqual(p.outgoingStartSeconds, out.grid!.time(ofBeat: Double(outBeat) - p.layout.audibleEntryBeat), accuracy: 1e-9)
            }
        }
        XCTAssertGreaterThan(beatMatched, 200)
    }

    func testR1WithoutPhraseMapStillStartsOnADownbeat() {
        let out = analysis(bpm: 124, duration: 280, phrases: false)
        let inc = analysis(bpm: 124, duration: 280, phrases: false)
        let p = plan(out, inc, style: .classic)
        guard case .beatMatched(let beat, _, let inBeat, _) = p.mixPoint else { return XCTFail("\(p.mixPoint)") }
        XCTAssertTrue(out.grid!.isDownbeat(beat))
        XCTAssertTrue(inc.grid!.isDownbeat(inBeat))
        XCTAssertTrue(p.issues.isEmpty)
    }

    func testR4HoldsOnEveryPlannedBlend() {
        var rng = SeededRNG(seed: 21)
        for i in 0..<80 {
            let out = analysis(bpm: 128, key: "\(Int.random(in: 1...12, using: &rng))A", energy: Double.random(in: 3...9, using: &rng))
            let inc = analysis(bpm: 128 + Double.random(in: -3...3, using: &rng), key: "\(Int.random(in: 1...12, using: &rng))\(["A", "B"].randomElement(using: &rng)!)",
                               energy: Double.random(in: 3...9, using: &rng))
            for style in [TransitionStyle.smart, .variety, .classic] {
                let p = TransitionSelector.plan(from: track("o\(i)", out), to: track("i\(i)", inc), style: style)
                XCTAssertLessThanOrEqual(RecipeValidator.bassOverlapBeats(p.recipe), 1.0, "\(p.choice.kind) pair \(i)")
            }
        }
    }

    func testR6KeyClashesNeverGetALongMelodicOverlap() {
        let clashes = ["3A", "3B", "2A", "6A", "9B", "11A", "5B"]       // vs 8A: all below 0.6
        for style in [TransitionStyle.smart, .variety, .classic] {
            for other in clashes {
                XCTAssertLessThan(HarmonicRules.compatibility(from: key("8A"), to: key(other)), 0.6)
                for (eOut, eIn) in [(6.0, 6.0), (4.0, 8.0), (8.0, 4.0)] {
                    var history: [TransitionSignature] = []
                    for round in 0..<6 {
                        let out = analysis(bpm: 126, key: "8A", energy: eOut)
                        let inc = analysis(bpm: 126, key: other, energy: eIn)
                        let p = TransitionSelector.plan(from: track("o", out), to: track("i", inc), style: style, history: history)
                        let nonBlend: Set<TransitionKind> = [.echoOut, .quickCut, .spinback, .loopRoll, .riserBuild]
                        let overlap = RecipeValidator.overlapBeats(p.recipe)
                        XCTAssertTrue(nonBlend.contains(p.recipe.kind) || overlap <= 8,
                                      "R6 \(style) 8A->\(other) \(p.recipe.kind) L\(p.recipe.lengthBeats): overlap \(overlap)")
                        XCTAssertTrue(p.issues.isEmpty)
                        history.append(p.choice.signature)
                        _ = round
                    }
                }
            }
        }
        // Unknown / unsure keys never get a long blend either (not a clash, but not trusted).
        let unsure = TransitionSelector.choose(from: track("o", analysis(key: "8A", keyConfidence: 0.2)), to: track("i", analysis(key: "3B", keyConfidence: 0.2)), style: .smart)
        XCTAssertLessThanOrEqual(unsure.lengthBeats, 16)
    }

    func testR7TempoChangesStayMusical() {
        let gaps: [Double] = [0, 0.01, 0.025, 0.03, 0.04, 0.05, 0.08, 0.1, 0.119, 0.125, 0.2, 0.35]
        for syncRange in [0.03, 0.08] {
            var constraints = TransitionConstraints()
            constraints.maxSyncRange = syncRange
            for gap in gaps {
                for style in [TransitionStyle.smart, .variety, .classic] {
                    var history: [TransitionSignature] = []
                    for _ in 0..<5 {
                        let out = analysis(bpm: 120, key: "8A")
                        let inc = analysis(bpm: 120 * (1 + gap), key: "8A")
                        let p = TransitionSelector.plan(from: track("o", out), to: track("i", inc), style: style, history: history, constraints: constraints)
                        let kind = p.recipe.kind
                        let label = "sync \(syncRange) gap \(gap) \(style) -> \(kind)"
                        XCTAssertTrue(p.issues.isEmpty, label)
                        switch kind {
                        case .eqBlend, .filterSweep:
                            XCTAssertLessThanOrEqual(abs(p.recipe.tempo.incomingRate - 1), syncRange + 1e-9, label)
                        case .tempoRampBlend:
                            XCTAssertGreaterThan(gap, syncRange - 1e-9, label)
                            XCTAssertLessThanOrEqual(gap, 0.12 + 1e-9, label)
                            XCTAssertLessThanOrEqual(abs(p.recipe.tempo.incomingRate - 1), 0.12 + 0.005, label)
                        default:
                            if gap > 0.12 { XCTAssertTrue([.quickCut, .spinback, .echoOut, .crossfade].contains(kind), label) }
                            XCTAssertEqual(p.recipe.tempo.incomingRate, 1.0, label)
                        }
                        history.append(p.choice.signature)
                    }
                }
            }
        }
    }

    func testPlanUsesTheOutgoingPlaybackRateWhenMatching() {
        // The outgoing deck is still gliding home at 1.02x: its effective tempo is 128 * 1.02.
        let out = track("o", analysis(bpm: 128, key: "8A"))
        let inc = track("i", analysis(bpm: 130, key: "8A"))
        let p = TransitionSelector.plan(from: out, to: inc, style: .classic, outgoingPlaybackRate: 1.02)
        XCTAssertEqual(p.recipe.tempo.incomingRate, 128 * 1.02 / 130, accuracy: 1e-9)
        XCTAssertTrue(p.issues.isEmpty)
    }

    func testR9VarietyNeverRepeatsKindAndLengthThreeTimes() {
        // Worst case for variety: every pair is a perfect match, so eqBlend dominates.
        var pairsPerfect: [(TrackAnalysis, TrackAnalysis)] = []
        for _ in 0..<80 { pairsPerfect.append((analysis(bpm: 126, key: "8A", energy: 6), analysis(bpm: 126, key: "8A", energy: 6))) }
        // And a realistic mixed library walked in order.
        let library = makeLibrary(count: 80, seed: 31)

        for scenario in 0..<2 {
            var history: [TransitionSignature] = []
            for i in 0..<79 {
                let from: PlannerTrack, to: PlannerTrack
                if scenario == 0 {
                    from = track("same", pairsPerfect[i].0); to = track("same2", pairsPerfect[i].1)
                } else {
                    from = library[i]; to = library[i + 1]
                }
                let choice = TransitionSelector.choose(from: from, to: to, style: .variety, history: history)
                history.append(choice.signature)
                if history.count >= 3 {
                    let last3 = history.suffix(3)
                    XCTAssertFalse(Set(last3).count == 1, "scenario \(scenario): \(last3.first!) three times in a row at \(i)")
                }
            }
            // Variety actually varies.
            XCTAssertGreaterThanOrEqual(Set(history.map(\.kind)).count, scenario == 0 ? 3 : 4, "scenario \(scenario): \(Set(history.map(\.kind)))")
        }
        // Smart mode is deterministic: same pair, same answer.
        let a = TransitionSelector.choose(from: track("a", analysis()), to: track("b", analysis()), style: .smart)
        let b = TransitionSelector.choose(from: track("a", analysis()), to: track("b", analysis()), style: .smart)
        XCTAssertEqual(a, b)
    }

    func testVarietyRespectsMusicalWeightsAndHistory() {
        // Forced repetition history for the top choice: it must be avoided.
        let perfect = (track("a", analysis(bpm: 126, key: "8A", energy: 6)), track("b", analysis(bpm: 126, key: "8A", energy: 6)))
        let top = TransitionSelector.choose(from: perfect.0, to: perfect.1, style: .smart)
        let tired = Array(repeating: top.signature, count: 2)
        let varied = TransitionSelector.choose(from: perfect.0, to: perfect.1, style: .variety, history: tired)
        XCTAssertNotEqual(varied.signature, top.signature)
        // Variety never picks something the smart table rejected for the pair (clash -> still non-blend or short).
        let clash = (track("a", analysis(bpm: 126, key: "8A")), track("b", analysis(bpm: 126, key: "3B")))
        for _ in 0..<5 {
            let c = TransitionSelector.choose(from: clash.0, to: clash.1, style: .variety)
            XCTAssertLessThanOrEqual(c.kind == .eqBlend || c.kind == .filterSweep ? c.lengthBeats : 8, 8)
        }
    }

    func testPlansDegradeMusicallyAndNeverFailValidation() {
        // Track too short for a 32-beat blend: shortened or falls back, still valid.
        let shortOut = analysis(bpm: 128, key: "8A", duration: 40)
        let p = plan(shortOut, analysis(bpm: 128, key: "8A", duration: 300), style: .classic)
        XCTAssertTrue(p.issues.isEmpty, "\(p.issues)")
        XCTAssertTrue(p.recipe.lengthBeats <= 32)

        // No analysis at all: echo out or cut with a time in seconds, inside the track.
        let blind = TransitionSelector.plan(from: track("x", duration: 200, nil), to: track("y", duration: 200, nil), style: .smart)
        XCTAssertFalse(blind.mixPoint.isBeatMatched)
        XCTAssertEqual(blind.recipe.kind, .crossfade, "no grid on either side: the honest crossfade")
        XCTAssertTrue(blind.issues.isEmpty)
        XCTAssertLessThan(blind.outgoingEntrySeconds, 200)
        XCTAssertGreaterThanOrEqual(blind.outgoingStartSeconds, 0)
        XCTAssertEqual(blind.incomingStartSeconds, 0)

        // Zero-duration analysis falls back to the track's own duration.
        var zero = analysis()
        zero.durationSeconds = 0
        let z = TransitionSelector.plan(from: track("z", duration: 240, zero), to: track("y", analysis()), style: .smart)
        XCTAssertTrue(z.issues.isEmpty)
    }

    func testEveryStyleAndKindCombinationProducesAValidatedPlan() {
        var rng = SeededRNG(seed: 99)
        var kindsSeen = Set<TransitionKind>()
        for i in 0..<300 {
            let bpmOut = Double.random(in: 90...170, using: &rng)
            let ratio = [1.0, 1.01, 1.04, 1.1, 1.3, 0.5, 2.0].randomElement(using: &rng)!
            let out = analysis(bpm: bpmOut, key: "\(Int.random(in: 1...12, using: &rng))\(["A", "B"].randomElement(using: &rng)!)",
                               keyConfidence: Double.random(in: 0.1...1, using: &rng), energy: Double.random(in: 1...10, using: &rng),
                               duration: Double.random(in: 30...500, using: &rng), gridConfidence: Double.random(in: 0.3...1, using: &rng),
                               source: [AnalysisSource.offline, .live].randomElement(using: &rng)!, phrases: Bool.random(using: &rng))
            let inc = analysis(bpm: bpmOut * ratio, key: "\(Int.random(in: 1...12, using: &rng))\(["A", "B"].randomElement(using: &rng)!)",
                               energy: Double.random(in: 1...10, using: &rng), duration: Double.random(in: 30...500, using: &rng),
                               gridConfidence: Double.random(in: 0.3...1, using: &rng), phrases: Bool.random(using: &rng))
            var history: [TransitionSignature] = []
            for style in [TransitionStyle.smart, .variety, .classic] {
                let p = TransitionSelector.plan(from: track("o\(i)", out), to: track("i\(i)", inc), style: style, history: history,
                                                arc: [.steady, .build, .peakThenCool].randomElement(using: &rng)!)
                XCTAssertTrue(p.issues.isEmpty, "pair \(i) \(style) \(p.recipe.kind): \(p.issues)")
                XCTAssertFalse(p.recipe.summary.isEmpty)
                XCTAssertTrue(p.outgoingStartSeconds.isFinite && p.incomingStartSeconds.isFinite && p.outgoingEntrySeconds.isFinite)
                XCTAssertGreaterThanOrEqual(p.outgoingStartSeconds, 0)
                kindsSeen.insert(p.recipe.kind)
                history.append(p.choice.signature)
            }
        }
        XCTAssertGreaterThanOrEqual(kindsSeen.count, 8, "kinds exercised: \(kindsSeen)")
    }

    // MARK: - No-overlap policy (Phase D plan section 4)

    func testNoOverlapRestrictsEveryStyleAndPairToQuickCutOrEchoOut() {
        var constraints = TransitionConstraints()
        constraints.noOverlap = true
        // Pairs whose natural choice covers blends, tempo ramps, risers, washes, cuts and spinbacks.
        let pairs: [(TrackAnalysis, TrackAnalysis)] = [
            (analysis(bpm: 126, key: "8A", energy: 6), analysis(bpm: 127, key: "9A", energy: 6.4)),     // eq blend
            (analysis(bpm: 126, key: "8A", energy: 6), analysis(bpm: 126, key: "10A", energy: 6)),      // short blend
            (analysis(bpm: 126, key: "8A", energy: 4), analysis(bpm: 126, key: "8A", energy: 8)),       // riser / loop roll
            (analysis(bpm: 126, key: "8A", energy: 8), analysis(bpm: 126, key: "8A", energy: 4)),       // reverb wash
            (analysis(bpm: 120, key: "8A"), analysis(bpm: 126, key: "8A")),                              // tempo ramp
            (analysis(bpm: 120, key: "8A"), analysis(bpm: 140, key: "8A")),                              // cut / spinback
            (analysis(bpm: 126, key: "8A"), analysis(bpm: 126, key: "3B"))                               // key clash
        ]
        var unrestrictedKinds = Set<TransitionKind>()
        for (i, pair) in pairs.enumerated() {
            for style in [TransitionStyle.smart, .variety, .classic] {
                let free = plan(pair.0, pair.1, style: style)
                unrestrictedKinds.insert(free.recipe.kind)
                let p = plan(pair.0, pair.1, style: style, constraints: constraints)
                XCTAssertTrue([.quickCut, .echoOut].contains(p.recipe.kind), "pair \(i) \(style): \(p.recipe.kind)")
                XCTAssertTrue([.quickCut, .echoOut].contains(p.choice.kind), "pair \(i) \(style) choice: \(p.choice.kind)")
                XCTAssertFalse(p.recipe.requiresBeatMatch, "pair \(i) \(style): no beat-match into the stream")
                XCTAssertTrue(p.issues.isEmpty, "pair \(i) \(style): \(p.issues)")
                // No pre-roll: the incoming source starts exactly at the layout's audible entry beat, never before it.
                XCTAssertEqual(p.recipe.incomingStartBeat, p.layout.audibleEntryBeat, "pair \(i) \(style)")
                XCTAssertGreaterThanOrEqual(p.recipe.incomingStartBeat, 0)
            }
        }
        XCTAssertFalse(unrestrictedKinds.isDisjoint(with: Self.blendKinds),
                      "the same pairs do blend without the constraint (\(unrestrictedKinds)), so the filter is what restricts them")
    }

    func testNoOverlapKeepsScoringAmongTheAllowedKinds() {
        var constraints = TransitionConstraints()
        constraints.noOverlap = true
        // Unknown grids (live analyses that never locked): energy way up -> the cut on the one outranks the echo out,
        // exactly as without the constraint; flat energy -> the echo out.
        let low = analysis(energy: 4, gridConfidence: 0, source: .live)
        let high = analysis(energy: 8, gridConfidence: 0, source: .live)
        let up = TransitionSelector.choose(from: track("o", low), to: track("i", high), style: .smart, constraints: constraints)
        XCTAssertEqual(up.kind, .quickCut)
        let flat = TransitionSelector.choose(from: track("o", low), to: track("i", low), style: .smart, constraints: constraints)
        XCTAssertEqual(flat.kind, .echoOut)
        // A grid-less pair still gets a runnable restricted plan.
        let blind = TransitionSelector.plan(from: track("x", duration: 200, nil), to: track("y", duration: 200, nil),
                                            style: .variety, constraints: constraints)
        XCTAssertTrue([.quickCut, .echoOut].contains(blind.recipe.kind))
        XCTAssertTrue(blind.issues.isEmpty)
    }

    // MARK: - Songs that drift

    /// `bpm` in the beginning, `end` at the end, over 640 beats.
    private func driftingGrid(from bpm: Double, to end: Double) -> BeatGrid {
        var beats = [0.2]
        for beat in 0..<640 { beats.append(beats[beat] + 60 / (bpm + (end - bpm) * Double(beat) / 640)) }
        return BeatGrid(bpm: 640 * 60 / (beats[640] - beats[0]), firstBeatSeconds: 0.2, confidence: 0.9, beatTimes: beats)
    }

    func testTheTempoOfASongThatDriftsDependsOnThePlace() {
        let grid = driftingGrid(from: 120, to: 128)
        XCTAssertEqual(grid.bpm(around: -5), 120.2, accuracy: 0.1)
        XCTAssertEqual(grid.bpm(around: grid.beatTimes![320]), 124, accuracy: 0.1)
        XCTAssertEqual(grid.bpm(around: 10_000), 127.8, accuracy: 0.1)
        XCTAssertEqual(BeatGrid(bpm: 124, firstBeatSeconds: 0.2, confidence: 0.9).bpm(around: 60), 124)
    }

    func testABlendMatchesTheTempoWhereItHappens() {
        var out = analysis(bpm: 124, duration: 308)
        out.grid = driftingGrid(from: 120, to: 128)
        let plan = TransitionSelector.plan(from: track("o", duration: 308, out), to: track("i", analysis(bpm: 126)), style: .classic)
        XCTAssertTrue(plan.recipe.requiresBeatMatch)
        let there = out.grid!.bpm(around: plan.outgoingEntrySeconds)
        XCTAssertGreaterThan(there, 126, "its end is faster than the average")
        XCTAssertEqual(plan.recipe.tempo.incomingRate, there / 126, accuracy: 1e-6)
    }
}
