#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
import LyraCore
@testable import LyraDSP

// E2: analysis on import. Real (tiny, synthesized) audio files go through the real `AnalysisService`; the waveform
// analyzer and cache are fakes, because the real ones are E3's and are not what is under test here.

private final class FakeWaveformCache: WaveformCaching, @unchecked Sendable {
    static var maximumBytes: Int64 { 1_000_000 }
    private let lock = NSLock()
    private var entries: [WaveformCacheKey: WaveformData] = [:]
    private(set) var storeCount = 0
    private(set) var storesOnMainThread = 0
    func waveform(for key: WaveformCacheKey) -> WaveformData? { lock.withLock { entries[key] } }
    func store(_ waveform: WaveformData, for key: WaveformCacheKey) {
        lock.withLock {
            entries[key] = waveform
            storeCount += 1
            if Thread.isMainThread { storesOnMainThread += 1 }
        }
    }
    func trim(toBytes bytes: Int64) {}
    var count: Int { lock.withLock { entries.count } }
}

/// Counts calls, can fail for chosen files, and can hold the first call until the test lets it go.
private final class FakeWaveformAnalyzer: WaveformAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var gateOpen = true
    var failingNames: Set<String> = []

    var callCount: Int { lock.withLock { calls.count } }
    var paths: [String] { lock.withLock { calls } }

    func holdNextCall() { lock.withLock { gateOpen = false } }
    func release() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            gateOpen = true
            defer { gate = nil }
            return gate
        }
        waiting?.resume()
    }

    func analyze(fileURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> WaveformData {
        lock.withLock { calls.append(fileURL.path) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                if gateOpen { return true }
                gate = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
        if failingNames.contains(fileURL.lastPathComponent) || !FileManager.default.fileExists(atPath: fileURL.path) {
            throw WaveformAnalysisError.unreadable
        }
        progress(1)
        return WaveformData(duration: 1, columns: (0..<150).map { _ in WaveformColumn(peak: 100, rms: 50) })
    }
}

@MainActor
final class LibraryImportAnalyzerTests: XCTestCase {
    private var cleanup: [URL] = []

    override func tearDown() async throws {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
        cleanup = []
    }

    // MARK: Helpers

    private func writeWAV(seconds: Double = 6, sampleRate: Double = 22_050, name: String? = nil) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-e2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        cleanup.append(directory)
        let url = directory.appendingPathComponent(name ?? "Artist - Song \(UUID().uuidString.prefix(4)).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(seconds * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for c in 0..<2 {
            let out = buffer.floatChannelData![c]
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let kick = exp(-(t.truncatingRemainder(dividingBy: 0.5)) * 18) * sin(2 * Double.pi * 60 * t)
                out[i] = Float(0.5 * kick + 0.1 * sin(2 * Double.pi * 220 * t))
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func makeService() -> (AnalysisService, CueStore) {
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-e2-cue-\(UUID().uuidString).json")
        cleanup.append(storeURL)
        let store = CueStore(storageURL: storeURL)
        return (AnalysisService(cueStore: store, liveEstimate: { _ in nil }, liveFrame: { _ in 0 }), store)
    }

    private struct Rig {
        var analyzer: LibraryImportAnalyzer
        var service: AnalysisService
        var store: CueStore
        var waveforms: FakeWaveformAnalyzer
        var cache: FakeWaveformCache
    }

    private func makeRig(tags: @escaping @Sendable (URL) async -> LocalTrackTags = { _ in LocalTrackTags() }) -> Rig {
        let (service, store) = makeService()
        let waveforms = FakeWaveformAnalyzer()
        let cache = FakeWaveformCache()
        let analyzer = LibraryImportAnalyzer(
            analysis: service, waveforms: waveforms, cache: cache,
            cacheKey: { url in
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
                return WaveformCacheKey(contentHash: String(UInt(bitPattern: url.path.hashValue), radix: 16), byteSize: Int64(size), modificationTime: 1)
            },
            tagReader: tags, breather: .zero)
        return Rig(analyzer: analyzer, service: service, store: store, waveforms: waveforms, cache: cache)
    }

    /// Waits (at most 30 s) until the analyzer has nothing left to do.
    private func settle(_ analyzer: LibraryImportAnalyzer, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(30)
        while analyzer.isBusy, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(analyzer.isBusy, "the analyzer did not finish", file: file, line: line)
    }

    private func pause(for milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    // MARK: Behaviour

    func testAnalysesEveryFileAndReportsEachWithItsWaveform() async throws {
        let rig = makeRig()
        let urls = try (0..<3).map { _ in try writeWAV() }
        var reported: [(URL, TrackAnalysis?, WaveformData?)] = []
        rig.analyzer.onRecordAnalyzed = { reported.append(($0, $1, $2)) }
        XCTAssertEqual(rig.analyzer.progress, .idle)

        rig.analyzer.enqueue(urls)
        XCTAssertEqual(rig.analyzer.progress.total, 3)
        XCTAssertTrue(rig.analyzer.progress.isRunning)
        await settle(rig.analyzer)

        XCTAssertEqual(reported.map(\.0), urls, "in the order they were added")
        XCTAssertTrue(reported.allSatisfy { $0.1 != nil && $0.1?.durationSeconds ?? 0 > 5 })
        XCTAssertTrue(reported.allSatisfy { $0.2 != nil })
        XCTAssertEqual(rig.analyzer.progress.done, 3)
        XCTAssertEqual(rig.analyzer.progress.total, 3)
        XCTAssertFalse(rig.analyzer.progress.isRunning)
        XCTAssertNil(rig.analyzer.progress.currentTitle, "nothing is being analysed any more")
        XCTAssertEqual(rig.service.decodeCount, 3)
        XCTAssertEqual(rig.cache.count, 3, "the waveforms went into the app's one cache")
        XCTAssertNotNil(rig.store.analysis(for: urls[0].path), "and the analyses into the library file")
    }

    func testAlreadyAnalysedFilesAreNotAnalysedAgain() async throws {
        let rig = makeRig()
        let urls = try (0..<2).map { _ in try writeWAV() }
        var reported = 0
        var waveformsSeen = 0
        rig.analyzer.onRecordAnalyzed = { _, analysis, waveform in
            reported += 1
            if analysis != nil, waveform != nil { waveformsSeen += 1 }
        }
        rig.analyzer.enqueue(urls)
        await settle(rig.analyzer)
        XCTAssertEqual(rig.service.decodeCount, 2)
        XCTAssertEqual(rig.waveforms.callCount, 2)

        rig.analyzer.enqueue(urls)
        await settle(rig.analyzer)
        XCTAssertEqual(rig.service.decodeCount, 2, "the stored analysis is used")
        XCTAssertEqual(rig.waveforms.callCount, 2, "the cached waveform is used")
        XCTAssertEqual(reported, 4)
        XCTAssertEqual(waveformsSeen, 4, "cached results are still reported, so the index learns them")
        XCTAssertEqual(rig.cache.storeCount, 2)
    }

    func testTheCacheIsWrittenOffTheMainThread() async throws {
        let rig = makeRig()
        let urls = try (0..<3).map { _ in try writeWAV() }
        rig.analyzer.enqueue(urls)
        await settle(rig.analyzer)
        XCTAssertEqual(rig.cache.storeCount, 3)
        XCTAssertEqual(rig.cache.storesOnMainThread, 0, "the cache writes to disk: never on the main thread")
    }

    func testAnalyseAgainBypassesBothCachesAndReplacesWhatIsStored() async throws {
        let rig = makeRig()
        let url = try writeWAV()
        rig.analyzer.enqueue([url])
        await settle(rig.analyzer)
        XCTAssertEqual(rig.service.decodeCount, 1)

        var results: [(TrackAnalysis?, WaveformData?)] = []
        rig.analyzer.onRecordAnalyzed = { results.append(($1, $2)) }
        rig.analyzer.analyzeAgain([url])
        await settle(rig.analyzer)
        XCTAssertEqual(rig.service.decodeCount, 2, "decoded again")
        XCTAssertEqual(rig.waveforms.callCount, 2, "analysed again")
        XCTAssertEqual(rig.cache.storeCount, 2, "and stored over the old one")
        XCTAssertEqual(results.count, 1)
        XCTAssertNotNil(results.first?.0)
        XCTAssertNotNil(results.first?.1)
    }

    func testAForcedRequestUpgradesAFileThatIsStillWaiting() async throws {
        let rig = makeRig()
        let url = try writeWAV()
        rig.analyzer.pause()
        rig.analyzer.enqueue([url])
        rig.analyzer.analyzeAgain([url])
        XCTAssertEqual(rig.analyzer.progress.total, 1, "one file, one job")
        rig.analyzer.resume()
        await settle(rig.analyzer)
        XCTAssertEqual(rig.analyzer.progress.done, 1)
    }

    func testAnalyseAgainAsksForAFileThatIsBeingAnalysedRightNow() async throws {
        let rig = makeRig()
        let url = try writeWAV()
        rig.waveforms.holdNextCall()
        rig.analyzer.enqueue([url])
        let deadline = Date().addingTimeInterval(20)
        while rig.waveforms.callCount == 0, Date() < deadline { await pause(for: 20) }
        rig.analyzer.analyzeAgain([url])            // the file is in flight: this must not be lost
        XCTAssertEqual(rig.analyzer.progress.total, 2)
        rig.waveforms.release()
        await settle(rig.analyzer)
        XCTAssertEqual(rig.analyzer.progress.done, 2)
        XCTAssertEqual(rig.service.decodeCount, 2)
        XCTAssertEqual(rig.waveforms.callCount, 2)
    }

    func testDuplicatesAndNonFileURLsAreIgnored() async throws {
        let rig = makeRig()
        let url = try writeWAV()
        rig.analyzer.pause()
        rig.analyzer.enqueue([url, url, URL(string: "https://example.com/a.mp3")!, url])
        XCTAssertEqual(rig.analyzer.progress.total, 1)
        rig.analyzer.resume()
        await settle(rig.analyzer)
        XCTAssertEqual(rig.analyzer.progress.done, 1)
    }

    func testAFinishedBatchStartsANewCount() async throws {
        let rig = makeRig()
        rig.analyzer.enqueue([try writeWAV(), try writeWAV()])
        await settle(rig.analyzer)
        XCTAssertEqual(rig.analyzer.progress.done, 2)
        rig.analyzer.enqueue([try writeWAV()])
        XCTAssertEqual(rig.analyzer.progress.done, 0)
        XCTAssertEqual(rig.analyzer.progress.total, 1, "\"1 of 1\", not \"3 of 3\"")
        await settle(rig.analyzer)
        XCTAssertEqual(rig.analyzer.progress.done, 1)
        // A batch added while another runs grows the running count.
        rig.analyzer.pause()
        rig.analyzer.enqueue([try writeWAV()])
        rig.analyzer.enqueue([try writeWAV(), try writeWAV()])
        XCTAssertEqual(rig.analyzer.progress.total, 3)
        rig.analyzer.cancelAll()
    }

    func testNothingStartsWhilePausedAndItContinuesOnResume() async throws {
        let rig = makeRig()
        let urls = try (0..<2).map { _ in try writeWAV() }
        var reported = 0
        rig.analyzer.onRecordAnalyzed = { _, _, _ in reported += 1 }
        rig.analyzer.pause()
        XCTAssertTrue(rig.analyzer.progress.isPaused)
        rig.analyzer.enqueue(urls)
        await pause(for: 500)
        XCTAssertEqual(reported, 0)
        XCTAssertEqual(rig.service.decodeCount, 0, "a deck is loading: nothing is decoded")
        XCTAssertEqual(rig.analyzer.progress.done, 0)
        XCTAssertTrue(rig.analyzer.progress.isPaused)

        rig.analyzer.resume()
        XCTAssertFalse(rig.analyzer.progress.isPaused)
        await settle(rig.analyzer)
        XCTAssertEqual(reported, 2)
    }

    func testAPauseDuringAFileLetsThatFileFinishAndHoldsTheRest() async throws {
        let rig = makeRig()
        let urls = try (0..<3).map { _ in try writeWAV() }
        var reported = 0
        rig.analyzer.onRecordAnalyzed = { _, _, _ in reported += 1 }
        rig.waveforms.holdNextCall()                 // the first file waits inside the waveform analyzer
        rig.analyzer.enqueue(urls)
        let deadline = Date().addingTimeInterval(20)
        while rig.waveforms.callCount == 0, Date() < deadline { await pause(for: 20) }
        XCTAssertEqual(rig.waveforms.callCount, 1)

        rig.analyzer.pause()                         // a deck starts loading
        rig.waveforms.release()
        await pause(for: 600)
        XCTAssertEqual(reported, 1, "the file in flight finished")
        XCTAssertEqual(rig.analyzer.progress.done, 1)
        XCTAssertEqual(rig.service.decodeCount, 1, "and the next one did not start")

        rig.analyzer.resume()
        await settle(rig.analyzer)
        XCTAssertEqual(reported, 3)
    }

    func testAFileThatCannotBeAnalysedCountsAsDoneAndNeverStopsTheRest() async throws {
        let rig = makeRig()
        let good = try writeWAV(name: "good.wav")
        let broken = try writeWAV(name: "broken.wav")
        let missing = good.deletingLastPathComponent().appendingPathComponent("gone.wav")
        rig.waveforms.failingNames = ["broken.wav"]
        var results: [String: (TrackAnalysis?, WaveformData?)] = [:]
        rig.analyzer.onRecordAnalyzed = { url, analysis, waveform in results[url.lastPathComponent] = (analysis, waveform) }
        rig.analyzer.enqueue([broken, missing, good])
        await settle(rig.analyzer)

        XCTAssertEqual(rig.analyzer.progress.done, 3)
        XCTAssertNotNil(results["broken.wav"]?.0, "its analysis worked")
        XCTAssertNil(results["broken.wav"]?.1, "its waveform did not")
        XCTAssertNil(results["gone.wav"]?.0)
        XCTAssertNil(results["gone.wav"]?.1)
        XCTAssertNotNil(results["good.wav"]?.0)
        XCTAssertNotNil(results["good.wav"]?.1)
        XCTAssertEqual(rig.cache.count, 1, "only the waveform that exists was cached")
        XCTAssertEqual(rig.service.decodeCount, 3, "each file is tried once; nothing is retried")
    }

    /// Integration (wave 1): E3's real `WaveformAnalyzer` behind the import. The import gets the analysis and the
    /// full-resolution waveform, and the waveform lands in the shared cache under the real content key, so a deck
    /// load of the same file (`WaveformLoading`, same `WaveformAnalyzer.cacheKey`) finds it instead of analysing again.
    func testTheRealWaveformAnalyzerFeedsTheImportAndTheSharedCache() async throws {
        let (service, _) = makeService()
        let cache = FakeWaveformCache()
        let analyzer = LibraryImportAnalyzer(analysis: service, waveforms: WaveformAnalyzer(), cache: cache,
                                             tagReader: { _ in LocalTrackTags() }, breather: .zero)
        var analysed = 0
        var columns = 0
        analyzer.onRecordAnalyzed = { _, analysis, waveform in
            if analysis != nil, let waveform {
                analysed += 1
                columns = waveform.levels.first?.columnCount ?? 0
            }
        }
        let url = try writeWAV()
        analyzer.enqueue([url])
        await settle(analyzer)
        XCTAssertEqual(analysed, 1)
        XCTAssertEqual(columns, 900, accuracy: 2, "6 s at 150 columns per second")
        let key = try XCTUnwrap(WaveformAnalyzer.cacheKey(for: url))
        XCTAssertNotNil(cache.waveform(for: key), "stored under the key the deck load reads")
        XCTAssertEqual(cache.storeCount, 1)
    }

    func testCancelAllForgetsTheQueueAndDropsLateResults() async throws {
        let rig = makeRig()
        var reported = 0
        rig.analyzer.onRecordAnalyzed = { _, _, _ in reported += 1 }
        rig.analyzer.pause()
        rig.analyzer.enqueue(try (0..<3).map { _ in try writeWAV() })
        XCTAssertEqual(rig.analyzer.progress.total, 3)
        rig.analyzer.cancelAll()
        XCTAssertEqual(rig.analyzer.progress.total, 0)
        XCTAssertEqual(rig.analyzer.progress.done, 0)
        XCTAssertFalse(rig.analyzer.isBusy)
        rig.analyzer.resume()
        await pause(for: 300)
        XCTAssertEqual(reported, 0)
        XCTAssertEqual(rig.service.decodeCount, 0)
        // It is usable again afterwards.
        rig.analyzer.enqueue([try writeWAV()])
        await settle(rig.analyzer)
        XCTAssertEqual(reported, 1)
    }

    func testWaitUntilIdleReturnsAfterTheLastFile() async throws {
        let rig = makeRig()
        rig.analyzer.enqueue(try (0..<2).map { _ in try writeWAV() })
        await rig.analyzer.waitUntilIdle()
        XCTAssertEqual(rig.analyzer.progress.done, 2)
        await rig.analyzer.waitUntilIdle()   // already idle: returns at once
    }

    func testTagsArriveForTheWholeBatchBeforeTheirAnalysisAndNameTheFile() async throws {
        let rig = makeRig(tags: { url in
            LocalTrackTags(title: "Tagged \(url.deletingPathExtension().lastPathComponent)", artist: "Tag Artist",
                           genre: "Jazz", durationSeconds: 6)
        })
        let urls = try (0..<3).map { _ in try writeWAV() }
        var tagBatches: [[URL]] = []
        var order: [String] = []
        rig.analyzer.onTagsRead = { batch in
            tagBatches.append(batch.map(\.url))
            order.append("tags")
            XCTAssertEqual(batch.first?.tags.genre, "Jazz")
        }
        rig.analyzer.onRecordAnalyzed = { _, _, _ in order.append("analysed") }
        var titles: [String] = []
        rig.analyzer.onProgress = { if let t = $0.currentTitle { titles.append(t) } }
        rig.analyzer.enqueue(urls)
        await settle(rig.analyzer)
        XCTAssertEqual(tagBatches.flatMap { $0 }, urls)
        XCTAssertEqual(order.first, "tags")
        XCTAssertEqual(order.filter { $0 == "analysed" }.count, 3)
        XCTAssertTrue(titles.contains { $0.hasPrefix("Tag Artist – Tagged ") }, "the progress line names the file from its tags: \(titles)")
        XCTAssertEqual(rig.store.memory(for: urls[0].path)?.title.hasPrefix("Tagged "), true, "the library file learns the real title")
    }

    func testProgressIsReportedAsItChangesAndTheTitleIsCapped() async throws {
        let long = String(repeating: "L", count: 400)
        let rig = makeRig(tags: { _ in LocalTrackTags(title: long, artist: long) })
        var snapshots: [ImportAnalysisProgress] = []
        rig.analyzer.onProgress = { snapshots.append($0) }
        rig.analyzer.enqueue([try writeWAV()])
        await settle(rig.analyzer)
        XCTAssertEqual(snapshots.first?.total, 1)
        XCTAssertEqual(snapshots.last?.done, 1)
        XCTAssertTrue(snapshots.allSatisfy { ($0.currentTitle?.count ?? 0) <= 120 })
        XCTAssertTrue(snapshots.allSatisfy { $0.done <= $0.total })
    }

    func testTheQueueHasACeiling() async throws {
        let rig = makeRig()
        rig.analyzer.pause()
        let urls = (0..<(LibraryImportAnalyzer.maxPending + 10)).map { URL(fileURLWithPath: "/nonexistent/\($0).mp3") }
        rig.analyzer.enqueue(urls)
        XCTAssertEqual(rig.analyzer.progress.total, LibraryImportAnalyzer.maxPending)
        rig.analyzer.cancelAll()
    }

    // MARK: The service's force path

    func testAnalysisServiceAnalyzeAgainDecodesAgainAndKeepsTheOldResultWhenTheFileIsGone() async throws {
        let (service, store) = makeService()
        let url = try writeWAV()
        let item = QueueItem(source: .local(path: url.path), title: "T", artist: "A")
        let first = await service.analyze(item)
        XCTAssertNotNil(first)
        _ = await service.analyze(item)
        XCTAssertEqual(service.decodeCount, 1)
        let again = await service.analyzeAgain(item)
        XCTAssertNotNil(again)
        XCTAssertEqual(service.decodeCount, 2)

        try FileManager.default.removeItem(at: url)
        let failed = await service.analyzeAgain(item)
        XCTAssertNil(failed, "a file that cannot be read gives nothing back")
        XCTAssertNotNil(store.analysis(for: url.path), "but what was stored stays")
        XCTAssertNotNil(service.cachedAnalysis(for: item))

        let stream = QueueItem(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "S", artist: "")
        let streamAgain = await service.analyzeAgain(stream)
        XCTAssertNil(streamAgain, "streams are never decoded")
    }
}
