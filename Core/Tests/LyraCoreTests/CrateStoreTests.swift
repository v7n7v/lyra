import XCTest
@testable import LyraCore

/// E2: the crates (playlists) store: references only, JSON in a folder the test owns, atomic and tolerant.
@MainActor
final class CrateStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-crates-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("crates.json") }

    private func ref(_ path: String, title: String? = nil, artist: String = "") -> CrateTrackRef {
        CrateTrackRef(source: .local(path: path), title: title ?? path, artist: artist, durationSeconds: 200)
    }

    private func titles(_ store: CrateStore, _ crate: Crate) -> [String] {
        store.crate(withID: crate.id)?.tracks.map(\.title) ?? []
    }

    // MARK: Editing

    func testCreateRenameDeleteAndNameRules() {
        let store = CrateStore(storageURL: nil)
        let a = store.create(name: "  Warm-up  ")
        XCTAssertEqual(a.name, "Warm-up")
        XCTAssertEqual(store.create(name: "   ").name, "Untitled crate")
        XCTAssertEqual(store.create(name: String(repeating: "x", count: 500)).name.count, Crate.maxNameLength)
        store.rename(a.id, to: "Peak time")
        XCTAssertEqual(store.crate(withID: a.id)?.name, "Peak time")
        store.rename(UUID(), to: "nobody")                 // unknown crate: nothing happens
        XCTAssertEqual(store.crates.count, 3)
        store.delete(a.id)
        XCTAssertEqual(store.crates.count, 2)
        XCTAssertNil(store.crate(withID: a.id))
    }

    func testAddSkipsDuplicatesKeepsOrderAndHonoursTheIndex() {
        let store = CrateStore()
        let crate = store.create(name: "C")
        store.add([ref("/1"), ref("/2"), ref("/3"), ref("/2", title: "dup")], to: crate.id, at: nil)
        XCTAssertEqual(titles(store, crate), ["/1", "/2", "/3"])
        store.add([ref("/4"), ref("/1", title: "dup")], to: crate.id, at: 1)
        XCTAssertEqual(titles(store, crate), ["/1", "/4", "/2", "/3"])
        store.add([ref("/5")], to: crate.id, at: -9)
        store.add([ref("/6")], to: crate.id, at: 999)
        XCTAssertEqual(titles(store, crate), ["/5", "/1", "/4", "/2", "/3", "/6"])
        store.add([ref("/7")], to: UUID(), at: nil)        // unknown crate
        XCTAssertEqual(store.crates.count, 1)
    }

    func testAddRefusesSourcesThatCouldNeverPlay() {
        let store = CrateStore()
        let crate = store.create(name: "C")
        store.add([CrateTrackRef(source: .local(path: "relative.mp3"), title: "a", artist: ""),
                   CrateTrackRef(source: .local(path: "/ok.mp3"), title: "b", artist: ""),
                   CrateTrackRef(source: .youtube(videoID: "short"), title: "c", artist: ""),
                   CrateTrackRef(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "d", artist: ""),
                   CrateTrackRef(source: .stream(service: .spotify, trackID: "nope"), title: "e", artist: ""),
                   CrateTrackRef(source: .stream(service: .youtubeMusic, trackID: "dQw4w9WgXcQ"), title: "f", artist: "")],
                  to: crate.id, at: nil)
        XCTAssertEqual(titles(store, crate), ["b", "d"], "never .stream(.youtubeMusic, …): YouTube has its own case")
    }

    func testTheTrackCapIsRespected() {
        let store = CrateStore()
        let crate = store.create(name: "Big")
        store.add((0..<(Crate.maxTracks + 50)).map { ref("/\($0)") }, to: crate.id, at: nil)
        XCTAssertEqual(store.crate(withID: crate.id)?.tracks.count, Crate.maxTracks)
        store.add([ref("/extra")], to: crate.id, at: nil)
        XCTAssertEqual(store.crate(withID: crate.id)?.tracks.count, Crate.maxTracks)
    }

    func testRemoveByReferenceAndBySong() {
        let store = CrateStore()
        let crate = store.create(name: "C")
        let refs = ["/1", "/2", "/3", "/4"].map { ref($0) }
        store.add(refs, to: crate.id, at: nil)
        store.remove([refs[1].id], from: crate.id)
        XCTAssertEqual(titles(store, crate), ["/1", "/3", "/4"])
        store.remove(sources: [.local(path: "/4"), .local(path: "/missing")], from: crate.id)
        XCTAssertEqual(titles(store, crate), ["/1", "/3"])
        store.remove([UUID()], from: crate.id)
        XCTAssertEqual(titles(store, crate), ["/1", "/3"])
        XCTAssertEqual(store.crates(containing: .local(path: "/3")).map(\.id), [crate.id])
        XCTAssertTrue(store.crates(containing: .local(path: "/4")).isEmpty)
    }

    func testReorderingFollowsOnMoveSemantics() {
        let store = CrateStore()
        let crate = store.create(name: "C")
        store.add(["/a", "/b", "/c", "/d", "/e"].map { ref($0) }, to: crate.id, at: nil)
        store.move(in: crate.id, fromOffsets: IndexSet(integer: 4), toOffset: 0)            // last to the front
        XCTAssertEqual(titles(store, crate), ["/e", "/a", "/b", "/c", "/d"])
        store.move(in: crate.id, fromOffsets: IndexSet(integer: 0), toOffset: 3)            // front to before index 3
        XCTAssertEqual(titles(store, crate), ["/a", "/b", "/e", "/c", "/d"])
        store.move(in: crate.id, fromOffsets: IndexSet([0, 1]), toOffset: 5)                // two to the end
        XCTAssertEqual(titles(store, crate), ["/e", "/c", "/d", "/a", "/b"])
        store.move(in: crate.id, fromOffsets: IndexSet([1, 3]), toOffset: 0)                // two non-adjacent to the front
        XCTAssertEqual(titles(store, crate), ["/c", "/a", "/e", "/d", "/b"])
        store.move(in: crate.id, fromOffsets: IndexSet(integer: 99), toOffset: 0)           // out of range: nothing
        store.move(in: crate.id, fromOffsets: IndexSet(integer: 2), toOffset: 999)
        XCTAssertEqual(titles(store, crate), ["/c", "/a", "/d", "/b", "/e"])
        XCTAssertEqual(Set(titles(store, crate)).count, 5, "a move never loses or repeats a song")
    }

    func testTheCrateCountIsCapped() {
        let store = CrateStore()
        for i in 0..<CrateStore.maxCrates { store.create(name: "c\(i)") }
        XCTAssertFalse(store.canCreate)
        let extra = store.create(name: "one too many")
        XCTAssertEqual(extra.name, "one too many")
        XCTAssertEqual(store.crates.count, CrateStore.maxCrates, "returned, not kept")
    }

    // MARK: Persistence

    func testNilStorageURLNeverTouchesTheDisk() {
        let store = CrateStore(storageURL: nil)
        let crate = store.create(name: "Memory only")
        store.add([ref("/1")], to: crate.id, at: nil)
        store.flush()
        XCTAssertNil(store.storageURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        // A second memory-only store starts empty: nothing was written anywhere it could read.
        XCTAssertTrue(CrateStore().crates.isEmpty)
    }

    func testFlushWritesAtOnceAndANewStoreReadsItBack() async throws {
        let store = CrateStore(storageURL: fileURL)
        let crate = store.create(name: "Ethiopian")
        store.add([ref("/Music/a.mp3", title: "Tizita", artist: "Aster"), ref("/Music/b.mp3")], to: crate.id, at: nil)
        store.add([CrateTrackRef(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Never", artist: "Rick",
                                 durationSeconds: 213, artworkURL: "https://i.ytimg.com/vi/x/hq.jpg")], to: crate.id, at: nil)
        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let reread = CrateStore(storageURL: fileURL)
        XCTAssertEqual(reread.crates.count, 1)
        XCTAssertEqual(reread.crates[0].id, crate.id)
        XCTAssertEqual(reread.crates[0].name, "Ethiopian")
        XCTAssertEqual(reread.crates[0].tracks.map(\.title), ["Tizita", "/Music/b.mp3", "Never"])
        XCTAssertEqual(reread.crates[0].tracks.map(\.id), store.crates[0].tracks.map(\.id), "reference IDs survive")
        XCTAssertEqual(reread.crates[0].tracks[2].artworkURL, "https://i.ytimg.com/vi/x/hq.jpg")
        XCTAssertEqual(reread.crates[0].tracks[2].source, .youtube(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(reread.crates[0].createdAt.timeIntervalSince1970, crate.createdAt.timeIntervalSince1970, accuracy: 1)

        // JSON that a person (or another tool) can read: no audio, just references.
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("\"version\""))
        XCTAssertTrue(text.contains("Tizita"))
    }

    func testChangesAreWrittenSoonWithoutAFlush() async throws {
        let store = CrateStore(storageURL: fileURL)
        let crate = store.create(name: "Auto")
        store.add([ref("/1")], to: crate.id, at: nil)
        store.rename(crate.id, to: "Auto saved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "the write is debounced, not per edit")
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: fileURL.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(CrateStore(storageURL: fileURL).crates.first?.name, "Auto saved", "one write carries the last state")
    }

    func testFlushCancelsThePendingWriteAndLeavesNoTemporaryFiles() async throws {
        let store = CrateStore(storageURL: fileURL)
        store.create(name: "One")
        store.flush()
        store.flush()   // nothing pending: harmless
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, ["crates.json"])
    }

    func testMissingFileStartsEmptyAndTheFolderIsCreatedOnFirstWrite() {
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let store = CrateStore(storageURL: fileURL)
        XCTAssertTrue(store.crates.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "reading creates nothing")
        store.create(name: "x")
        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testACorruptFileIsKeptAsABackupAndNeverSilentlyReplaced() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("this is not json {".utf8).write(to: fileURL)
        let store = CrateStore(storageURL: fileURL)
        XCTAssertTrue(store.crates.isEmpty)
        let backup = fileURL.appendingPathExtension("bak")
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "this is not json {")
        store.create(name: "Fresh start")
        store.flush()
        XCTAssertEqual(CrateStore(storageURL: fileURL).crates.map(\.name), ["Fresh start"])
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "this is not json {", "the old content is still there")
    }

    func testLoadingIsTolerantOfBadCratesBadSongsAndHandEdits() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let good = UUID().uuidString, other = UUID().uuidString
        let json = """
        {"version": 7, "future": true, "crates": [
          {"id": "\(good)", "name": "  Edited by hand  ", "createdAt": "2026-11-01T10:00:00Z", "tracks": [
            {"id": "\(UUID().uuidString)", "source": {"local": {"path": "/ok.mp3"}}, "title": "OK", "artist": "A"},
            {"id": "\(UUID().uuidString)", "source": {"local": {"path": "relative.mp3"}}, "title": "Relative", "artist": ""},
            {"id": "\(UUID().uuidString)", "source": {"youtube": {"videoID": "nope"}}, "title": "Bad id", "artist": ""},
            {"id": "not-a-uuid", "title": "Broken"},
            {"id": "\(UUID().uuidString)", "source": {"local": {"path": "/ok.mp3"}}, "title": "Repeat", "artist": ""},
            {"id": "\(UUID().uuidString)", "source": {"local": {"path": "/dur.mp3"}}, "title": "\(String(repeating: "t", count: 900))", "artist": "", "durationSeconds": -5}
          ]},
          {"name": "no id at all", "tracks": []},
          {"id": "\(good)", "name": "duplicate id", "tracks": []},
          {"id": "\(other)", "tracks": "wrong type"},
          42
        ]}
        """
        try Data(json.utf8).write(to: fileURL)
        let store = CrateStore(storageURL: fileURL)
        XCTAssertEqual(store.crates.map(\.name), ["Edited by hand", "Untitled crate"])
        XCTAssertEqual(store.crates[0].tracks.map(\.title).prefix(1), ["OK"])
        XCTAssertEqual(store.crates[0].tracks.count, 2, "the relative path, the bad ID, the broken row and the repeat are gone")
        XCTAssertEqual(store.crates[0].tracks[1].title.count, TrackRecord.maxTextLength, "text is capped on load")
        XCTAssertNil(store.crates[0].tracks[1].durationSeconds)
        XCTAssertEqual(store.crates[0].createdAt, ISO8601DateFormatter().date(from: "2026-11-01T10:00:00Z"))
        XCTAssertEqual(store.crates[1].tracks.count, 0)
    }

    func testAnOversizeFileIsIgnoredButSurvivesAWrite() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filler = Data(repeating: 0x20, count: CrateStore.maxFileBytes + 1)
        try filler.write(to: fileURL)
        let store = CrateStore(storageURL: fileURL)
        XCTAssertTrue(store.crates.isEmpty)
        XCTAssertFalse(store.writesSuspended, "the copy worked, so writing is fine")
        store.create(name: "New")
        store.flush()
        let backup = fileURL.appendingPathExtension("bak")
        XCTAssertEqual(try Data(contentsOf: backup), filler, "the original bytes are kept")
        XCTAssertEqual(CrateStore(storageURL: fileURL).crates.map(\.name), ["New"])
    }

    func testAFileThatCannotBeReadIsNeverWrittenOver() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = Data(#"{"version": 1, "crates": [{"id": "\#(UUID())", "name": "Mine", "tracks": []}]}"#.utf8)
        try original.write(to: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path) }
        guard (try? Data(contentsOf: fileURL)) == nil else { throw XCTSkip("this process can read a 000 file (running as root)") }

        let store = CrateStore(storageURL: fileURL)
        XCTAssertTrue(store.crates.isEmpty)
        XCTAssertTrue(store.writesSuspended, "no copy could be made, so nothing may be written")
        store.create(name: "New")
        store.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        XCTAssertEqual(try Data(contentsOf: fileURL), original, "the user's file is untouched")
    }

    func testAnUndecodableFileIsBackedUpBeforeTheFirstWrite() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let junk = Data("not json at all".utf8)
        try junk.write(to: fileURL)
        let store = CrateStore(storageURL: fileURL)
        store.create(name: "New")
        store.flush()
        XCTAssertEqual(try Data(contentsOf: fileURL.appendingPathExtension("bak")), junk)
    }

    func testASaveThatWouldExceedTheReadCapIsSkippedAndTheFileStaysReadable() async throws {
        let store = CrateStore(storageURL: fileURL)
        store.create(name: "Small")
        store.flush()
        let before = try Data(contentsOf: fileURL)
        XCTAssertFalse(store.isOverSizeLimit)
        // Long paths at the per-crate cap: far more than 32 MB once a few hundred crates hold them.
        let longName = String(repeating: "p", count: 3_000)
        var refs: [CrateTrackRef] = []
        for i in 0..<Crate.maxTracks { refs.append(CrateTrackRef(source: .local(path: "/\(longName)\(i)"), title: "t", artist: "a")) }
        var created = 0
        while !store.isOverSizeLimit, created < CrateStore.maxCrates {
            let crate = store.create(name: "c\(created)")
            store.add(refs, to: crate.id, at: nil)
            created += 1
            store.flush()
        }
        store.flush()
        XCTAssertTrue(store.isOverSizeLimit, "the cap was reached")
        let after = try Data(contentsOf: fileURL)
        XCTAssertLessThanOrEqual(after.count, CrateStore.maxFileBytes, "never larger than a launch will read")
        XCTAssertNotNil(CrateStore.decodeTolerantly(after))
        XCTAssertNotEqual(after, before, "earlier saves did go through")
    }

    func testTheCrateCapAppliesToFilesToo() async throws {
        let crates = (0..<(CrateStore.maxCrates + 20)).map { Crate(name: "c\($0)") }
        let data = try XCTUnwrap(CrateStore.encode(crates))
        XCTAssertEqual(CrateStore.decodeTolerantly(data)?.count, CrateStore.maxCrates)
        XCTAssertNil(CrateStore.decodeTolerantly(Data("[]".utf8)), "not a crates file")
        XCTAssertEqual(CrateStore.decodeTolerantly(Data(#"{"crates": []}"#.utf8))?.count, 0)
    }
}
