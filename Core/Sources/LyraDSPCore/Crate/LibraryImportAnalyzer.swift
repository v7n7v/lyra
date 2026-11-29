import Foundation
import LyraCore

// Overhaul ownership: E2 (wave 1). Analysis on import (crate plan §5, §10): BPM, key, energy and the waveform of
// added files, one file at a time, in the background, with a quiet progress line.
// FROZEN: `LibraryImportAnalyzer(analysis:waveforms:cache:)`, the `LibraryImportAnalyzing` conformance and
// `onRecordAnalyzed`.
//
// How it behaves:
//  - Low priority: one file at a time, nothing heavy on the main actor (the decode runs inside `AnalysisService`'s
//    one-at-a-time queue, the waveform in `WaveformAnalyzing`), and a short breather between files so the
//    library file's writes never starve the interface.
//  - Pauses while a deck loads (`pause()` / `resume()`, counted by the view model): no new file starts while
//    paused; the file in flight finishes.
//  - Cached: a file with a stored analysis is not decoded again and a file with a cached waveform is not analysed
//    again (the cache is the app's one `WaveformCaching`). `analyzeAgain(_:)` bypasses both and overwrites.
//  - Tags first: the titles, artists and genres of a whole batch are read quickly (no decoding) and reported through
//    `onTagsRead`, so a big import shows real names long before its analysis is done.
//  - Disk work stays off the main actor: the cache key, the cache lookup and the cache store all run detached.
//  - Never blocks a load, never retries a failure (a file that cannot be analysed counts as done).

@MainActor
public final class LibraryImportAnalyzer: LibraryImportAnalyzing {
    public private(set) var progress: ImportAnalysisProgress = .idle {
        didSet { if progress != oldValue { onProgress?(progress) } }
    }
    /// Called on the main actor for each analysed file with what was learned (E2 feeds the track index). The
    /// analysis is nil when the file could not be decoded; the waveform is nil until the waveform analyzer exists
    /// or when it failed.
    public var onRecordAnalyzed: ((URL, TrackAnalysis?, WaveformData?) -> Void)?
    /// Called on the main actor with the tags of a batch of files (before their analysis).
    public var onTagsRead: (([(url: URL, tags: LocalTrackTags)]) -> Void)?
    /// Called whenever `progress` changes.
    public var onProgress: ((ImportAnalysisProgress) -> Void)?

    public let analysis: AnalysisService
    public let waveforms: any WaveformAnalyzing
    public let cache: any WaveformCaching

    /// The most files waiting at once (a runaway import cannot grow the queue without limit).
    public static let maxPending = 50_000
    /// Files per tag-reading batch.
    static let tagBatch = 40

    private struct Job {
        var url: URL
        var force: Bool
    }

    private let cacheKey: @Sendable (URL) -> WaveformCacheKey?
    private let tagReader: @Sendable (URL) async -> LocalTrackTags
    private let breather: Duration

    private var jobs: [Job] = []
    private var head = 0
    private var queued: Set<String> = []
    private var knownTags: [String: LocalTrackTags] = [:]
    private var tagQueue: [URL] = []
    /// Files whose tags have not been read yet (an analysis waits for its file's tags, so titles are real).
    private var tagPending: Set<String> = []
    private var worker: Task<Void, Never>?
    private var tagWorker: Task<Void, Never>?
    /// Identifies the current workers, so a cancelled one that finishes late cannot clear its successor.
    private var workerToken = 0
    private var tagToken = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// `cacheKey`, `tagReader` and `breather` exist for tests; the app uses the defaults. The default tag reader is
    /// the analysis service's decoder (`AudioFileDecoding.readTrackTags`; on the Mac, `LocalTrackTagReader`).
    public init(analysis: AnalysisService, waveforms: any WaveformAnalyzing, cache: any WaveformCaching,
                cacheKey: @escaping @Sendable (URL) -> WaveformCacheKey? = { WaveformAnalyzer.cacheKey(for: $0) },
                tagReader: (@Sendable (URL) async -> LocalTrackTags)? = nil,
                breather: Duration = .milliseconds(120)) {
        self.analysis = analysis
        self.waveforms = waveforms
        self.cache = cache
        self.cacheKey = cacheKey
        let decoder = analysis.decoder
        self.tagReader = tagReader ?? { await decoder.readTrackTags(url: $0) }
        self.breather = breather
    }

    // MARK: LibraryImportAnalyzing

    /// Queues files (local, not already waiting). Safe to call with the same file twice.
    public func enqueue(_ urls: [URL]) {
        add(urls, force: false)
    }

    public func pause() { progress.isPaused = true }

    public func resume() { progress.isPaused = false }

    /// Stops everything and forgets the queue. The file being decoded finishes in the background; its result is
    /// dropped.
    public func cancelAll() {
        worker?.cancel()
        tagWorker?.cancel()
        worker = nil
        tagWorker = nil
        workerToken += 1
        tagToken += 1
        jobs = []
        head = 0
        queued = []
        knownTags = [:]
        tagQueue = []
        tagPending = []
        progress = ImportAnalysisProgress(done: 0, total: 0, currentTitle: nil, isPaused: progress.isPaused)
        releaseIdleWaiters()
    }

    // MARK: Additive

    /// "Analyse again": queues files whose cached analysis and waveform are ignored and replaced.
    public func analyzeAgain(_ urls: [URL]) {
        add(urls, force: true)
    }

    /// True while files are waiting or being analysed.
    public var isBusy: Bool { worker != nil || tagWorker != nil }

    /// Returns once the queue is empty (tests, and the app when it quits).
    public func waitUntilIdle() async {
        guard isBusy else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: Queue

    private func add(_ urls: [URL], force: Bool) {
        var fresh: [Job] = []
        for url in urls where url.isFileURL {
            let path = url.path
            guard lyraIsAbsolutePath(path), jobs.count - head + fresh.count < Self.maxPending else { continue }
            if queued.contains(path) {
                guard force else { continue }
                // A plain request that is still waiting becomes a forced one; one already being analysed gets a
                // forced job after it (what it is learning may be what the user wants replaced).
                if let i = jobs[head...].firstIndex(where: { $0.url.path == path }) {
                    jobs[i].force = true
                    continue
                }
            }
            queued.insert(path)
            fresh.append(Job(url: url, force: force))
        }
        guard !fresh.isEmpty else { return }
        // A finished batch starts a new count ("3 of 40") instead of growing the old one.
        if !progress.isRunning {
            progress = ImportAnalysisProgress(done: 0, total: 0, currentTitle: nil, isPaused: progress.isPaused)
        }
        jobs.append(contentsOf: fresh)
        progress = ImportAnalysisProgress(done: progress.done, total: progress.total + fresh.count,
                                          currentTitle: progress.currentTitle, isPaused: progress.isPaused)
        let needTags = fresh.filter { !$0.force }.map(\.url)
        tagQueue.append(contentsOf: needTags)
        tagPending.formUnion(needTags.map(\.path))
        startTagWorker()
        startWorker()
    }

    private func startWorker() {
        guard worker == nil else { return }
        workerToken += 1
        let token = workerToken
        worker = Task(priority: .utility) { [weak self] in
            await self?.runWorker(token: token)
        }
    }

    private func startTagWorker() {
        guard tagWorker == nil, !tagQueue.isEmpty else { return }
        tagToken += 1
        let token = tagToken
        tagWorker = Task(priority: .utility) { [weak self] in
            await self?.runTagWorker(token: token)
        }
    }

    // MARK: Workers

    private func runTagWorker(token: Int) async {
        defer {
            if tagToken == token {
                tagWorker = nil
                releaseIdleWaitersIfDone()
            }
        }
        let reader = tagReader
        while !Task.isCancelled, !tagQueue.isEmpty {
            while progress.isPaused, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            let batch = Array(tagQueue.prefix(Self.tagBatch))
            tagQueue.removeFirst(batch.count)
            let read = await Task.detached(priority: .utility) { () -> [(url: URL, tags: LocalTrackTags)] in
                var out: [(url: URL, tags: LocalTrackTags)] = []
                for url in batch {
                    if Task.isCancelled { break }
                    out.append((url, await reader(url)))
                }
                return out
            }.value
            if Task.isCancelled { return }
            for entry in read where queued.contains(entry.url.path) { knownTags[entry.url.path] = entry.tags }
            for url in batch { tagPending.remove(url.path) }
            onTagsRead?(read)
            await Task.yield()
        }
    }

    private func runWorker(token: Int) async {
        defer {
            if workerToken == token {
                worker = nil
                if head >= jobs.count {
                    jobs = []
                    head = 0
                    queued = []
                    knownTags = [:]
                    progress = ImportAnalysisProgress(done: progress.done, total: progress.total, currentTitle: nil,
                                                      isPaused: progress.isPaused)
                }
                releaseIdleWaitersIfDone()
            }
        }
        while !Task.isCancelled {
            while progress.isPaused, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, head < jobs.count else { break }
            let job = jobs[head]
            // The file's tags come first (a quick read): the analysis is stored under its real title.
            while tagPending.contains(job.url.path), tagWorker != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled, head < jobs.count, jobs[head].url == job.url else { continue }
            head += 1
            if head > 512, head * 2 > jobs.count {   // keep the dequeue O(1) without the array growing for ever
                jobs.removeFirst(head)
                head = 0
            }
            await process(job)
            if Task.isCancelled { return }
            queued.remove(job.url.path)
            knownTags[job.url.path] = nil
            progress = ImportAnalysisProgress(done: progress.done + 1, total: progress.total,
                                              currentTitle: progress.currentTitle, isPaused: progress.isPaused)
            if breather > .zero { try? await Task.sleep(for: breather) }
        }
    }

    /// One file: analysis (BPM, key, energy), then the waveform, then the report.
    private func process(_ job: Job) async {
        let url = job.url
        let path = url.path
        let parts = TrackRecordBuilder.filenameParts(path: path)
        var tags = knownTags[path]
        // A forced job skips the batch tag read; read the tags now (no decoding) so "Analyse again" never replaces
        // the stored title and artist with file-name guesses.
        if tags == nil, job.force { tags = await tagReader(url) }
        let title = tags?.title ?? parts.title
        let artist = tags?.artist ?? parts.artist
        progress = ImportAnalysisProgress(done: progress.done, total: progress.total,
                                          currentTitle: artist.isEmpty ? title : "\(artist) – \(title)",
                                          isPaused: progress.isPaused)

        let item = QueueItem(source: .local(path: path), title: title, artist: artist, durationSeconds: tags?.durationSeconds)
        let result: TrackAnalysis?
        if job.force {
            result = await analysis.analyzeAgain(item)
        } else if let cached = analysis.cachedAnalysis(for: item) {
            result = cached
        } else {
            result = await analysis.analyze(item)
        }
        if Task.isCancelled { return }

        // The waveform: the cache key and any cached copy are read off the main actor.
        let key = cacheKey
        let cache = self.cache
        let force = job.force
        let lookup = await Task.detached(priority: .utility) { () -> (WaveformCacheKey?, WaveformData?) in
            let k = key(url)
            return (k, force ? nil : k.flatMap { cache.waveform(for: $0) })
        }.value
        var waveform = lookup.1
        if waveform == nil, !Task.isCancelled {
            if let analyzed = try? await waveforms.analyze(fileURL: url, progress: { _ in }), !analyzed.isEmpty {
                waveform = analyzed
                if let k = lookup.0 {
                    // The cache writes to disk: never on the main actor (and before the report, so the next
                    // request for this file finds it).
                    await Task.detached(priority: .utility) { cache.store(analyzed, for: k) }.value
                }
            }
        }
        if Task.isCancelled { return }
        onRecordAnalyzed?(url, result, waveform)
    }

    // MARK: Idle

    private func releaseIdleWaitersIfDone() {
        if worker == nil, tagWorker == nil { releaseIdleWaiters() }
    }

    private func releaseIdleWaiters() {
        let waiting = idleWaiters
        idleWaiters = []
        for waiter in waiting { waiter.resume() }
    }
}
