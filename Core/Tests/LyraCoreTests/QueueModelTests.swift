import XCTest
import LyraCore

/// B2: queue model (editing, played tracking, persistence, Smart Order) and import validation.
@MainActor
final class QueueModelTests: XCTestCase {
    // MARK: - Helpers

    private func item(_ name: String, local: Bool = true, artist: String? = nil, duration: Double? = 240) -> QueueItem {
        QueueItem(source: local ? .local(path: "/music/\(name).mp3") : .youtube(videoID: Self.videoID(name)),
                  title: name, artist: artist ?? "Artist \(name)", durationSeconds: duration)
    }

    /// 11-character URL-safe ID derived from a name.
    private static func videoID(_ name: String) -> String {
        String((name + "AAAAAAAAAAA").prefix(11))
    }

    private func titles(_ items: [QueueItem]) -> [String] { items.map(\.title) }

    private func makeModel(_ names: [String]) -> (QueueModel, [QueueItem]) {
        let model = QueueModel()
        let items = names.map { item($0) }
        model.append(items)
        return (model, items)
    }

    private func tempURL(_ name: String = "queue.json") -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-queue-tests-\(UUID().uuidString)")
        return dir.appendingPathComponent(name)
    }

    // MARK: - Editing

    func testAppendInsertAndDuplicateIDsIgnored() {
        let model = QueueModel()
        let a = item("a"), b = item("b"), c = item("c")
        model.append([a, b])
        model.insert([c], at: 1)
        XCTAssertEqual(titles(model.items), ["a", "c", "b"])
        model.append([a])   // same ID again
        XCTAssertEqual(model.items.count, 3)
        model.insert([item("z")], at: 99)   // clamped
        model.insert([item("y")], at: -5)
        XCTAssertEqual(titles(model.items), ["y", "a", "c", "b", "z"])
    }

    func testMoveMatchesSwiftUIOnMoveSemantics() {
        let (model, _) = makeModel(["a", "b", "c", "d"])
        model.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertEqual(titles(model.items), ["b", "c", "a", "d"])
        model.move(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        XCTAssertEqual(titles(model.items), ["d", "b", "c", "a"])
        model.move(fromOffsets: IndexSet([0, 1]), toOffset: 4)
        XCTAssertEqual(titles(model.items), ["c", "a", "d", "b"])
        model.move(fromOffsets: IndexSet([2, 3]), toOffset: 0)
        XCTAssertEqual(titles(model.items), ["d", "b", "c", "a"])
        model.move(fromOffsets: IndexSet(integer: 99), toOffset: 0)   // out of range: no-op
        XCTAssertEqual(titles(model.items), ["d", "b", "c", "a"])
    }

    func testRemoveAlsoForgetsPlayedState() {
        let (model, items) = makeModel(["a", "b", "c"])
        model.markPlayed(items[0].id)
        model.remove(ids: [items[0].id, items[2].id])
        XCTAssertEqual(titles(model.items), ["b"])
        XCTAssertTrue(model.playedIDs.isEmpty)
        XCTAssertEqual(titles(model.upcoming), ["b"])
    }

    func testPinAndClear() {
        let (model, items) = makeModel(["a", "b"])
        model.setPinned(items[1].id, true)
        XCTAssertEqual(model.items.map(\.pinned), [false, true])
        model.setPinned(items[1].id, false)
        XCTAssertEqual(model.items.map(\.pinned), [false, false])
        model.markPlayed(items[0].id)
        model.clear()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(model.playedIDs.isEmpty)
        XCTAssertTrue(model.upcoming.isEmpty)
    }

    func testMarkPlayedIsIdempotentAndIgnoresUnknownIDs() {
        let (model, items) = makeModel(["a", "b"])
        model.markPlayed(items[0].id)
        model.markPlayed(items[0].id)
        model.markPlayed(UUID())
        XCTAssertEqual(model.playedIDs, [items[0].id])
        XCTAssertEqual(titles(model.upcoming), ["b"])
        model.resetPlayed()
        XCTAssertEqual(titles(model.upcoming), ["a", "b"])
        model.markPlayed(items[0].id)
        model.removePlayed()
        XCTAssertEqual(titles(model.items), ["b"])
    }

    func testNextItemSkipsPlayedItems() {
        let (model, items) = makeModel(["a", "b", "c", "d"])
        XCTAssertEqual(model.nextItem(after: nil)?.title, "a")
        XCTAssertEqual(model.nextItem(after: items[0].id)?.title, "b")
        model.markPlayed(items[1].id)
        model.markPlayed(items[0].id)
        XCTAssertEqual(model.nextItem(after: nil)?.title, "c")
        XCTAssertEqual(model.nextItem(after: items[0].id)?.title, "c", "played b is skipped")
        XCTAssertEqual(model.nextItem(after: items[2].id)?.title, "d")
        XCTAssertNil(model.nextItem(after: items[3].id), "nothing after the last item")
        model.markPlayed(items[2].id)
        model.markPlayed(items[3].id)
        XCTAssertNil(model.nextItem(after: nil))
    }

    func testNextItemWithRemovedAnchorFallsBackToFirstUnplayed() {
        let (model, items) = makeModel(["a", "b", "c"])
        model.markPlayed(items[0].id)
        let gone = items[1].id
        model.remove(ids: [gone])
        XCTAssertEqual(model.nextItem(after: gone)?.title, "c")
    }

    // MARK: - Persistence

    func testPersistenceRoundTripAfterFlush() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = QueueModel(storageURL: url)
        let yt = QueueItem(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Song", artist: "Band",
                           durationSeconds: 213, artworkURL: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        let local = item("local", duration: nil)
        model.append([yt, local, item("third")])
        model.setPinned(local.id, true)
        model.markPlayed(yt.id)
        model.flush()

        let restored = QueueModel(storageURL: url)
        XCTAssertEqual(restored.items, model.items)
        XCTAssertEqual(restored.playedIDs, [yt.id])
        XCTAssertEqual(restored.upcoming.map(\.title), ["local", "third"])
        XCTAssertTrue(restored.items[1].pinned)
    }

    func testDebouncedWriteReachesDiskWithoutFlush() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = QueueModel(storageURL: url)
        model.append([item("a")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "write is debounced, not immediate")
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(QueueModel(storageURL: url).items.map(\.title), ["a"])
    }

    #if os(Windows)
    func testCorruptFileStartsEmptyKeepsBackupAndRecovers() async throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{ this is not json".utf8).write(to: url)

        let model = QueueModel(storageURL: url)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))

        model.append([item("fresh")])
        model.flush()
        XCTAssertEqual(QueueModel(storageURL: url).items.map(\.title), ["fresh"])
    }
    #else
    func testCorruptFileStartsEmptyKeepsBackupAndRecovers() throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{ this is not json".utf8).write(to: url)

        let model = QueueModel(storageURL: url)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))

        model.append([item("fresh")])
        model.flush()
        XCTAssertEqual(QueueModel(storageURL: url).items.map(\.title), ["fresh"])
    }
    #endif

    #if os(Windows)
    func testTolerantDecodeDropsBadItemsAndOrphanPlayedIDs() async throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let good = item("good")
        let encoder = JSONEncoder()
        let goodJSON = String(decoding: try encoder.encode(good), as: UTF8.self)
        let ghost = UUID().uuidString
        let json = """
        {"version":1,"items":[\(goodJSON),{"id":"not-a-uuid","title":5},{"junk":true}, \(goodJSON)],
         "playedIDs":["\(good.id.uuidString)","\(ghost)","oops"]}
        """
        try Data(json.utf8).write(to: url)

        let model = QueueModel(storageURL: url)
        XCTAssertEqual(model.items, [good], "bad entries and the duplicate ID are dropped")
        XCTAssertEqual(model.playedIDs, [good.id], "unknown and malformed played IDs are dropped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))
    }
    #else
    func testTolerantDecodeDropsBadItemsAndOrphanPlayedIDs() throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let good = item("good")
        let encoder = JSONEncoder()
        let goodJSON = String(decoding: try encoder.encode(good), as: UTF8.self)
        let ghost = UUID().uuidString
        let json = """
        {"version":1,"items":[\(goodJSON),{"id":"not-a-uuid","title":5},{"junk":true}, \(goodJSON)],
         "playedIDs":["\(good.id.uuidString)","\(ghost)","oops"]}
        """
        try Data(json.utf8).write(to: url)

        let model = QueueModel(storageURL: url)
        XCTAssertEqual(model.items, [good], "bad entries and the duplicate ID are dropped")
        XCTAssertEqual(model.playedIDs, [good.id], "unknown and malformed played IDs are dropped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))
    }
    #endif

    #if os(Windows)
    func testMissingFileAndWrongTypeAreHandled() async throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(QueueModel(storageURL: url).items.isEmpty)
        try Data("42".utf8).write(to: url)
        XCTAssertTrue(QueueModel(storageURL: url).items.isEmpty)
        try Data().write(to: url)
        XCTAssertTrue(QueueModel(storageURL: url).items.isEmpty)
    }
    #else
    func testMissingFileAndWrongTypeAreHandled() throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(QueueModel(storageURL: url).items.isEmpty)
        try Data("42".utf8).write(to: url)
        XCTAssertTrue(QueueModel(storageURL: url).items.isEmpty)
        try Data().write(to: url)
        XCTAssertTrue(QueueModel(storageURL: url).items.isEmpty)
    }
    #endif

    // MARK: - Smart Order

    @MainActor
    final class FakeAnalysis: AutopilotAnalysisProviding {
        var cached: [String: TrackAnalysis] = [:]
        var analyzable: [String: TrackAnalysis] = [:]
        private(set) var analyzeCalls: [String] = []
        var beforeReturn: (() -> Void)?

        func cachedAnalysis(for item: QueueItem) -> TrackAnalysis? { cached[item.trackID] }
        func analyze(_ item: QueueItem) async -> TrackAnalysis? {
            analyzeCalls.append(item.trackID)
            await Task.yield()
            beforeReturn?()
            return analyzable[item.trackID]
        }
        func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? { cached[item.trackID] }
    }

    private func key(_ camelot: String) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot")
    }

    private func analysis(bpm: Double, key camelot: String, energy: Double) -> TrackAnalysis {
        let grid = BeatGrid(bpm: bpm, firstBeatSeconds: 0.1, confidence: 0.9)
        let bars = 100
        let profile = EnergyProfile(score: energy, curve: [Float](repeating: 0.5, count: bars),
                                    vocalPresence: [Float](repeating: 0.1, count: bars), curveIsPerBar: true)
        return TrackAnalysis(source: .offline, durationSeconds: 240, grid: grid,
                             phrases: PhraseMap(phraseStartBeats: Array(stride(from: 0, to: 400, by: 32))),
                             key: key(camelot), energy: profile)
    }

    /// A deliberately scrambled set where a clearly better order exists.
    private func scrambledSet() -> (QueueModel, [QueueItem], FakeAnalysis) {
        // Tempo/key neighbours: 120/8A, 122/8A, 124/9A, 126/9A, 128/10A, 130/10A.
        let specs: [(String, Double, String)] = [
            ("t0", 130, "10A"), ("t1", 120, "8A"), ("t2", 128, "10A"),
            ("t3", 122, "8A"), ("t4", 126, "9A"), ("t5", 124, "9A")
        ]
        let model = QueueModel()
        let fake = FakeAnalysis()
        var items: [QueueItem] = []
        for (name, bpm, k) in specs {
            let it = item(name)
            items.append(it)
            fake.cached[it.trackID] = analysis(bpm: bpm, key: k, energy: 6)
        }
        model.append(items)
        return (model, items, fake)
    }

    private func planner(_ model: QueueModel, _ fake: FakeAnalysis) -> [PlannerTrack] {
        model.items.map { PlannerTrack(id: $0.trackID, title: $0.title, artist: $0.artist,
                                       durationSeconds: 240, analysis: fake.cached[$0.trackID]) }
    }

    func testSmartOrderImprovesScoreAndKeepsAllItems() async {
        let (model, items, fake) = scrambledSet()
        let before = SetPlanner.meanPairScore(planner(model, fake))
        await model.smartOrder(using: fake, arc: .steady)
        let after = SetPlanner.meanPairScore(planner(model, fake))
        XCTAssertGreaterThan(after, before + 0.02, "ordering must measurably improve the set")
        XCTAssertEqual(Set(model.items.map(\.id)), Set(items.map(\.id)), "permutation: nothing lost or duplicated")
        XCTAssertEqual(model.items.count, items.count)
    }

    func testSmartOrderKeepsPinnedItemsAtTheirIndices() async {
        let (model, items, fake) = scrambledSet()
        model.setPinned(items[0].id, true)   // slot 0
        model.setPinned(items[3].id, true)   // slot 3
        await model.smartOrder(using: fake, arc: .steady)
        XCTAssertEqual(model.items[0].id, items[0].id)
        XCTAssertEqual(model.items[3].id, items[3].id)
        XCTAssertEqual(Set(model.items.map(\.id)), Set(items.map(\.id)))
        XCTAssertTrue(model.items[0].pinned && model.items[3].pinned)
    }

    func testSmartOrderLeavesPlayedItemsExactlyWhereTheyAre() async {
        let (model, items, fake) = scrambledSet()
        // Slots 1 and 2 were already played (mid-set); slot 0 is unplayed and pinned.
        model.markPlayed(items[1].id)
        model.markPlayed(items[2].id)
        model.setPinned(items[0].id, true)
        let playedBefore = model.playedIDs
        await model.smartOrder(using: fake, arc: .build)
        XCTAssertEqual(model.items[1].id, items[1].id)
        XCTAssertEqual(model.items[2].id, items[2].id)
        XCTAssertEqual(model.items[0].id, items[0].id)
        XCTAssertEqual(model.playedIDs, playedBefore)
        XCTAssertEqual(Set(model.items.map(\.id)), Set(items.map(\.id)))
    }

    func testSmartOrderAnalyzesUncachedLocalItemsOnly() async {
        let model = QueueModel()
        let fake = FakeAnalysis()
        let local = item("loc")
        let yt = item("tube", local: false)
        let cachedLocal = item("cached")
        fake.analyzable[local.trackID] = analysis(bpm: 124, key: "8A", energy: 6)
        fake.cached[cachedLocal.trackID] = analysis(bpm: 124, key: "8A", energy: 6)
        model.append([local, yt, cachedLocal])
        await model.smartOrder(using: fake, arc: .steady)
        XCTAssertEqual(fake.analyzeCalls, [local.trackID], "no analysis for cached items or YouTube items")
    }

    func testSmartOrderRespectsEditsMadeWhileAnalyzing() async {
        let model = QueueModel()
        let fake = FakeAnalysis()
        let a = item("a"), b = item("b"), c = item("c"), late = item("late")
        for it in [a, b, c] { fake.analyzable[it.trackID] = analysis(bpm: 124, key: "8A", energy: 6) }
        model.append([a, b, c])
        fake.beforeReturn = { model.append([late]); model.remove(ids: [b.id]) }
        await model.smartOrder(using: fake, arc: .steady)
        XCTAssertEqual(Set(model.items.map(\.id)), Set([a.id, c.id, late.id]),
                       "the late add survives and the removed item stays removed")
    }

    func testSmartOrderWithNothingToMoveIsANoOp() async {
        let model = QueueModel()
        let fake = FakeAnalysis()
        await model.smartOrder(using: fake, arc: .steady)
        let only = item("solo")
        model.append([only])
        await model.smartOrder(using: fake, arc: .peakThenCool)
        XCTAssertEqual(model.items, [only])
    }

    // MARK: - Import validation

    private let validID: (String) -> Bool = { $0.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil }

    func testImportParserValidatesDedupesAndSanitizes() {
        let raw: [Any] = [
            ["videoID": "dQw4w9WgXcQ", "title": "  Never   Gonna\nGive You Up ", "artist": "Rick", "durationSeconds": 213,
             "artworkURL": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"],
            ["videoID": "dQw4w9WgXcQ", "title": "duplicate"],
            ["videoID": "bad id!", "title": "invalid id"],
            ["videoID": "../../etc/x", "title": "traversal"],
            ["videoID": 12345678901, "title": "wrong type"],
            "not a dictionary",
            ["title": "no id"],
            ["videoID": "abcdefghijk", "title": "", "artworkURL": "https://evil.example.com/x.png", "durationSeconds": -4],
            ["videoID": "ZZZZZZZZZZZ", "title": "ok", "artworkURL": "http://i.ytimg.com/insecure.jpg", "durationSeconds": 1e9]
        ]
        let items = QueueImportParser.youtubeItems(from: raw, isValidVideoID: validID)
        XCTAssertEqual(items.map(\.source), [.youtube(videoID: "dQw4w9WgXcQ"), .youtube(videoID: "abcdefghijk"),
                                              .youtube(videoID: "ZZZZZZZZZZZ")])
        XCTAssertEqual(items[0].title, "Never Gonna Give You Up")
        XCTAssertEqual(items[0].durationSeconds, 213)
        XCTAssertEqual(items[0].artworkURL, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        XCTAssertEqual(items[1].title, "YouTube Track")
        XCTAssertNil(items[1].artworkURL, "unknown artwork host is dropped")
        XCTAssertNil(items[1].durationSeconds, "negative duration is dropped")
        XCTAssertNil(items[2].artworkURL, "http is rejected")
        XCTAssertNil(items[2].durationSeconds, "absurd duration is dropped")
    }

    func testImportParserCapsAtFiveHundred() {
        var raw: [Any] = []
        for i in 0..<800 { raw.append(["videoID": String(format: "id%09d", i), "title": "T\(i)"]) }
        let items = QueueImportParser.youtubeItems(from: raw, isValidVideoID: validID)
        XCTAssertEqual(items.count, 500)
        XCTAssertEqual(items.first?.title, "T0")
        XCTAssertEqual(items.last?.title, "T499")
    }

    func testImportParserBoundsTextLength() {
        let long = String(repeating: "x", count: 5000)
        let items = QueueImportParser.youtubeItems(from: [["videoID": "abcdefghijk", "title": long, "artist": long]],
                                                   isValidVideoID: validID)
        XCTAssertEqual(items.first?.title.count, 200)
        XCTAssertEqual(items.first?.artist.count, 200)
    }

    func testArtworkHostAllowlist() {
        XCTAssertNotNil(QueueImportParser.safeArtworkURL("https://lh3.googleusercontent.com/abc=w60"))
        XCTAssertNotNil(QueueImportParser.safeArtworkURL("https://yt3.ggpht.com/a"))
        XCTAssertNil(QueueImportParser.safeArtworkURL("https://ytimg.com.evil.io/a.jpg"))
        XCTAssertNil(QueueImportParser.safeArtworkURL("https://evilytimg.com/a.jpg"))
        XCTAssertNil(QueueImportParser.safeArtworkURL("javascript:alert(1)"))
        XCTAssertNil(QueueImportParser.safeArtworkURL(nil))
    }

    // MARK: - Auto-added items (M5)

    func testAutoAddedItemsAreRememberedAndAppendLikeNormalOnes() {
        let (model, base) = makeModel(["a", "b"])
        let auto = [item("x"), item("y")]
        let added = model.appendAutoAdded(auto)
        XCTAssertEqual(added, auto)
        XCTAssertEqual(titles(model.items), ["a", "b", "x", "y"])
        XCTAssertTrue(model.isAutoAdded(auto[0].id))
        XCTAssertTrue(model.isAutoAdded(auto[1].id))
        XCTAssertFalse(model.isAutoAdded(base[0].id), "user-added items carry no tag")
        XCTAssertEqual(titles(model.upcoming), ["a", "b", "x", "y"])
    }

    func testAutoAddedIgnoresItemsAlreadyQueuedAndReportsOnlyWhatWasAdded() {
        let (model, base) = makeModel(["a"])
        let fresh = item("n")
        XCTAssertEqual(model.appendAutoAdded([base[0], fresh, fresh]).map(\.title), ["n"])
        XCTAssertFalse(model.isAutoAdded(base[0].id), "an item that was already there is not retagged")
        XCTAssertEqual(model.items.count, 2)
        XCTAssertTrue(model.appendAutoAdded([]).isEmpty)
    }

    func testAutoTagsFollowTheItemsOutOfTheQueue() {
        let model = QueueModel()
        let auto = [item("x"), item("y"), item("z")]
        model.appendAutoAdded(auto)
        model.remove(ids: [auto[0].id])
        XCTAssertFalse(model.isAutoAdded(auto[0].id))
        XCTAssertTrue(model.isAutoAdded(auto[1].id))
        model.markPlayed(auto[1].id)
        model.removePlayed()
        XCTAssertEqual(model.autoAddedIDs, [auto[2].id])
        model.clear()
        XCTAssertTrue(model.autoAddedIDs.isEmpty)
    }

    func testAutoAddedItemsPlayAndOrderLikeAnyOther() {
        let model = QueueModel()
        let user = item("u")
        let auto = item("a")
        model.append([user])
        model.appendAutoAdded([auto])
        XCTAssertEqual(model.nextItem(after: nil)?.title, "u")
        model.markPlayed(user.id)
        XCTAssertEqual(model.nextItem(after: user.id)?.title, "a")
        XCTAssertTrue(model.isAutoAdded(auto.id), "the tag survives being played (the row just dims)")
        XCTAssertTrue(model.isUpcoming(trackID: auto.trackID))
        model.setPinned(auto.id, true)
        XCTAssertEqual(model.items.last?.pinned, true)
    }

    #if os(Windows)
    func testAutoTagsAreNotPersisted() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = QueueModel(storageURL: url)
        let auto = item("auto")
        model.appendAutoAdded([auto])
        model.flush()
        let reloaded = QueueModel(storageURL: url)
        XCTAssertEqual(titles(reloaded.items), ["auto"], "the item itself persists")
        XCTAssertFalse(reloaded.isAutoAdded(auto.id), "the tag is in memory only")
        XCTAssertTrue(reloaded.autoAddedIDs.isEmpty)
    }
    #else
    func testAutoTagsAreNotPersisted() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = QueueModel(storageURL: url)
        let auto = item("auto")
        model.appendAutoAdded([auto])
        model.flush()
        let reloaded = QueueModel(storageURL: url)
        XCTAssertEqual(titles(reloaded.items), ["auto"], "the item itself persists")
        XCTAssertFalse(reloaded.isAutoAdded(auto.id), "the tag is in memory only")
        XCTAssertTrue(reloaded.autoAddedIDs.isEmpty)
    }
    #endif
}
