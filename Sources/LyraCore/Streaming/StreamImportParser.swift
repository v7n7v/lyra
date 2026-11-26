import Foundation

// Phase D shared contract (orchestrator scaffold), implemented by S2. Consumer: S3.

extension QueueImportParser {
    /// Validates a "queueItems" payload from a non-YouTube service's Library page (see ServicePageScripts):
    /// IDs checked with `service.isValidTrackID`, text cleaned, durations bounded, artwork limited to the
    /// service's artwork hosts, de-duplicated, at most `maxItems`. YouTube keeps `youtubeItems`.
    ///
    /// Everything in `raw` comes from a web page and is treated as hostile: wrong types are skipped, never
    /// coerced, and nothing here touches the network.
    public static func streamItems(service: StreamingService, from raw: [Any]) -> [QueueItem] {
        var seen = Set<String>()
        var result: [QueueItem] = []
        let hosts = artworkHosts(for: service)
        for entry in raw {
            if result.count >= maxItems { break }
            guard let dict = entry as? [String: Any],
                  let trackID = dict["trackID"] as? String,
                  service.isValidTrackID(trackID),
                  seen.insert(trackID).inserted else { continue }
            let title = clean(dict["title"] as? String)
            let duration = (dict["durationSeconds"] as? NSNumber)?.doubleValue
            result.append(QueueItem(
                source: .streaming(service, trackID: trackID),
                title: title.isEmpty ? "\(service.displayName) Track" : title,
                artist: clean(dict["artist"] as? String),
                durationSeconds: duration.flatMap { $0.isFinite && $0 > 0 && $0 <= maxDurationSeconds ? $0 : nil },
                artworkURL: safeArtworkURL(dict["artworkURL"] as? String, hostSuffixes: hosts)
            ))
        }
        return result
    }

    /// Hosts a service serves cover art from. Anything else is dropped (no arbitrary fetches).
    static func artworkHosts(for service: StreamingService) -> [String] {
        switch service {
        case .youtubeMusic: return artworkHostSuffixes
        case .appleMusic: return ["mzstatic.com"]
        case .spotify: return ["scdn.co", "spotifycdn.com"]
        }
    }

    /// https only, on one of `hostSuffixes` (the host itself or a subdomain; a bare string suffix such as
    /// "evilmzstatic.com" is rejected); otherwise nil.
    static func safeArtworkURL(_ text: String?, hostSuffixes: [String]) -> String? {
        guard let text, !text.isEmpty, text.count <= 2048,
              let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        for suffix in hostSuffixes where host == suffix || host.hasSuffix("." + suffix) { return text }
        return nil
    }
}
