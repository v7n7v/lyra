import AppKit
import AVFoundation
import CoreImage
import LyraCore

/// A song's picture for its deck: the platter shows it, and a small blurred copy tints the card behind the controls.
struct DeckArtwork {
    var picture: NSImage
    var backdrop: NSImage?

    /// Reads the picture of `track` (a file's own artwork, or the service's picture). nil when it has none.
    @MainActor
    static func load(for track: TrackMetadata) async -> DeckArtwork? {
        if case .localFile(let path) = track.source {
            let url = URL(fileURLWithPath: path)
            let found: (Data?, CGImage?) = await Task.detached(priority: .utility) {
                guard let metadata = try? await AVURLAsset(url: url).load(.commonMetadata) else { return (nil, nil) }
                for item in metadata where item.commonKey == .commonKeyArtwork {
                    if let data = try? await item.load(.dataValue) { return (data, blurredBackdrop(from: data)) }
                }
                return (nil, nil)
            }.value
            return make(data: found.0, backdrop: found.1)
        }

        for url in candidates(for: track) {
            if Task.isCancelled { return nil }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400, NSImage(data: data) != nil else { continue }
            let backdrop = await Task.detached(priority: .utility) { blurredBackdrop(from: data) }.value
            return make(data: data, backdrop: backdrop)
        }
        return nil
    }

    @MainActor
    private static func make(data: Data?, backdrop: CGImage?) -> DeckArtwork? {
        guard let picture = data.flatMap({ NSImage(data: $0) }) else { return nil }
        return DeckArtwork(picture: picture, backdrop: backdrop.map { NSImage(cgImage: $0, size: NSSize(width: 96, height: 96)) })
    }

    private static func candidates(for track: TrackMetadata) -> [URL] {
        var urls = [highResArtworkURL(from: track.artworkURL),
                    LibraryBridge.safeArtworkURL(track.artworkURL).flatMap(URL.init(string:))].compactMap { $0 }
        if case .youtubeMusic(let videoID, _) = track.source, !videoID.isEmpty,
           let still = URL(string: "https://i.ytimg.com/vi/\(videoID)/mqdefault.jpg") {
            urls.append(still)
        }
        return urls.filter { $0.scheme == "https" }
    }

    /// The artwork URL to fetch, or nil. Only https URLs without credentials (`LibraryBridge.safeArtworkURL`) are ever
    /// fetched, so a crafted link can never make the deck send a plain-HTTP request (for example to a device on the
    /// local network).
    static func highResArtworkURL(from rawURL: String?) -> URL? {
        guard let urlString = LibraryBridge.safeArtworkURL(rawURL) else { return nil }
        if urlString.contains("googleusercontent.com") || urlString.contains("yt3.ggpht.com"),
           let lastSlash = urlString.lastIndex(of: "/"),
           let eqIndex = urlString[lastSlash...].firstIndex(of: "=") {
            let suffix = urlString[urlString.index(after: eqIndex)...]
            if suffix.hasPrefix("w") || suffix.hasPrefix("s") {
                return URL(string: String(urlString[..<eqIndex]) + "=w544-h544-l90-rj")
            }
        }
        // A video still in this size has black bars above and below; the medium one is cut to the picture.
        if urlString.contains("i.ytimg.com/vi/"), urlString.contains("/hqdefault.jpg") {
            return URL(string: urlString.replacingOccurrences(of: "/hqdefault.jpg", with: "/mqdefault.jpg"))
        }
        return URL(string: urlString)
    }

    private static func blurredBackdrop(from data: Data) -> CGImage? {
        guard let source = CIImage(data: data) else { return nil }
        let side: CGFloat = 96
        let extent = source.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        let scale = max(side / extent.width, side / extent.height)
        let scaled = source
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let cropX = (scaled.extent.width - side) * 0.5
        let cropY = (scaled.extent.height - side) * 0.5
        let target = CGRect(x: 0, y: 0, width: side, height: side)
        var image = scaled
            .cropped(to: CGRect(x: cropX, y: cropY, width: side, height: side))
            .transformed(by: CGAffineTransform(translationX: -cropX, y: -cropY))

        if let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(1.15, forKey: kCIInputSaturationKey)
            image = filter.outputImage ?? image
        }
        if let filter = CIFilter(name: "CIGaussianBlur") {
            filter.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(9.0, forKey: kCIInputRadiusKey)
            image = (filter.outputImage ?? image).cropped(to: target)
        }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(image, from: target)
    }
}
