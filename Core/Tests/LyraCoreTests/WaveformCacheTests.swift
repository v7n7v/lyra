import Synchronization
import XCTest
import LyraCore

final class WaveformCacheTests: XCTestCase {
    private func makeDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wfcache-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func waveform(columns: Int = 1500, seed: UInt8 = 1) -> WaveformData {
        let cols = (0..<columns).map { i -> WaveformColumn in
            let v = UInt8(truncatingIfNeeded: (i * 7 + Int(seed)) % 255) + 1
            return WaveformColumn(lowPeak: v, lowRMS: v / 2, midPeak: seed, midRMS: seed / 2, highPeak: 3, highRMS: 1, peak: v, rms: v / 2)
        }
        return WaveformData(duration: Double(columns) / 150, columns: cols)
    }

    private func key(_ n: Int, mtime: Double = 1_700_000_000, size: Int64 = 4_000_000) -> WaveformCacheKey {
        WaveformCacheKey(contentHash: String(format: "%064x", n), byteSize: size, modificationTime: mtime)
    }

    private func setLastUsed(_ date: Date, of file: String, in dir: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: dir.appendingPathComponent(file).path)
    }

    // MARK: Round trip

    func testStoreThenReadRoundTripsThroughTheDisk() throws {
        let dir = makeDirectory()
        let wf = waveform()
        let cache = WaveformDiskCache(directory: dir)
        XCTAssertNil(cache.waveform(for: key(1)))
        cache.store(wf, for: key(1))
        XCTAssertEqual(cache.waveform(for: key(1)), wf)
        XCTAssertEqual(cache.cachedFileNames(), [key(1).fileName])

        // A new instance (a new launch) reads the file, mips included.
        let reopened = WaveformDiskCache(directory: dir)
        let back = try XCTUnwrap(reopened.waveform(for: key(1)))
        XCTAssertEqual(back, wf)
        XCTAssertEqual(back.levels.count, wf.levels.count)
    }

    func testTheFolderIsCreatedOnFirstStoreOnly() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        XCTAssertNil(cache.waveform(for: key(1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "reading never creates the folder")
        cache.store(waveform(), for: key(1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }

    func testAnEmptyWaveformIsNotStored() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        cache.store(.empty, for: key(1))
        XCTAssertTrue(cache.cachedFileNames().isEmpty)
        XCTAssertNil(cache.waveform(for: key(1)))
    }

    func testAnyChangeOfTheKeyMisses() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        cache.store(waveform(), for: key(1))
        let fresh = WaveformDiskCache(directory: dir)
        XCTAssertNotNil(fresh.waveform(for: key(1)))
        XCTAssertNil(fresh.waveform(for: key(2)), "other content")
        XCTAssertNil(fresh.waveform(for: key(1, mtime: 1_700_000_001)), "touched file")
        XCTAssertNil(fresh.waveform(for: key(1, size: 4_000_001)), "other size")
        XCTAssertNil(fresh.waveform(for: WaveformCacheKey(contentHash: key(1).contentHash, byteSize: 4_000_000,
                                                          modificationTime: 1_700_000_000, formatVersion: 0)), "other format")
    }

    func testFileNamesAreSafeAndCarryTheFormatVersion() {
        let nasty = WaveformCacheKey(contentHash: "../../etc/PASSWD ABCdef0123", byteSize: -5, modificationTime: .nan)
        XCTAssertFalse(nasty.fileName.contains("/"))
        XCTAssertFalse(nasty.fileName.contains(".."))
        XCTAssertTrue(nasty.fileName.hasSuffix("-v\(WaveformData.formatVersion).lywf"))
        XCTAssertEqual(nasty.byteSize, 0)
        XCTAssertEqual(nasty.modificationTime, 0)
        XCTAssertTrue(nasty.contentHash.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertEqual(WaveformCacheKey(contentHash: String(repeating: "a", count: 200), byteSize: 1, modificationTime: 1).contentHash.count, 64)
    }

    func testACorruptFileIsAMissAndIsDeleted() throws {
        let dir = makeDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(key(1).fileName)
        try Data("not a waveform".utf8).write(to: url)
        let cache = WaveformDiskCache(directory: dir)
        XCTAssertNil(cache.waveform(for: key(1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        // A truncated file too.
        let good = waveform().serialized()
        try good.prefix(good.count - 9).write(to: url)
        XCTAssertNil(WaveformDiskCache(directory: dir).waveform(for: key(1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testRemoveForgetsOneFile() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        cache.store(waveform(), for: key(1))
        cache.store(waveform(seed: 2), for: key(2))
        cache.remove(for: key(1))
        XCTAssertNil(cache.waveform(for: key(1)))
        XCTAssertNil(WaveformDiskCache(directory: dir).waveform(for: key(1)))
        XCTAssertNotNil(WaveformDiskCache(directory: dir).waveform(for: key(2)))
    }

    func testNoTemporaryFilesAreLeftBehind() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        for n in 0..<5 { cache.store(waveform(seed: UInt8(n)), for: key(n)) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(names.count, 5)
        XCTAssertTrue(names.allSatisfy { $0.hasSuffix(".lywf") })
    }

    // MARK: Least-recently-used trim

    func testTrimDeletesTheLeastRecentlyUsedFirst() throws {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        let wf = waveform()
        let size = Int64(wf.serialized().count)
        let now = Date()
        for n in 0..<4 { cache.store(wf, for: key(n)) }
        // Oldest to newest: 0, 1, 2, 3.
        for n in 0..<4 { try setLastUsed(now.addingTimeInterval(Double(n - 10) * 60), of: key(n).fileName, in: dir) }
        // Reading entry 0 in a new session makes it the most recently used.
        let session = WaveformDiskCache(directory: dir)
        XCTAssertNotNil(session.waveform(for: key(0)))
        XCTAssertEqual(session.totalBytes(), 4 * size)

        session.trim(toBytes: 2 * size + 10)
        XCTAssertEqual(session.cachedFileNames(), [key(0).fileName, key(3).fileName].sorted())
        XCTAssertLessThanOrEqual(session.totalBytes(), 2 * size + 10)
        let fresh = WaveformDiskCache(directory: dir)
        XCTAssertNotNil(fresh.waveform(for: key(0)))
        XCTAssertNil(fresh.waveform(for: key(1)))
        XCTAssertNil(fresh.waveform(for: key(2)))
        XCTAssertNotNil(fresh.waveform(for: key(3)))
    }

    func testTrimToZeroEmptiesTheCache() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        for n in 0..<3 { cache.store(waveform(seed: UInt8(n)), for: key(n)) }
        cache.trim(toBytes: 0)
        XCTAssertTrue(cache.cachedFileNames().isEmpty)
        XCTAssertNil(cache.waveform(for: key(0)))
        XCTAssertEqual(cache.totalBytes(), 0)
    }

    func testStoringPastTheLimitTrimsAutomatically() throws {
        let dir = makeDirectory()
        let wf = waveform()
        let size = Int64(wf.serialized().count)
        let cache = WaveformDiskCache(directory: dir, limitBytes: 3 * size + 100)
        let base = Date().addingTimeInterval(-3600)
        for n in 0..<3 {
            cache.store(wf, for: key(n))
            try setLastUsed(base.addingTimeInterval(Double(n) * 60), of: key(n).fileName, in: dir)
        }
        XCTAssertEqual(cache.cachedFileNames().count, 3)
        cache.store(wf, for: key(3))              // 4 files do not fit: entry 0 (least recently used) goes
        let names = cache.cachedFileNames()
        XCTAssertEqual(names.count, 3)
        XCTAssertFalse(names.contains(key(0).fileName))
        XCTAssertTrue(names.contains(key(3).fileName), "the entry just stored is the most recently used")
        XCTAssertLessThanOrEqual(cache.totalBytes(), 3 * size + 100)
    }

    func testAFileLargerThanTheWholeLimitDoesNotBreakTheCache() {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir, limitBytes: 100)
        cache.store(waveform(), for: key(1))
        XCTAssertLessThanOrEqual(cache.totalBytes(), 100)
        // Still usable afterwards, and the decoded copy in memory still serves the session.
        XCTAssertNotNil(cache.waveform(for: key(1)))
    }

    func testOldFormatVersionsAreTrimmedFirstWhateverTheirAge() throws {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir)
        let wf = waveform()
        let size = Int64(wf.serialized().count)
        cache.store(wf, for: key(1))
        try setLastUsed(Date().addingTimeInterval(-86_400), of: key(1).fileName, in: dir)
        let stale = "0000-1-1-v0.lywf"
        try wf.serialized().write(to: dir.appendingPathComponent(stale))      // newest file, but an old format
        cache.trim(toBytes: size + 10)
        XCTAssertEqual(cache.cachedFileNames(), [key(1).fileName])
    }

    func testTheDefaultCapIs500MB() {
        XCTAssertEqual(WaveformDiskCache.maximumBytes, 500 * 1024 * 1024)
        XCTAssertEqual(WaveformDiskCache(directory: makeDirectory()).limitBytes, 500 * 1024 * 1024)
        XCTAssertTrue(WaveformDiskCache.defaultDirectory.path.hasSuffix("Lyra/Waveforms"))
    }

    func testConcurrentUseKeepsTheFilesIntact() {
        let dir = makeDirectory()
        let wf = waveform()
        let size = Int64(wf.serialized().count)
        let cache = WaveformDiskCache(directory: dir, limitBytes: 6 * size)
        let wrongSizes = Atomic<Int>(0)
        let columns = wf.columnCount
        let keys = (0..<12).map { key($0) }
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            let k = keys[i % 12]
            cache.store(wf, for: k)
            if let back = cache.waveform(for: k), back.columnCount != columns { _ = wrongSizes.add(1, ordering: .relaxed) }
            if i % 9 == 0 { cache.trim(toBytes: 4 * size) }
        }
        XCTAssertEqual(wrongSizes.load(ordering: .relaxed), 0)
        for name in cache.cachedFileNames() {
            let data = try? Data(contentsOf: dir.appendingPathComponent(name))
            XCTAssertNotNil(data.flatMap { WaveformData(serialized: $0) }, "\(name) must be whole")
        }
    }

    // MARK: Content fingerprint

    func testSHA256KnownAnswers() {
        XCTAssertEqual(SHA256Hasher.hex(of: ""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256Hasher.hex(of: "abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256Hasher.hex(of: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // One million "a": exercises many blocks and the incremental path with an odd chunk size.
        var hasher = SHA256Hasher()
        let chunk = [UInt8](repeating: 0x61, count: 997)
        var remaining = 1_000_000
        while remaining > 0 {
            let n = min(remaining, chunk.count)
            hasher.update(Array(chunk.prefix(n)))
            remaining -= n
        }
        XCTAssertEqual(hasher.finalizeHex(), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testFingerprintSamplesHeadMiddleAndTailOfALargeFile() throws {
        let dir = makeDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = 3 * WaveformContentHash.sampleBytes + 100_000
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size { bytes[i] = UInt8((i &* 31) & 0xff) }
        let url = dir.appendingPathComponent("big.bin")
        try Data(bytes).write(to: url)
        let base = try XCTUnwrap(WaveformContentHash.fingerprint(of: url))
        XCTAssertEqual(base.count, 64)
        XCTAssertEqual(WaveformContentHash.fingerprint(of: url), base, "stable")

        func fingerprint(changing index: Int) throws -> String {
            var copy = bytes
            copy[index] ^= 0xff
            try Data(copy).write(to: url)
            return try XCTUnwrap(WaveformContentHash.fingerprint(of: url))
        }
        XCTAssertNotEqual(try fingerprint(changing: 10), base, "head")
        XCTAssertNotEqual(try fingerprint(changing: size / 2), base, "middle")
        XCTAssertNotEqual(try fingerprint(changing: size - 10), base, "tail")
        XCTAssertEqual(try fingerprint(changing: WaveformContentHash.sampleBytes + 50), base,
                       "bytes between the samples are not read (size and mtime guard those)")
    }

    func testSmallFilesAreHashedWhole() throws {
        let dir = makeDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("small.bin")
        try Data([1, 2, 3, 4]).write(to: url)
        let a = try XCTUnwrap(WaveformContentHash.fingerprint(of: url))
        try Data([1, 2, 3, 5]).write(to: url)
        XCTAssertNotEqual(WaveformContentHash.fingerprint(of: url), a)
        try Data().write(to: url)
        XCTAssertNotNil(WaveformContentHash.fingerprint(of: url))
        XCTAssertNil(WaveformContentHash.fingerprint(of: dir.appendingPathComponent("missing.bin")))
    }
}
