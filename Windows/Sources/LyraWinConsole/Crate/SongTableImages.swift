import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyraCore
import LyraWinUI

// Mac: Views/Crate/Table/SongTableImages.swift. The two kinds of picture a song row needs, both made off the main thread
// and cached as GPU bitmaps, so scrolling only blits:
//   - the mini waveform (150 x 24 dp, the overview read of the song's stored full-resolution waveform, RGB like the lanes);
//   - the artwork thumbnail (https pictures only, size-capped, fetched without cookies).
// A request that nobody waits for any more (the row scrolled away) is withdrawn; the newest request runs first.

/// The pending mini-waveform requests, newest first, capped (the Mac's `MiniWaveformRequests`).
final class MiniWaveformRequests: @unchecked Sendable {
    struct Job: Sendable {
        let record: TrackRecord
        let style: WaveformStyle
    }

    static let capacity = 64

    private let lock = NSLock()
    private var queue = NewestFirstWorkQueue<String>(capacity: MiniWaveformRequests.capacity)
    private var jobs: [String: Job] = [:]

    /// Queues a job; returns the ids that fell off the bounded queue.
    func push(_ id: String, _ job: Job) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let dropped = queue.push(id)
        jobs[id] = job
        for old in dropped { jobs[old] = nil }
        return dropped
    }

    func cancel(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        jobs[id] = nil
        return queue.cancel(id)
    }

    func takeNewest() -> (String, Job)? {
        lock.lock(); defer { lock.unlock() }
        while let id = queue.popNewest() {
            if let job = jobs.removeValue(forKey: id) { return (id, job) }
        }
        return nil
    }

    var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return queue.count }
}

/// Mini waveforms for the song table: looked up in the app's one waveform cache (local files) or the learned store
/// (streams), rasterized in the background, uploaded once, cached (LRU, bounded: the GPU budget for mini waveforms is a
/// few MB). `image(for:style:)` returns the picture if it is ready, otherwise asks for it and returns nil.
@MainActor
final class SongMiniWaveforms {
    /// The picture is made at 2x the column (300 x 48 px for a 150 x 24 dp cell) and scaled to the cell.
    static let pixels = (width: 300, height: 48)
    static let cacheLimit = 240

    private var images: [String: GPUBitmap] = [:]
    private var order: [String] = []
    private var inFlight = Set<String>()
    private var misses: [String: (at: Date, flagged: Bool)] = [:]
    let requests = MiniWaveformRequests()
    private var source: MiniWaveformSource?
    private weak var graphics: Graphics?
    private let tint = WaveformRGB(r: 0.62, g: 0.68, b: 0.78)
    private static let queue = DispatchQueue(label: "lyra.song-table.mini-waveforms", qos: .utility)
    /// Tests run the work inline.
    var runsSynchronously = false

    var onReady: (@MainActor (String) -> Void)?

    nonisolated init() {}

    func configure(source: MiniWaveformSource, graphics: Graphics) {
        self.source = source
        self.graphics = graphics
    }

    var cachedCount: Int { images.count }

    private static func key(_ id: String, _ style: WaveformStyle) -> String { "\(style.rawValue)|\(id)" }

    func image(for record: TrackRecord, style: WaveformStyle) -> GPUBitmap? {
        let id = record.id
        let k = Self.key(id, style)
        if let bitmap = images[k] {
            if bitmap.isValid { touch(k); return bitmap }
            images[k] = nil
        }
        guard let source, !inFlight.contains(id) else { return nil }
        if let miss = misses[id], !MiniWaveformRetry.shouldAskAgain(missedAt: miss.at, flaggedThen: miss.flagged,
                                                                    flaggedNow: record.hasWaveform, now: Date()) {
            return nil
        }
        inFlight.insert(id)
        for dropped in requests.push(id, .init(record: record, style: style)) { inFlight.remove(dropped) }
        let tint = tint
        let pixels = Self.pixels
        let requests = requests
        let work: @Sendable () -> (String, WaveformStyle, Bool, WaveformBitmap?)? = {
            guard let (id, job) = requests.takeNewest() else { return nil }
            var bitmap: WaveformBitmap?
            if let data = source.waveform(for: job.record), !data.isEmpty {
                bitmap = WaveformTileRasterizer.overviewBitmap(data: data, pixelsWide: pixels.width, pixelsHigh: pixels.height,
                                                               style: job.style, tint: tint)
            }
            return (id, job.style, job.record.hasWaveform, bitmap)
        }
        if runsSynchronously {
            if let done = work() { finish(id: done.0, style: done.1, flagged: done.2, bitmap: done.3) }
        } else {
            Self.queue.async { [weak self] in
                guard let done = work() else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finish(id: done.0, style: done.1, flagged: done.2, bitmap: done.3) }
                }
            }
        }
        return nil
    }

    /// The row scrolled away before its picture was made.
    func cancel(id: String) {
        if requests.cancel(id) { inFlight.remove(id) }
    }

    private func finish(id: String, style: WaveformStyle, flagged: Bool, bitmap: WaveformBitmap?) {
        inFlight.remove(id)
        guard let bitmap, bitmap.width > 0, let graphics,
              let uploaded = GPUBitmap(graphics: graphics, waveform: bitmap, scale: 2) else {
            misses[id] = (Date(), flagged)
            return
        }
        misses[id] = nil
        let k = Self.key(id, style)
        images[k] = uploaded
        touch(k)
        while order.count > Self.cacheLimit { images[order.removeFirst()] = nil }
        onReady?(id)
    }

    private func touch(_ k: String) {
        if let i = order.lastIndex(of: k) { order.remove(at: i) }
        order.append(k)
    }

    /// "Analyse again": forget what was shown or missed for these songs.
    func invalidate(ids: [String]) {
        for id in ids {
            for style in WaveformStyle.allCases {
                let k = Self.key(id, style)
                images[k] = nil
                order.removeAll { $0 == k }
            }
            misses[id] = nil
        }
    }
}

/// Artwork thumbnails (Mac: `SongArtwork`). https only, at most 4 MB, no cookies; the picture is decoded by the system
/// image codec and drawn once into a small GPU bitmap (aspect fill), so a 1280 px video thumbnail costs ~10 KB of GPU memory.
@MainActor
final class SongArtwork {
    nonisolated static let maxBytes = 4 * 1024 * 1024
    static let thumbnail = 56
    static let cacheLimit = 300

    private var images: [String: GPUBitmap] = [:]
    private var order: [String] = []
    private var inFlight = Set<String>()
    private var failed = Set<String>()
    private weak var graphics: Graphics?
    var onReady: (@MainActor (String) -> Void)?
    /// Tests inject a fetcher (no network).
    var fetch: (@Sendable (URL) async -> Data?)?

    nonisolated init() {}

    nonisolated static func fetchableURL(_ string: String?) -> URL? {
        guard let string, string.count <= 2048, let url = URL(string: string), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    func image(for artworkURL: String?, graphics: Graphics) -> GPUBitmap? {
        guard let artworkURL, let url = Self.fetchableURL(artworkURL) else { return nil }
        self.graphics = graphics
        if let hit = images[artworkURL] {
            if hit.isValid { return hit }
            images[artworkURL] = nil
        }
        guard !inFlight.contains(artworkURL), !failed.contains(artworkURL) else { return nil }
        inFlight.insert(artworkURL)
        let fetcher = fetch
        Task { [weak self] in
            let data: Data?
            if let fetcher { data = await fetcher(url) } else { data = await Self.download(url) }
            self?.finish(artworkURL, data)
        }
        return nil
    }

    private func finish(_ key: String, _ data: Data?) {
        inFlight.remove(key)
        guard let data, let graphics, let made = Self.makeThumbnail(data: data, graphics: graphics) else {
            if failed.count > 500 { failed.removeAll() }
            failed.insert(key)
            return
        }
        images[key] = made
        order.append(key)
        while order.count > Self.cacheLimit { images[order.removeFirst()] = nil }
        onReady?(key)
    }

    private nonisolated static func download(_ url: URL) async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= maxBytes else { return nil }
        return data
    }

    /// Decodes `data` through a temporary file (the toolkit's WIC loader reads files) and draws it aspect-filled into a
    /// thumbnail bitmap. The temporary file and the full-size bitmap are dropped at once.
    static func makeThumbnail(data: Data, graphics: Graphics) -> GPUBitmap? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(UUID().uuidString + ".img")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil, let full = GPUBitmap(graphics: graphics, file: file.path, scale: 1),
              full.size.width > 0, full.size.height > 0 else { return nil }
        let t = Double(thumbnail)
        guard let small = GPUBitmap(graphics: graphics, size: Size(t, t), scale: 1) else { return nil }
        let k = max(t / full.size.width, t / full.size.height)
        let w = full.size.width * k, h = full.size.height * k
        small.render(clear: .clear) { c in c.draw(full, in: Rect((t - w) / 2, (t - h) / 2, w, h)) }
        return small
    }
}
