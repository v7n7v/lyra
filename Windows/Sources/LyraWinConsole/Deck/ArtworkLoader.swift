import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyraCore
import LyraWinUI

/// Fetches a track's artwork (Mac `DeckView.loadResolvedArtwork`): only https links on the known artwork hosts are
/// ever requested (`LibraryBridge.safeArtworkURL`), the image is decoded by WIC on the main thread into a GPU bitmap,
/// and a deck without artwork (or while it loads) shows the silhouette placeholder.
enum ArtworkLoader {
    /// The URL to fetch, or nil. YouTube Music thumbnails are asked for at 544 px.
    static func url(for raw: String?) -> URL? {
        guard let safe = LibraryBridge.safeArtworkURL(raw) else { return nil }
        if safe.contains("googleusercontent.com") || safe.contains("yt3.ggpht.com"),
           let slash = safe.lastIndex(of: "/"), let eq = safe[slash...].firstIndex(of: "=") {
            let suffix = safe[safe.index(after: eq)...]
            if suffix.hasPrefix("w") || suffix.hasPrefix("s") { return URL(string: String(safe[..<eq]) + "=w544-h544-l90-rj") }
        }
        return URL(string: safe)
    }

    /// One session for every deck artwork request (not `URLSession.shared`: no cookies, short timeouts).
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    /// The longest edge kept: more than a deck's artwork ever shows (544 px requests, scaled up to 2x displays).
    static let maxEdge = 1024

    /// Requests `url`; `completion` runs on the main thread with the decoded image (nil when the request or the
    /// decode failed). The image is decoded and scaled on a background thread; only the upload happens on the main one.
    @MainActor
    static func load(_ url: URL, target: View, graphics: Graphics, completion: @escaping @MainActor (GPUBitmap?) -> Void) {
        let box = MainBox(target)
        nonisolated(unsafe) let done = completion
        nonisolated(unsafe) let g = graphics
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        session.dataTask(with: request) { data, response, _ in
            let ok = (response as? HTTPURLResponse).map { $0.statusCode < 400 } ?? true
            // Still on the session's thread: decode + scale here, not on the main thread.
            let decoded = ok ? data.flatMap { ImageDecoding.pixels(from: $0, maxEdge: maxEdge) } : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard box.object != nil else { return }
                    done(decoded.flatMap { GPUBitmap(graphics: g, pixels: $0.pixels, width: $0.width, height: $0.height, scale: 1, rgba: false) })
                }
            }
        }.resume()
    }
}
