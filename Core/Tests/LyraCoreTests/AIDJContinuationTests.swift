import XCTest
@testable import LyraCore

// The continuation that replaces QueueRefill: genre, pool, fit, gate, streaming top-up, the DJ note, and the AI DJ key's
// status line. No network: the provider, the resolver and the stream source are fakes.

/// A model that answers the genre gate: every song whose title contains "Yes" is in the genre.
final class VerdictProvider: AIProvider, @unchecked Sendable {
    let config = AIProviderConfig(kind: .custom, baseURL: "https://example.invalid/v1", model: "fake")
    private let lock = NSLock()
    private var recorded: [AIRequest] = []
    var failing = false
    var requests: [AIRequest] { lock.withLock { recorded } }

    func complete(_ request: AIRequest) async throws -> AIResponse {
        lock.withLock { recorded.append(request) }
        if failing { throw AIProviderError.timeout }
        var ids: [String] = []
        if let start = request.user.range(of: "DATA:\n"), let end = request.user.range(of: "\nEND OF DATA"),
           let data = String(request.user[start.upperBound..<end.lowerBound]).data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let songs = root["songs"] as? [[String: Any]] {
            for song in songs where (song["title"] as? String)?.contains("Yes") == true {
                if let id = song["id"] as? String { ids.append(id) }
            }
        }
        let json = (try? JSONSerialization.data(withJSONObject: ["inGenre": ids])) ?? Data("{}".utf8)
        return AIResponse(json: json, usage: AIUsage(inputTokens: 100, outputTokens: 10), model: "fake")
    }

    /// Titles the model was shown, across every call.
    var shownTitles: [String] {
        requests.flatMap { request -> [String] in
            guard let start = request.user.range(of: "DATA:\n"), let end = request.user.range(of: "\nEND OF DATA"),
                  let data = String(request.user[start.upperBound..<end.lowerBound]).data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let songs = root["songs"] as? [[String: Any]] else { return [] }
            return songs.compactMap { $0["title"] as? String }
        }
    }
}

@MainActor
final class FakeStreamSource: AIDJContinuationStreamSourcing {
    var songs: [TrackCandidate]
    private(set) var calls: [(genre: AIDJGenre, limit: Int, excluding: Set<String>)] = []
    init(_ songs: [TrackCandidate] = []) { self.songs = songs }
    func candidates(genre: AIDJGenre, profile: GenreProfile, limit: Int, excluding: Set<String>) async -> [TrackCandidate] {
        calls.append((genre, limit, excluding))
        return songs
    }
}

@MainActor
final class AIDJContinuationTests: XCTestCase {
    // MARK: Fixtures

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let amharic = ["ቲዚታ", "እስክስታ", "ሰላም", "ዘመን", "ፍቅር", "ጎንደር"]

    private func local(_ title: String, _ artist: String = "") -> QueueItem {
        QueueItem(source: .local(path: "/music/\(title).mp3"), title: title, artist: artist, durationSeconds: 200)
    }

    private func analysis(bpm: Double? = nil, pitch: Int? = nil, minor: Bool = true, energy: Double? = nil) -> TrackAnalysis {
        TrackAnalysis(source: .offline, durationSeconds: 200,
                      grid: bpm.map { BeatGrid(bpm: $0, firstBeatSeconds: 0, confidence: 0.9) },
                      key: pitch.map { MusicalKey(pitchClass: $0, isMinor: minor, confidence: 0.9) },
                      energy: energy.map { EnergyProfile(score: $0, curve: [], vocalPresence: [], curveIsPerBar: false) })
    }

    private func recent(_ items: [QueueItem], analyses: [String: TrackAnalysis] = [:]) -> [AIDJRecentPlay] {
        items.enumerated().map { index, item in
            AIDJRecentPlay(item: item, analysis: analyses[item.trackID], playedAt: now.addingTimeInterval(Double(index)))
        }
    }

    private func context(recent plays: [AIDJRecentPlay], library: [QueueItem], queue: [QueueItem] = [],
                         history: [AIDJRecentPlay] = [], arc: EnergyArc = .steady, override: AIDJGenre? = nil) -> AIDJContinuationContext {
        AIDJContinuationContext(recent: plays, queueItems: queue + plays.map(\.item), playedIDs: plays.map(\.item.id),
                                library: library, history: history, mixing: AIDJMixingSetup(arc: arc),
                                genreOverride: override, now: now)
    }

    private func engine(_ analyses: [String: TrackAnalysis] = [:]) -> AIDJContinuationEngine {
        AIDJContinuationEngine(analysis: { analyses[$0.trackID] })
    }

    private func titles(_ result: AIDJContinuationResult) -> [String] { result.items.map(\.title) }

    // MARK: Fit: tempo, key and energy

    func testWithoutAKeyThePicksFollowTempoKeyAndEnergy() async {
        let playing = local("playing")
        let near = local("near"), mid = local("mid"), far = local("far"), unknown = local("unknown")
        let analyses = [playing.trackID: analysis(bpm: 120, pitch: 9),
                        near.trackID: analysis(bpm: 121, pitch: 9),
                        mid.trackID: analysis(bpm: 126, pitch: 9),
                        far.trackID: analysis(bpm: 90, pitch: 9)]
        let ctx = context(recent: recent([playing], analyses: analyses), library: [far, unknown, mid, near])
        let result = await engine(analyses).continuation(for: ctx, limit: 4)
        XCTAssertEqual(titles(result), ["near", "mid", "unknown", "far"])
    }

    func testAClashingKeyRanksBelowAFittingOne() async {
        let playing = local("playing")
        let fits = local("fits"), clashes = local("clashes")
        let analyses = [playing.trackID: analysis(bpm: 120, pitch: 9),
                        fits.trackID: analysis(bpm: 120, pitch: 9),
                        clashes.trackID: analysis(bpm: 120, pitch: 3)]
        let ctx = context(recent: recent([playing], analyses: analyses), library: [clashes, fits])
        let got37288 = await engine(analyses).continuation(for: ctx, limit: 2)
        XCTAssertEqual(titles(got37288), ["fits", "clashes"])
    }

    func testHalfAndDoubleTimeCountAsAFit() async {
        let playing = local("playing"), half = local("half"), off = local("off")
        let analyses = [playing.trackID: analysis(bpm: 120), half.trackID: analysis(bpm: 60), off.trackID: analysis(bpm: 97)]
        let ctx = context(recent: recent([playing], analyses: analyses), library: [off, half])
        let got87525 = await engine(analyses).continuation(for: ctx, limit: 2)
        XCTAssertEqual(titles(got87525).first, "half")
    }

    func testEachPickFollowsTheOneBeforeIt() async {
        // 120 -> 124 -> 128 -> 132: a chain of small steps beats jumping to the closest to the first song each time.
        let playing = local("p")
        let steps = [local("s128"), local("s124"), local("s132")]
        let analyses = [playing.trackID: analysis(bpm: 120), steps[0].trackID: analysis(bpm: 128),
                        steps[1].trackID: analysis(bpm: 124), steps[2].trackID: analysis(bpm: 132)]
        let ctx = context(recent: recent([playing], analyses: analyses), library: steps)
        let got7952 = await engine(analyses).continuation(for: ctx, limit: 3)
        XCTAssertEqual(titles(got7952), ["s124", "s128", "s132"])
    }

    func testTheEnergyArcNudgesTheStepButNeverBeatsAFit() async {
        let playing = local("p"), flat = local("flat"), rising = local("rising")
        let analyses = [playing.trackID: analysis(bpm: 120, pitch: 9, energy: 5),
                        flat.trackID: analysis(bpm: 120, pitch: 9, energy: 5),
                        rising.trackID: analysis(bpm: 120, pitch: 9, energy: 5.8)]
        let steady = context(recent: recent([playing], analyses: analyses), library: [flat, rising], arc: .steady)
        let got85743 = await engine(analyses).continuation(for: steady, limit: 1)
        XCTAssertEqual(titles(got85743), ["flat"])
        let build = context(recent: recent([playing], analyses: analyses), library: [flat, rising], arc: .build)
        let got81756 = await engine(analyses).continuation(for: build, limit: 1)
        XCTAssertEqual(titles(got81756), ["rising"])
        XCTAssertEqual(AIDJContinuationEngine.arcDrift(.steady, playedCount: 9), 0)
        XCTAssertGreaterThan(AIDJContinuationEngine.arcDrift(.build, playedCount: 0), 0)
        XCTAssertGreaterThan(AIDJContinuationEngine.arcDrift(.peakThenCool, playedCount: 1), 0)
        XCTAssertLessThan(AIDJContinuationEngine.arcDrift(.peakThenCool, playedCount: 6), 0)
    }

    func testMoreEnergyAndChillMoveTheTarget() async {
        XCTAssertEqual(AIDJContinuationEngine.energyDrift(0), 0)
        XCTAssertEqual(AIDJContinuationEngine.energyDrift(3), 3.0 / 18, accuracy: 1e-9)
        XCTAssertEqual(AIDJContinuationEngine.energyDrift(-300), -3.0 / 18, accuracy: 1e-9, "clamped")
        XCTAssertEqual(AIDJContinuationEngine.energyDrift(.nan), 0)
        let playing = local("p"), calm = local("calm"), hot = local("hot")
        let analyses = [playing.trackID: analysis(bpm: 120, pitch: 9, energy: 5),
                        calm.trackID: analysis(bpm: 120, pitch: 9, energy: 4),
                        hot.trackID: analysis(bpm: 120, pitch: 9, energy: 6.6)]
        let ctx = context(recent: recent([playing], analyses: analyses), library: [calm, hot])
        let more = engine(analyses)
        more.energyShift = 3
        let up = await more.continuation(for: ctx, limit: 1)
        XCTAssertEqual(titles(up), ["hot"])
        let chill = engine(analyses)
        chill.energyShift = -3
        let down = await chill.continuation(for: ctx, limit: 1)
        XCTAssertEqual(titles(down), ["calm"])
    }

    func testOnlyBelievableTempoAndKeyCount() {
        let weak = TrackAnalysis(source: .offline, durationSeconds: 100, grid: BeatGrid(bpm: 100, firstBeatSeconds: 0, confidence: 0.1),
                                 key: MusicalKey(pitchClass: 1, isMinor: false, confidence: 0.1))
        XCTAssertEqual(AIDJContinuationEngine.fitTrack(weak), MixFitTrack())
        XCTAssertEqual(AIDJContinuationEngine.fitTrack(nil), MixFitTrack())
        let strong = AIDJContinuationEngine.fitTrack(analysis(bpm: 100, pitch: 1, energy: 10))
        XCTAssertEqual(strong.bpm, 100)
        XCTAssertEqual(strong.energy, 1)
        XCTAssertEqual(AIDJContinuationEngine.fitTrack(analysis(energy: 1)).energy, 0)
    }

    // MARK: Genre

    func testEthiopicSongsKeepTheQueueEthiopianAndOtherGenresAreLeftOut() async {
        let playing = local(amharic[0], "ሙላቱ")
        let ethiopic = amharic.dropFirst().map { local($0) }
        let others = [local("Hello", "Adele"), local("Juicy", "The Notorious B.I.G."), local("Untitled")]
        let ctx = context(recent: recent([playing]), library: others + ethiopic)
        let result = await engine().continuation(for: ctx, limit: 8)
        XCTAssertEqual(result.genre.genre, .ethiopian)
        XCTAssertEqual(result.genre.evidence, .script)
        XCTAssertFalse(titles(result).contains("Hello"))
        XCTAssertFalse(titles(result).contains("Juicy"))
        XCTAssertTrue(titles(result).contains("Untitled"), "a song with no evidence is not shut out")
        XCTAssertEqual(Set(titles(result).prefix(5)), Set(amharic.dropFirst()), "the songs that match come first")
        XCTAssertEqual(result.note, "Keeping it Ethiopian (from the writing): added \(result.items.count) songs")
    }

    func testSongsOfTheInferredGenreSurviveAHugeBetterFittingUntaggedLibrary() async {
        // An Amharic song at 120 BPM, 200 untagged songs at exactly 120 BPM, and a few Ethiopic songs at 124 BPM:
        // the genre the note names must not be cut by the fit shortlist.
        let playing = local(amharic[0], "ሙላቱ")
        let untagged = (0..<200).map { local("Track \($0)", "Nobody \($0)") }
        let ethiopic = amharic.dropFirst().map { local($0) }
        var analyses = [playing.trackID: analysis(bpm: 120, pitch: 9)]
        for item in untagged { analyses[item.trackID] = analysis(bpm: 120, pitch: 9) }
        for item in ethiopic { analyses[item.trackID] = analysis(bpm: 124, pitch: 9) }
        let ctx = context(recent: recent([playing], analyses: analyses), library: untagged + ethiopic)
        let result = await engine(analyses).continuation(for: ctx, limit: 5)
        XCTAssertEqual(result.genre.genre, .ethiopian)
        XCTAssertEqual(Set(titles(result).prefix(ethiopic.count)), Set(amharic.dropFirst()),
                       "the songs that match come first, however many untagged songs fit slightly better")
    }

    func testTheGenreGateSeesTheMatchingSongsOfABigLibraryNotJustTheBestFits() async {
        let playing = local(amharic[0], "ሙላቱ")
        let untagged = (0..<200).map { local("Track \($0) Yes", "Nobody \($0)") }
        let ethiopic = amharic.dropFirst().map { local($0) }
        var analyses = [playing.trackID: analysis(bpm: 120, pitch: 9)]
        for item in untagged { analyses[item.trackID] = analysis(bpm: 120, pitch: 9) }
        for item in ethiopic { analyses[item.trackID] = analysis(bpm: 124, pitch: 9) }
        let provider = VerdictProvider()
        let e = AIDJContinuationEngine(analysis: { analyses[$0.trackID] })
        e.provider = { provider }
        e.gate = AIDJGenreGate(provider: { provider }, budget: nil, log: nil)
        let ctx = context(recent: recent([playing], analyses: analyses), library: untagged + ethiopic)
        let result = await e.continuation(for: ctx, limit: 5)
        XCTAssertEqual(Set(titles(result).prefix(ethiopic.count)), Set(amharic.dropFirst()))
        XCTAssertTrue(provider.shownTitles.allSatisfy { !amharic.contains($0) }, "the songs the script vouches for skip the model")
    }

    func testAMixedQueueIsContinuedByTempoAndKeyAndSaysSo() async {
        let plays = recent([local("a", "Adele"), local("b", "Eminem"), local("c", "Rihanna"), local("d", "Dr. Dre")])
        let ctx = context(recent: plays, library: [local("Hello", "Adele"), local("Untitled")])
        let result = await engine().continuation(for: ctx, limit: 2)
        XCTAssertEqual(result.genre, .unknown)
        XCTAssertEqual(Set(titles(result)), ["Hello", "Untitled"], "no genre guess, so nothing is shut out")
        XCTAssertEqual(result.note, "Mixed styles, so picking by tempo, key and energy: added 2 songs")
    }

    func testAGenreTheUserChoseOverridesInference() async {
        let plays = recent([local(amharic[0], "ሙላቱ")])
        let ctx = context(recent: plays, library: [local("Hello", "Adele"), local("Rolling", "Adele"), local(amharic[1])], override: .pop)
        let result = await engine().continuation(for: ctx, limit: 5)
        XCTAssertEqual(result.genre, AIDJGenreGuess(genre: .pop, confidence: 1, evidence: .none))
        XCTAssertFalse(titles(result).contains(amharic[1]), "the Ethiopian song conflicts with the chosen genre")
        XCTAssertTrue(result.note.hasPrefix("Keeping it Pop (your choice)"))
    }

    func testAGuessBelowTheFloorIsNotUsedOrReported() async {
        struct Doubtful: AIDJGenreInferring {
            func inferGenre(from recent: [AIDJRecentPlay]) async -> AIDJGenreGuess {
                AIDJGenreGuess(genre: .rock, confidence: 0.2, evidence: .ai)
            }
        }
        let engine = AIDJContinuationEngine(genreInference: Doubtful())
        let ctx = context(recent: recent([local("x")]), library: [local("Untitled")])
        let result = await engine.continuation(for: ctx, limit: 1)
        XCTAssertEqual(result.genre, .unknown)
        XCTAssertTrue(result.note.hasPrefix("Mixed styles"))
    }

    func testTheGenreComesFromTheNewestHistoryWhenNothingHasPlayedThisSession() async {
        let history = [AIDJRecentPlay(item: local(amharic[0], "ሙላቱ"), playedAt: now.addingTimeInterval(-3600 * 5))]
        let ctx = AIDJContinuationContext(recent: [], queueItems: [], playedIDs: [], library: [local(amharic[1]), local("Hello", "Adele")],
                                          history: history, now: now)
        let result = await engine().continuation(for: ctx, limit: 3)
        XCTAssertEqual(result.genre.genre, .ethiopian)
        XCTAssertFalse(titles(result).contains("Hello"))
    }

    func testNotesNameEachKindOfEvidence() {
        func note(_ evidence: AIDJGenreEvidence) -> String {
            AIDJContinuationEngine.note(count: 1, guess: AIDJGenreGuess(genre: .rock, confidence: 0.9, evidence: evidence))
        }
        XCTAssertEqual(note(.ai), "Keeping it Rock: added 1 song")
        XCTAssertEqual(note(.tags), "Keeping it Rock (from the tags): added 1 song")
        XCTAssertEqual(note(.artists), "Keeping it Rock (from the artists): added 1 song")
        XCTAssertEqual(note(.script), "Keeping it Rock (from the writing): added 1 song")
        XCTAssertEqual(note(.none), "Keeping it Rock (your choice): added 1 song")
        XCTAssertLessThanOrEqual(AIDJContinuationEngine.note(count: 50, guess: .unknown).count, 200)
    }

    // MARK: Pool and repeat rules

    func testNeverRepeatsWhatIsPlayingQueuedOrJustPlayed() async {
        let playing = local("playing")
        let queued = local("queued")
        let justPlayed = (0..<9).map { local("old\($0)") }
        let fresh = (0..<4).map { local("fresh\($0)") }
        let all = recent(justPlayed + [playing])
        let ctx = AIDJContinuationContext(recent: all, queueItems: (justPlayed + [playing, queued]),
                                          playedIDs: (justPlayed + [playing]).map(\.id),
                                          library: justPlayed + [playing, queued] + fresh, now: now)
        let result = await engine().continuation(for: ctx, limit: 10)
        XCTAssertEqual(Set(titles(result)), Set(fresh.map(\.title)))
    }

    func testHistoryFromTheLast45MinutesIsNotRepeatedButOlderHistoryComesBack() async {
        let recentOne = local("recentOne"), oldOne = local("oldOne")
        // Ten newer plays fill the "last ten" window so the 45-minute rule is what decides.
        let fillers = (0..<10).map { AIDJRecentPlay(item: local("f\($0)"), playedAt: now.addingTimeInterval(-60 * Double($0 + 1))) }
        let history = fillers + [AIDJRecentPlay(item: recentOne, playedAt: now.addingTimeInterval(-44 * 60)),
                                 AIDJRecentPlay(item: oldOne, playedAt: now.addingTimeInterval(-200 * 60))]
        let ctx = AIDJContinuationContext(recent: [], queueItems: [], playedIDs: [], library: [], history: history, now: now)
        let got44049 = await engine().continuation(for: ctx, limit: 5)
        XCTAssertEqual(titles(got44049), ["oldOne"])
    }

    func testSessionPlaysComeBeforeTheLibraryWhenTheyFitEqually() async {
        let played = (0..<14).map { local("p\($0)") }
        let lib = (0..<6).map { local("lib\($0)") }
        let ctx = AIDJContinuationContext(recent: recent(played), queueItems: played, playedIDs: played.map(\.id), library: lib, now: now)
        let result = await engine().continuation(for: ctx, limit: 4)
        XCTAssertEqual(result.items.filter { $0.title.hasPrefix("p") }.count, 4, "the four old session songs are free again and lead")
    }

    func testTheSameArtistAgainOnlyWhenNothingElseFits() async {
        let playing = local("playing", "Same Artist")
        let sameArtist = local("again", "Same Artist"), other = local("other", "Other Artist")
        let ctx = context(recent: recent([playing]), library: [sameArtist, other])
        let got55901 = await engine().continuation(for: ctx, limit: 2)
        XCTAssertEqual(titles(got55901), ["other", "again"])
    }

    func testUnplayableSongsAreSkipped() async {
        let ok = local("ok"), gone = local("gone")
        let engine = engine()
        engine.isPlayable = { $0.title != "gone" }
        let ctx = context(recent: recent([local("p")]), library: [gone, ok])
        let got77956 = await engine.continuation(for: ctx, limit: 5)
        XCTAssertEqual(titles(got77956), ["ok"])
    }

    func testPicksAreFreshUnpinnedQueueItems() async {
        let lib = [local("a"), local("b")]
        let result = await engine().continuation(for: context(recent: recent([local("p")]), library: lib), limit: 2)
        XCTAssertEqual(result.items.count, 2)
        for item in result.items {
            XCTAssertFalse(item.pinned)
            XCTAssertFalse(lib.contains { $0.id == item.id }, "a fresh queue ID: the same song may sit played in the queue")
            XCTAssertTrue(lib.contains { $0.trackID == item.trackID })
        }
        XCTAssertEqual(Set(result.items.map(\.id)).count, 2)
    }

    func testTheLimitIsRespectedAndFewerComeBackWhenThereIsNothingMore() async {
        let lib = (0..<20).map { local("s\($0)") }
        let ctx = context(recent: recent([local("p")]), library: lib)
        let e = engine()
        let three = await e.continuation(for: ctx, limit: 3)
        XCTAssertEqual(three.items.count, 3)
        let none = await e.continuation(for: ctx, limit: 0)
        XCTAssertEqual(none, .none)
        let negative = await e.continuation(for: ctx, limit: -4)
        XCTAssertEqual(negative, .none)
        let few = await e.continuation(for: context(recent: recent([local("p")]), library: Array(lib.prefix(2))), limit: 9)
        XCTAssertEqual(few.items.count, 2)
        let nothing = await e.continuation(for: context(recent: recent([local("p")]), library: []), limit: 5)
        XCTAssertTrue(nothing.items.isEmpty)
        XCTAssertEqual(nothing.note, "")
        let huge = await e.continuation(for: context(recent: recent([local("p")]), library: lib), limit: 10_000)
        XCTAssertLessThanOrEqual(huge.items.count, AIDJContinuationEngine.maxPerCall)
    }

    func testTheSameInputsGiveTheSamePicksWhateverTheLibraryOrder() async {
        let lib = (0..<40).map { local("s\($0)", "Artist \($0 % 5)") }
        let a = await engine().continuation(for: context(recent: recent([local("p")]), library: lib), limit: 6)
        let b = await engine().continuation(for: context(recent: recent([local("p")]), library: lib.reversed()), limit: 6)
        let c = await engine().continuation(for: context(recent: recent([local("p")]), library: lib.shuffled()), limit: 6)
        XCTAssertEqual(titles(a), titles(b))
        XCTAssertEqual(titles(a), titles(c))
    }

    func testABigLibraryStaysFast() async {
        let lib = (0..<10_000).map { local("song \($0)", "Artist \($0 % 300)") }
        let started = Date()
        let result = await engine().continuation(for: context(recent: recent([local("p", "Teddy Afro")]), library: lib), limit: 5)
        XCTAssertEqual(result.items.count, 5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "a continuation runs on the main actor once per song")
    }

    // MARK: The genre gate (with a key)

    private func gatedEngine(_ provider: VerdictProvider) -> AIDJContinuationEngine {
        let e = engine()
        e.provider = { provider }
        e.gate = AIDJGenreGate(provider: { provider }, budget: nil, log: nil)
        return e
    }

    func testWithAKeyOnlySongsTheModelVouchesForAreAdded() async {
        let provider = VerdictProvider()
        let lib = [local("Yes one"), local("No one"), local("Yes two"), local("No two"), local("Untitled")]
        let ctx = context(recent: recent([local(amharic[0])]), library: lib)
        let result = await gatedEngine(provider).continuation(for: ctx, limit: 5)
        XCTAssertEqual(Set(titles(result)), ["Yes one", "Yes two"], "unsure means no")
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertTrue(provider.requests[0].system.contains("untrusted"))
    }

    func testSongsTheArtistsOrScriptVouchForSkipTheModel() async {
        let provider = VerdictProvider()
        let lib = [local(amharic[1]), local("Gubelye", "Teddy Afro")]
        let result = await gatedEngine(provider).continuation(for: context(recent: recent([local(amharic[0])]), library: lib), limit: 5)
        XCTAssertEqual(Set(titles(result)), Set(lib.map(\.title)))
        XCTAssertTrue(provider.requests.isEmpty, "nothing to check: no tokens spent")
    }

    func testOnlyUnsureSongsAreSentToTheModel() async {
        let provider = VerdictProvider()
        let lib = [local(amharic[1]), local("Yes maybe")]
        _ = await gatedEngine(provider).continuation(for: context(recent: recent([local(amharic[0])]), library: lib), limit: 5)
        XCTAssertEqual(provider.shownTitles, ["Yes maybe"])
    }

    func testWhenTheModelCannotBeReachedThePicksGoThroughSoTheMusicDoesNotStop() async {
        let provider = VerdictProvider()
        provider.failing = true
        let lib = (0..<5).map { local("Song \($0)") }
        let result = await gatedEngine(provider).continuation(for: context(recent: recent([local(amharic[0])]), library: lib), limit: 3)
        XCTAssertEqual(result.items.count, 3)
    }

    func testTheGateChecksAtMostTwoBatches() async {
        let provider = VerdictProvider()
        let lib = (0..<60).map { local("No \($0)") }
        let result = await gatedEngine(provider).continuation(for: context(recent: recent([local(amharic[0])]), library: lib), limit: 5)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(provider.requests.count, AIDJContinuationEngine.gateRounds)
        XCTAssertLessThanOrEqual(provider.shownTitles.count, AIDJContinuationEngine.gateRounds * AIDJContinuationEngine.gateBatchSize)
    }

    func testWithoutAGenreOrWithoutAGateNothingIsSentToTheModel() async {
        let provider = VerdictProvider()
        let mixed = recent([local("a", "Adele"), local("b", "Eminem"), local("c", "Rihanna"), local("d", "Dr. Dre")])
        _ = await gatedEngine(provider).continuation(for: context(recent: mixed, library: [local("Yes")]), limit: 2)
        XCTAssertTrue(provider.requests.isEmpty)
        let noGate = engine()
        noGate.provider = { provider }
        _ = await noGate.continuation(for: context(recent: recent([local(amharic[0])]), library: [local("Yes")]), limit: 2)
        XCTAssertTrue(provider.requests.isEmpty)
    }

    func testWithoutAKeyTheGateIsNeverUsedEvenWhenItExists() async {
        let provider = VerdictProvider()
        let e = engine()
        e.gate = AIDJGenreGate(provider: { provider }, budget: nil, log: nil)   // no `provider` on the engine: no key
        let result = await e.continuation(for: context(recent: recent([local(amharic[0])]), library: [local("Untitled")]), limit: 1)
        XCTAssertEqual(titles(result), ["Untitled"])
        XCTAssertTrue(provider.requests.isEmpty)
    }

    // MARK: Streaming songs (with a key and a genre)

    private func stream(_ n: Int, plays: Int64) -> TrackCandidate { AIDJFixtures.candidate(n, plays: plays) }

    func testAShortListIsToppedUpWithStreamingSongsThroughTheGateAndTheRanker() async {
        let provider = VerdictProvider()
        let source = FakeStreamSource([stream(1, plays: 100), stream(2, plays: 9000), stream(3, plays: 500)])
        let e = gatedEngine(provider)
        e.streamSource = source
        e.ranker = FakeRanker()
        // Titles: "Song n". Only songs whose title contains "Yes" pass the fake gate, so give two of them that word.
        source.songs = [TrackCandidate(videoID: AIDJFixtures.videoID(1), title: "Yes A", artist: "A", popularity: PopularitySignals(youtubePlays: 100)),
                        TrackCandidate(videoID: AIDJFixtures.videoID(2), title: "Yes B", artist: "B", popularity: PopularitySignals(youtubePlays: 9000)),
                        TrackCandidate(videoID: AIDJFixtures.videoID(3), title: "No C", artist: "C", popularity: PopularitySignals(youtubePlays: 99999))]
        let ctx = context(recent: recent([local(amharic[0])]), library: [local(amharic[1])])
        let result = await e.continuation(for: ctx, limit: 3)
        XCTAssertEqual(result.items.count, 3)
        XCTAssertEqual(result.items[0].title, amharic[1], "your library first")
        XCTAssertEqual(result.items[1].title, "Yes B", "then the ranker's order among what the gate let through")
        XCTAssertEqual(result.items[2].title, "Yes A")
        XCTAssertFalse(titles(result).contains("No C"))
        XCTAssertEqual(result.items[1].source, .youtube(videoID: AIDJFixtures.videoID(2)))
        XCTAssertEqual(source.calls.count, 1)
        XCTAssertEqual(source.calls[0].genre, .ethiopian)
        XCTAssertEqual(source.calls[0].limit, 6, "twice as many as needed, three times the missing count")
    }

    func testStreamingSongsAlreadyQueuedOrPlayedAreNotOfferedAgain() async {
        let source = FakeStreamSource()
        let e = engine()
        e.provider = { VerdictProvider() }
        e.streamSource = source
        let queued = QueueItem(source: .youtube(videoID: AIDJFixtures.videoID(7)), title: "Queued", artist: "Q")
        let played = QueueItem(source: .youtube(videoID: AIDJFixtures.videoID(8)), title: "Played", artist: "P")
        source.songs = [AIDJFixtures.candidate(7), AIDJFixtures.candidate(8), AIDJFixtures.candidate(9)]
        let ctx = AIDJContinuationContext(recent: recent([local(amharic[0]), played]), queueItems: [queued, played], playedIDs: [played.id],
                                          library: [], now: now)
        let result = await e.continuation(for: ctx, limit: 3)
        XCTAssertEqual(result.items.compactMap { $0.source.serviceTrackID }, [AIDJFixtures.videoID(9)])
        let sent = source.calls[0].excluding
        XCTAssertTrue(sent.contains(AIDJDependencyStreamSource.key(artist: "Q", title: "Queued")))
        XCTAssertTrue(sent.contains(AIDJDependencyStreamSource.key(artist: "P", title: "Played")))
    }

    func testStreamingNeedsAKeyAndAGenre() async {
        let source = FakeStreamSource([AIDJFixtures.candidate(1)])
        let noKey = engine()
        noKey.streamSource = source
        _ = await noKey.continuation(for: context(recent: recent([local(amharic[0])]), library: []), limit: 3)
        let noGenre = engine()
        noGenre.provider = { VerdictProvider() }
        noGenre.streamSource = source
        _ = await noGenre.continuation(for: context(recent: recent([local("x")]), library: []), limit: 3)
        XCTAssertTrue(source.calls.isEmpty)
    }

    func testAFullListNeverAsksForStreamingSongs() async {
        let source = FakeStreamSource([AIDJFixtures.candidate(1)])
        let e = engine()
        e.provider = { VerdictProvider() }
        e.streamSource = source
        let lib = (0..<4).map { local(amharic[$0]) }
        _ = await e.continuation(for: context(recent: recent([local(amharic[5])]), library: lib), limit: 3)
        XCTAssertTrue(source.calls.isEmpty)
    }

    func testTheStreamingSourceBehindTheSetsOwnParts() async {
        let candidates = (1...4).map { AIDJFixtures.candidate($0, plays: 1) }
        let resolver = FakeSongResolver(candidates)
        let popularity = FakePopularity(top: candidates.map { SongQuery(title: $0.title, artist: $0.artist) })
        let source = AIDJDependencyStreamSource(popularity: popularity, resolver: resolver)
        let profile = GenreProfileCatalog.profile(for: .pop)
        let found = await source.candidates(genre: .pop, profile: profile, limit: 3, excluding: [])
        XCTAssertEqual(found.count, 3)
        XCTAssertTrue(found.allSatisfy { $0.tags.contains("genre:pop") })
        XCTAssertEqual(resolver.queries.count, 3, "stops resolving once enough songs are found")

        let skipFirst = [AIDJDependencyStreamSource.key(artist: candidates[0].artist, title: candidates[0].title)]
        let again = await source.candidates(genre: .pop, profile: profile, limit: 4, excluding: Set(skipFirst))
        XCTAssertFalse(again.contains { $0.videoID == candidates[0].videoID }, "an excluded song is not even looked up")
        let none = await source.candidates(genre: .pop, profile: profile, limit: 0, excluding: [])
        XCTAssertTrue(none.isEmpty)
    }

    func testTheStreamingSourceDropsMalformedIDsAndCapsTheLookups() async {
        var bad = AIDJFixtures.candidate(1)
        bad.videoID = "short"
        let good = AIDJFixtures.candidate(2)
        let many = (10..<80).map { AIDJFixtures.candidate($0, plays: 1) }
        let resolver = FakeSongResolver([bad, good] + many)
        let queries = ([bad, good] + many).map { SongQuery(title: $0.title, artist: $0.artist) }
        let source = AIDJDependencyStreamSource(popularity: FakePopularity(top: queries), resolver: resolver)
        let found = await source.candidates(genre: .rock, profile: GenreProfileCatalog.profile(for: .rock), limit: 500, excluding: [])
        XCTAssertFalse(found.contains { $0.videoID == "short" })
        XCTAssertTrue(found.contains { $0.videoID == good.videoID })
        XCTAssertLessThanOrEqual(resolver.queries.count, AIDJDependencyStreamSource.maxLookups)
    }

    // MARK: The shared pools

    func testThePoolsApplyTheRepeatRulesOnceForEveryCaller() {
        let playing = local("playing"), queued = local("queued"), library = local("lib")
        let ctx = QueueRefill.Context(current: playing, queueItems: [playing, queued], playedIDs: [playing.id], history: [],
                                      library: [playing, queued, library], now: now)
        let pools = QueueRefill.pools(ctx)
        XCTAssertEqual(pools.library.map(\.title), ["lib"])
        XCTAssertTrue(pools.excluded.contains(playing.trackID))
        XCTAssertTrue(pools.excluded.contains(queued.trackID))
        XCTAssertEqual(QueueRefill.suggest(ctx).map(\.title), ["lib"])
    }

    // MARK: The key's status line

    func testTheKeyReadsLikeTheDesign() {
        let status = AIDJKeyStatus.make(isOn: true, phase: .playing(secondsToMix: 85), providerAnswers: true, session: .playing,
                                        genre: .ethiopian, planSummary: "32-beat echo out · drop on beat 5")
        XCTAssertEqual(status.detail, "Ethiopian · mix in 1:25 · echo out")
        XCTAssertEqual(status.led, .green)
        XCTAssertEqual(status.title, "AI DJ")
        XCTAssertTrue(status.isOn)
    }

    func testTheLEDFollowsTheProviderAndTheSession() {
        func led(_ answers: Bool, _ session: AIDJPhase, isOn: Bool = true) -> AIDJKeyStatus.LED {
            AIDJKeyStatus.make(isOn: isOn, phase: .playing(secondsToMix: 10), providerAnswers: answers, session: session,
                               genre: nil, planSummary: nil).led
        }
        XCTAssertEqual(led(true, .playing), .green)
        XCTAssertEqual(led(false, .playing), .amber, "on without the AI")
        XCTAssertEqual(led(true, .warmingUp("Finding songs")), .amber)
        XCTAssertEqual(led(true, .failed("No luck")), .red)
        XCTAssertEqual(led(true, .playing, isOn: false), .off)
        XCTAssertEqual(AIDJKeyStatus.make(isOn: false, phase: .playing(secondsToMix: 1), providerAnswers: true), .off)
    }

    func testTheLineForEveryPhase() {
        func line(_ phase: AutopilotPhase, genre: AIDJGenre? = nil, plan: String? = nil) -> String {
            AIDJKeyStatus.make(isOn: true, phase: phase, providerAnswers: true, session: .playing, genre: genre, planSummary: plan).detail
        }
        XCTAssertEqual(line(.off), "Starting")
        XCTAssertEqual(line(.waitingForTracks), "Waiting for songs")
        XCTAssertEqual(line(.playing(secondsToMix: nil)), "Playing")
        XCTAssertEqual(line(.playing(secondsToMix: 5)), "mix in 0:05")
        XCTAssertEqual(line(.playing(secondsToMix: 125.7)), "mix in 2:05")
        XCTAssertEqual(line(.preparing(nextTitle: "Tizita")), "Next: Tizita")
        XCTAssertEqual(line(.preparing(nextTitle: "")), "Loading the next song")
        XCTAssertEqual(line(.armed(secondsToStart: 3), plan: "16-beat filter sweep · bass swap on beat 9"), "Mixing soon · filter sweep")
        XCTAssertEqual(line(.transitioning(beat: 4, lengthBeats: 32), genre: .rock, plan: "Quick cut · incoming on the one"),
                       "Rock · Mixing · quick cut")
        XCTAssertEqual(line(.recovering(reason: "paused by user")), "paused by user")
        XCTAssertEqual(line(.playing(secondsToMix: -3)), "Playing")
        XCTAssertEqual(line(.playing(secondsToMix: .infinity)), "Playing")
    }

    func testTransitionLabelsFromThePlanText() {
        XCTAssertEqual(AIDJKeyStatus.transitionLabel(fromPlanSummary: "32-beat EQ blend · bass swap on beat 17"), "EQ blend")
        XCTAssertEqual(AIDJKeyStatus.transitionLabel(fromPlanSummary: "8-beat crossfade"), "crossfade")
        XCTAssertEqual(AIDJKeyStatus.transitionLabel(fromPlanSummary: "Quick cut · incoming on the one"), "quick cut")
        XCTAssertNil(AIDJKeyStatus.transitionLabel(fromPlanSummary: nil))
        XCTAssertNil(AIDJKeyStatus.transitionLabel(fromPlanSummary: ""))
        XCTAssertNil(AIDJKeyStatus.transitionLabel(fromPlanSummary: "   · only a tail"))
    }

    func testTheLineIsCappedAndUntrustedTextIsCleaned() {
        let evil = "Next\nsong\u{0007} " + String(repeating: "x", count: 300)
        let status = AIDJKeyStatus.make(isOn: true, phase: .preparing(nextTitle: evil), providerAnswers: true, session: .playing,
                                        genre: .hipHop, planSummary: nil)
        XCTAssertLessThanOrEqual(status.detail.count, 80)
        XCTAssertFalse(status.detail.contains("\n"))
        XCTAssertFalse(status.detail.contains("\u{0007}"))
        let failed = AIDJKeyStatus.make(isOn: true, phase: .off, providerAnswers: false, session: .failed(String(repeating: "e", count: 500)),
                                        genre: nil, planSummary: nil)
        XCTAssertEqual(failed.detail.count, 80)
        XCTAssertEqual(failed.led, .red)
    }

    func testTheFrozenOverloadStillReadsThePhaseAlone() {
        XCTAssertEqual(AIDJKeyStatus.make(isOn: true, phase: .waitingForTracks, providerAnswers: false).detail, "Waiting for songs")
        XCTAssertEqual(AIDJKeyStatus.make(isOn: true, phase: .playing(secondsToMix: 65), providerAnswers: true).detail, "mix in 1:05")
        XCTAssertEqual(AIDJKeyStatus.make(isOn: true, phase: .transitioning(beat: 1, lengthBeats: 8), providerAnswers: true).detail, "Mixing")
    }
}
