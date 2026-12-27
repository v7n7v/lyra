import Foundation

// Phase D / S3: pure, testable validation for everything a streaming service's Library page (untrusted
// web content) can tell the app. The Library web view's message handler (LyraApp) and the session
// capture call these helpers; no WebKit types appear here so the rules can be unit tested.
//
// Message contract: see ServicePageScripts.swift.

public enum LibraryBridge {
    /// A validated Library page message. Everything inside has been checked and cleaned.
    public enum Message {
        case load(deck: DeckID, trackID: String, title: String, artist: String, artworkURL: String?, autoPlay: Bool?)
        case queueItems(source: String, items: [QueueItem])
        /// `trackID` is optional: a page that knows it lets a drop on a deck load that exact track.
        case dragStart(title: String, trackID: String?)
        case dragEnd
        case copyLink(url: String)
    }

    // MARK: Sender trust

    /// Whether a bridge message may be trusted: main frame, https, and the service's own player origin.
    public static func isTrustedSender(service: StreamingService, scheme: String, host: String, isMainFrame: Bool) -> Bool {
        isMainFrame && scheme.lowercased() == "https" && !host.isEmpty && service.isPlayerOrigin(host: host)
    }

    // MARK: Message parsing

    /// Parses and validates one message body. Returns nil for anything unknown or invalid.
    public static func parse(_ body: Any, service: StreamingService) -> Message? {
        guard let body = body as? [String: Any], let action = body["action"] as? String else { return nil }

        switch action {
        case "load":
            guard let deck = parseDeck(body["deck"]),
                  let trackID = parseTrackID(body["trackID"], service: service) else { return nil }
            let title = QueueImportParser.clean(body["title"] as? String)
            return .load(
                deck: deck,
                trackID: trackID,
                title: title.isEmpty ? "\(service.displayName) Track" : title,
                artist: QueueImportParser.clean(body["artist"] as? String),
                artworkURL: safeArtworkURL(body["artworkURL"] as? String),
                autoPlay: body["autoPlay"] as? Bool
            )

        case "queueItems":
            guard let raw = body["items"] as? [Any] else { return nil }
            let items = QueueImportParser.streamItems(service: service, from: raw)
            return .queueItems(source: QueueImportParser.clean(body["source"] as? String), items: items)

        case "dragStart":
            let title = QueueImportParser.clean(body["title"] as? String)
            return .dragStart(
                title: title.isEmpty ? "\(service.displayName) Track" : title,
                trackID: parseTrackID(body["trackID"], service: service)
            )

        case "dragEnd":
            return .dragEnd

        case "copyLink":
            guard let text = safeCopyLinkURL(body["url"] as? String, service: service) else { return nil }
            return .copyLink(url: text)

        default:
            return nil
        }
    }

    /// "A" / "B" only (the page contract). Anything else, including a missing deck, is rejected.
    public static func parseDeck(_ value: Any?) -> DeckID? {
        guard let text = value as? String else { return nil }
        return DeckID(rawValue: text)
    }

    /// The service's own track ID, validated (untrusted page data).
    public static func parseTrackID(_ value: Any?, service: StreamingService) -> String? {
        guard let id = value as? String, service.isValidTrackID(id) else { return nil }
        return id
    }

    /// https only, bounded length, no credentials in the URL. The deck fetches this URL for artwork.
    public static func safeArtworkURL(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text.count <= 2048,
              let url = URL(string: text), url.scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return text
    }

    /// A link a page asks Lyra to put on the pasteboard: https, bounded length, and on the service's own
    /// navigation allow-list. Anything else is rejected.
    public static func safeCopyLinkURL(_ text: String?, service: StreamingService) -> String? {
        guard let text, !text.isEmpty, text.count <= 2048,
              let url = URL(string: text), url.scheme == "https",
              service.allowsNavigation(to: url) else { return nil }
        return text
    }

    // MARK: Sign-in pop-ups

    /// How many sign-in pop-up windows one web view may have open at once (the deck helpers use the same cap).
    public static let maxSignInPopups = 2

    /// Whether a page may open another sign-in pop-up: fewer than `maxSignInPopups` are open, and a concrete
    /// target must be on the service's allow-list or a single sign-on provider. A missing target (WebKit often
    /// reports none, or about:blank, at this point) is allowed; the navigation policy checks what loads next.
    public static func allowsSignInPopup(service: StreamingService, openPopups: Int, target: URL?) -> Bool {
        guard openPopups < maxSignInPopups else { return false }
        guard let target else { return true }
        return service.allowsNavigation(to: target, inSignInPopup: true)
    }

    // MARK: YouTube Music Library pane (legacy message shape)

    /// The YouTube Music Library pane's `load` message: `videoID` (not `trackID`), and a missing or unknown
    /// deck means deck A. Every field is validated the way `parse` validates the other services' pages.
    public static func parseYouTubeLibraryLoad(_ body: [String: Any]) -> Message? {
        guard let videoID = parseTrackID(body["videoID"], service: .youtubeMusic) else { return nil }
        let title = QueueImportParser.clean(body["title"] as? String)
        return .load(
            deck: parseDeck(body["deck"]) ?? .a,
            trackID: videoID,
            title: title.isEmpty ? "YouTube Track" : title,
            artist: QueueImportParser.clean(body["artist"] as? String),
            artworkURL: safeArtworkURL(body["artworkURL"] as? String),
            autoPlay: body["autoPlay"] as? Bool
        )
    }

    /// A YouTube track from a dropped `lyra://load?v=…` link (the YouTube Music Library pane's drag payload).
    public struct DroppedYouTubeLink: Equatable, Sendable {
        public let videoID: String
        public let title: String
        public let artist: String
        /// The link's `art` when it passes `safeArtworkURL`, else YouTube's own thumbnail for the video.
        public let artworkURL: String
    }

    /// Parses a `lyra://load?v=<id>&title=…&artist=…&art=…` link. The video ID must be valid. An unsafe
    /// `art` value (not https, credentials, too long) is dropped and the track still loads with YouTube's
    /// thumbnail. A link naming another service returns nil (`droppedTrack` handles those).
    public static func droppedYouTubeLink(from text: String) -> DroppedYouTubeLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "lyra" else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        if let service = value("service"), service != StreamingService.youtubeMusic.rawValue { return nil }
        guard let videoID = parseTrackID(value("v"), service: .youtubeMusic) else { return nil }
        let title = QueueImportParser.clean(value("title"))
        return DroppedYouTubeLink(
            videoID: videoID,
            title: title.isEmpty ? "YouTube Track" : title,
            artist: QueueImportParser.clean(value("artist")),
            artworkURL: safeArtworkURL(value("art")) ?? "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
        )
    }

    // MARK: Dropped links

    /// Finds a streaming track in dropped text: a `lyra://load?service=…&id=…` link, a Spotify track
    /// URL / URI, or an Apple Music song URL (`…/song/<name>/<id>` or `…?i=<id>`). YouTube is handled
    /// by the view model's existing paths and is not matched here.
    public static func droppedTrack(from text: String) -> (service: StreamingService, trackID: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("spotify:track:") {
            let id = String(trimmed.dropFirst("spotify:track:".count))
            return StreamingService.spotify.isValidTrackID(id) ? (.spotify, id) : nil
        }
        guard let components = URLComponents(string: trimmed) else { return nil }
        let items = components.queryItems ?? []

        if components.scheme?.lowercased() == "lyra" {
            guard let raw = items.first(where: { $0.name == "service" })?.value,
                  let service = StreamingService(rawValue: raw), service != .youtubeMusic,
                  // The Library page scripts send `v=` (like YouTube's links); `id` / `trackID` also accepted.
                  let id = (items.first(where: { $0.name == "v" }) ?? items.first(where: { $0.name == "id" })
                            ?? items.first(where: { $0.name == "trackID" }))?.value,
                  service.isValidTrackID(id) else { return nil }
            return (service, id)
        }

        guard components.scheme?.lowercased() == "https", let host = components.host?.lowercased() else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)

        if StreamingService.spotify.isPlayerOrigin(host: host) {
            // /track/<id> or /intl-xx/track/<id>
            if let index = parts.firstIndex(of: "track"), index + 1 < parts.count,
               StreamingService.spotify.isValidTrackID(parts[index + 1]) {
                return (.spotify, parts[index + 1])
            }
            return nil
        }
        if StreamingService.appleMusic.isPlayerOrigin(host: host) {
            if let song = items.first(where: { $0.name == "i" })?.value,
               StreamingService.appleMusic.isValidTrackID(song) {
                return (.appleMusic, song)
            }
            if let index = parts.firstIndex(of: "song"), let last = parts.last, index < parts.count - 1,
               StreamingService.appleMusic.isValidTrackID(last) {
                return (.appleMusic, last)
            }
        }
        return nil
    }

    // MARK: Adapter errors

    /// Turns a helper's `AgentEvent.error` message into a per-deck status line when it is an adapter
    /// error (prefix "adapter:", then a stable code such as "no-media"); nil for any other error.
    /// `service` is the service loaded on that deck (nil when unknown).
    public static func adapterStatus(service: StreamingService?, message: String) -> String? {
        guard let code = adapterCode(message) else { return nil }
        let name = service?.displayName ?? "The streaming service"
        switch code {
        case "not-signed-in", "signed-out", "sign-in-required":
            return "\(name) is not signed in on this deck; use Sign in on decks in the Library"
        case "off-player":
            return "\(name) didn't open its player on this deck; sign in to \(name) in the Library"
        default:
            return "\(name)'s player changed; this Lyra version can't control it (\(code))"
        }
    }

    /// The stable code in such a message, in lower case; nil when it is no adapter error.
    static func adapterCode(_ message: String) -> String? {
        guard message.hasPrefix("adapter:") else { return nil }
        var rest = String(message.dropFirst("adapter:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        // The helper sends `adapter:<service>:<code>`; older senders `adapter:<code>[: detail]`.
        let first = String(rest.prefix { $0 != ":" && !$0.isWhitespace })
        if StreamingService.allCases.contains(where: { $0.rawValue.lowercased() == first.lowercased() }),
           rest.dropFirst(first.count).hasPrefix(":") {
            rest = String(rest.dropFirst(first.count + 1))
        }
        let code = String(rest.prefix { $0 != ":" && !$0.isWhitespace }).lowercased()
        return code.isEmpty ? "unknown" : String(code.prefix(40))
    }

    // MARK: Session capture

    /// Upper bounds for the web storage copied to the helpers (a runaway page can't flood the IPC link).
    public static let maxStorageEntries = 400
    public static let maxStorageValueLength = 200_000
    public static let maxStorageTotalLength = 1_500_000

    /// Cookies a service may share with the helpers (its session domains only; nothing else crosses IPC).
    public static func sessionCookies(_ cookies: [SerializableCookie], for service: StreamingService) -> [SerializableCookie] {
        cookies.filter { service.isSessionCookieDomain($0.domain) }
    }

    /// Best-effort "is a user signed in" hint from a service's session cookies (names only; values are
    /// never inspected). Only a UI hint: the helpers' own `signedInScript` is the authority.
    public static func looksSignedIn(service: StreamingService, cookies: [SerializableCookie]) -> Bool {
        let hints: Set<String>
        switch service {
        case .spotify: hints = ["sp_dc"]
        case .appleMusic: hints = ["media-user-token", "myacinfo"]
        case .youtubeMusic: hints = ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID", "LOGIN_INFO"]
        }
        return cookies.contains { hints.contains($0.name) && service.isSessionCookieDomain($0.domain) }
    }

    /// Validates the page's localStorage dump (`{ host: String, data: { key: value } }` as parsed JSON).
    /// Returns the host (must be one of the service's player origins) and bounded string entries, or nil.
    public static func parseStorageDump(_ value: Any?, service: StreamingService) -> (origin: String, entries: [String: String])? {
        guard let dump = value as? [String: Any],
              let host = (dump["host"] as? String)?.lowercased(), service.isPlayerOrigin(host: host),
              let data = dump["data"] as? [String: Any] else { return nil }
        var entries: [String: String] = [:]
        var total = 0
        for key in data.keys.sorted().prefix(maxStorageEntries) {
            guard let text = data[key] as? String, key.count <= 512, text.count <= maxStorageValueLength else { continue }
            guard total + key.count + text.count <= maxStorageTotalLength else { continue }
            total += key.count + text.count
            entries[key] = text
        }
        return (host, entries)
    }

    /// The script that dumps this page's localStorage. It reports the page's own host so the caller can
    /// verify the dump came from a player origin even if the page navigated while the script was queued.
    public static let storageDumpScript = """
    (() => {
      try {
        const data = {};
        for (let i = 0; i < localStorage.length; i++) {
          const key = localStorage.key(i);
          if (key !== null) { data[key] = localStorage.getItem(key); }
        }
        return JSON.stringify({ host: location.hostname, data: data });
      } catch (e) {
        return JSON.stringify({ host: location.hostname, data: {} });
      }
    })()
    """
}
