import AppKit
import ImageIO
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). The two picture sources of the song table, both off the main thread and
// cached, so scrolling only ever blits finished images (crate plan §6):
//  - `SongMiniWaveforms`: the mini RGB waveform of a row. A small `CGImage` made on a background queue from the
//    overview read of the song's full-resolution waveform (`WaveformData.overview`, i.e. the coarse mip levels),
//    rasterized by `WaveformTileRasterizer.overviewImage`. The waveform comes from the app's one cache
//    (`waveforms.cache`, local files analysed on import) or from the learned store (streams played before).
//    Nothing is analysed here: a song without a stored waveform shows a flat line.
//  - `SongArtwork`: cover thumbnails. https only (a stream's `artworkURL`), no cookies, size-capped, downsampled.

// MARK: - Mini waveforms

/// Where a mini waveform can be read from (the app's one cache and the learned store).
struct SongWaveformSource: Sendable {
    let cache: any WaveformCaching
    let learned: LearnedWaveformStore

    /// Reads the stored waveform of a song. Local files: the cache key is a fingerprint of the file (hash of its
    /// content, size and modification time), so the read happens on a background queue. Streams: the learned store.
    func waveform(for record: TrackRecord) -> WaveformData? {
        switch record.source {
        case .local(let path):
            guard let key = WaveformAnalyzer.cacheKey(for: URL(fileURLWithPath: path)) else { return nil }
            return cache.waveform(for: key)
        case .youtube, .stream:
            return learned.waveform(forTrackID: record.source.trackID)
        }
    }
}

@MainActor
final class SongMiniWaveforms {
    /// Finished images, by song and style. About 44 KB each; the cache drops the oldest past ~40 MB.
    private let images = NSCache<NSString, CGImageBox>()
    private var inFlight = Set<String>()
    /// Songs that had no stored waveform when asked, and when (asked again after a while, or when the row says a
    /// waveform exists now).
    private var misses: [String: Date] = [:]
    private let queue: OperationQueue
    private var source: SongWaveformSource?
    private var tint = WaveformRGB(r: 0.62, g: 0.68, b: 0.78)

    /// Called on the main actor when a song's image is ready.
    var onReady: ((String) -> Void)?

    init() {
        images.totalCostLimit = 40 * 1024 * 1024
        queue = OperationQueue()
        queue.name = "lyra.song-table.mini-waveforms"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
    }

    func configure(source: SongWaveformSource) { self.source = source }

    private static func key(_ id: String, _ style: WaveformStyle) -> NSString { "\(style.rawValue)|\(id)" as NSString }

    /// The finished image, or nil (a request is started in the background when there is anything to read).
    func image(for record: TrackRecord, style: WaveformStyle) -> CGImage? {
        let id = record.id
        if let box = images.object(forKey: Self.key(id, style)) { return box.image }
        guard record.hasWaveform, let source, !inFlight.contains(id) else { return nil }
        if let missedAt = misses[id], Date().timeIntervalSince(missedAt) < 30 { return nil }
        inFlight.insert(id)
        let tint = tint
        let pixels = SongTableMetrics.waveformPixels
        queue.addOperation { [weak self] in
            var image: CGImage?
            if let data = source.waveform(for: record), !data.isEmpty {
                image = WaveformTileRasterizer.overviewImage(data: data, pixelsWide: pixels.width, pixelsHigh: pixels.height,
                                                             style: style, tint: tint)
            }
            let finished = image
            Task { @MainActor in self?.finish(id: id, style: style, image: finished) }
        }
        return nil
    }

    private func finish(id: String, style: WaveformStyle, image: CGImage?) {
        inFlight.remove(id)
        guard let image else {
            misses[id] = Date()
            return
        }
        misses[id] = nil
        images.setObject(CGImageBox(image), forKey: Self.key(id, style), cost: image.width * image.height * 4)
        onReady?(id)
    }

    /// Forget the pictures of these songs (they are being analysed again).
    func invalidate(ids: [String]) {
        for id in ids {
            for style in WaveformStyle.allCases { images.removeObject(forKey: Self.key(id, style)) }
            misses[id] = nil
        }
    }

    final class CGImageBox {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
}

// MARK: - Artwork

@MainActor
final class SongArtwork {
    private let images = NSCache<NSString, NSImage>()
    private var inFlight = Set<String>()
    private var failed = Set<String>()
    private let session: URLSession

    /// Called on the main actor when a thumbnail is ready (the artwork URL string).
    var onReady: ((String) -> Void)?

    /// Largest download accepted.
    nonisolated static let maxBytes = 4 * 1024 * 1024
    /// Thumbnails are 2 × the drawn size.
    nonisolated static let thumbnailPixels = 64

    init() {
        images.totalCostLimit = 24 * 1024 * 1024
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    /// https only; anything else (a local path, http, a malformed string) is never fetched.
    nonisolated static func fetchableURL(_ string: String?) -> URL? {
        guard let string, string.count <= 2048, let url = URL(string: string), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    func image(for artworkURL: String?) -> NSImage? {
        guard let artworkURL, let url = Self.fetchableURL(artworkURL) else { return nil }
        if let hit = images.object(forKey: artworkURL as NSString) { return hit }
        guard !inFlight.contains(artworkURL), !failed.contains(artworkURL) else { return nil }
        inFlight.insert(artworkURL)
        let session = session
        Task { [weak self] in
            let thumbnail = await Self.download(url, using: session)
            self?.finish(artworkURL, thumbnail)
        }
        return nil
    }

    private func finish(_ key: String, _ thumbnail: CGImage?) {
        inFlight.remove(key)
        guard let thumbnail else {
            if failed.count > 500 { failed.removeAll() }
            failed.insert(key)
            return
        }
        let image = NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width / 2, height: thumbnail.height / 2))
        images.setObject(image, forKey: key as NSString, cost: thumbnail.width * thumbnail.height * 4)
        onReady?(key)
    }

    private nonisolated static func download(_ url: URL, using session: URLSession) async -> CGImage? {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
