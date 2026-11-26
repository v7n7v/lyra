import Foundation

// Phase D shared contract (orchestrator-owned, frozen for the swarm round).
// Everything that differs between streaming web players at the *app/core* level lives here:
// identity, allow-listed domains, session scope, track-ID rules and the one-stream-per-account
// flag. Page automation (JavaScript) lives in the helper's ServiceAdapters, and Library page
// scripts in ServicePageScripts.swift. See docs/plans/streaming-services-plan.md.

/// A streaming service whose web player can drive a deck.
public enum StreamingService: String, Codable, Sendable, CaseIterable, Identifiable {
    case youtubeMusic
    case appleMusic
    case spotify

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .youtubeMusic: return "YouTube Music"
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        }
    }

    /// SF Symbol for tabs, deck badges and queue rows.
    public var symbolName: String {
        switch self {
        case .youtubeMusic: return "music.note.tv"
        case .appleMusic: return "applelogo"
        case .spotify: return "dot.radiowaves.left.and.right"
        }
    }

    /// The web player's home page.
    public var homeURL: URL {
        switch self {
        case .youtubeMusic: return URL(string: "https://music.youtube.com")!
        case .appleMusic: return URL(string: "https://music.apple.com")!
        case .spotify: return URL(string: "https://open.spotify.com")!
        }
    }

    /// Where a sign-in starts (returns to the player afterwards).
    public var signInURL: URL {
        switch self {
        case .youtubeMusic:
            return URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F")!
        case .appleMusic:
            return URL(string: "https://music.apple.com/login")!
        case .spotify:
            return URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!
        }
    }

    /// The origin(s) whose page talks to Lyra (bridge messages) and whose web storage holds the session.
    public var playerOrigins: [String] {
        switch self {
        case .youtubeMusic: return ["music.youtube.com"]
        case .appleMusic: return ["music.apple.com"]
        case .spotify: return ["open.spotify.com"]
        }
    }

    /// Main-frame navigation allow-list for a helper or Library web view hosting this service.
    public var allowedDomains: [String] {
        switch self {
        case .youtubeMusic:
            return ["youtube.com", "youtu.be", "google.com", "googleusercontent.com", "gstatic.com"]
        case .appleMusic:
            return ["apple.com", "mzstatic.com", "apple-cloudkit.com", "icloud.com", "cdn-apple.com", "aaplimg.com"]
        case .spotify:
            return ["spotify.com", "scdn.co", "spotifycdn.com", "spotifycdn.net", "pscdn.co", "spotify.net"]
        }
    }

    /// Extra domains allowed only in sign-in pop-up windows (single sign-on providers).
    public static let signInPopupDomains = ["accounts.google.com", "appleid.apple.com", "facebook.com", "google.com"]

    /// Cookie domains that may be copied from the Library to the deck helpers (nothing else crosses IPC).
    public var sessionDomains: [String] {
        switch self {
        case .youtubeMusic: return ["youtube.com", "google.com"]
        case .appleMusic: return ["apple.com"]
        case .spotify: return ["spotify.com"]
        }
    }

    /// True when the service lets one account stream to one player at a time: two tracks from it
    /// must never overlap (plan §4; assumed, not yet observed, for Spotify and Apple Music).
    public var exclusiveStreaming: Bool {
        switch self {
        case .youtubeMusic: return false
        case .appleMusic, .spotify: return true
        }
    }

    /// Whether Lyra's mix recorder may run while a track from this service is on a deck. Apple Music and
    /// Spotify audio is DRM-protected and their terms forbid recording it, so their tracks block the
    /// recorder (plan AS7: live playback only). YouTube keeps the v1.0 behaviour.
    public var allowsMixRecording: Bool {
        switch self {
        case .youtubeMusic: return true
        case .appleMusic, .spotify: return false
        }
    }

    /// Prefix for CueStore / analysis keys. YouTube keeps bare video IDs so existing memories survive.
    public var keyPrefix: String {
        switch self {
        case .youtubeMusic: return ""
        case .appleMusic: return "am:"
        case .spotify: return "sp:"
        }
    }

    /// Validates a track ID before it is used in a URL, a script or the queue (untrusted page data).
    public func isValidTrackID(_ id: String) -> Bool {
        let pattern: String
        switch self {
        case .youtubeMusic: pattern = #"^[A-Za-z0-9_-]{11}$"#
        case .appleMusic: pattern = #"^(\d{1,12}|i\.[A-Za-z0-9]{6,40})$"#
        case .spotify: pattern = #"^[A-Za-z0-9]{22}$"#
        }
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    /// The page that plays `trackID` (nil for an invalid ID). Apple Music library IDs (`i.…`) have no
    /// public page; the adapter plays them through the page's player API instead.
    public func trackURL(id: String) -> URL? {
        guard isValidTrackID(id) else { return nil }
        switch self {
        case .youtubeMusic: return URL(string: "https://music.youtube.com/watch?v=\(id)")
        case .appleMusic: return id.hasPrefix("i.") ? nil : URL(string: "https://music.apple.com/song/\(id)")
        case .spotify: return URL(string: "https://open.spotify.com/track/\(id)")
        }
    }

    // MARK: Domain checks (shared by helpers, Library web views and IPC filtering)

    /// True when `host` is `domain` or a subdomain of it.
    public static func host(_ host: String, isWithin domain: String) -> Bool {
        let h = host.lowercased()
        let d = domain.lowercased()
        return h == d || h.hasSuffix("." + d)
    }

    /// Whether a main-frame navigation to `url` is allowed for this service.
    /// `inSignInPopup` additionally allows the single sign-on providers.
    public func allowsNavigation(to url: URL, inSignInPopup: Bool = false) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard url.scheme == "https", let host = url.host else { return false }
        let domains = inSignInPopup ? allowedDomains + Self.signInPopupDomains : allowedDomains
        return domains.contains { Self.host(host, isWithin: $0) }
    }

    /// Whether a cookie for `cookieDomain` may be synced to the helpers for this service.
    public func isSessionCookieDomain(_ cookieDomain: String) -> Bool {
        let host = cookieDomain.hasPrefix(".") ? String(cookieDomain.dropFirst()) : cookieDomain
        return sessionDomains.contains { Self.host(host, isWithin: $0) }
    }

    /// Whether a bridge message from `host` (main frame, https) may be trusted as this service's player page.
    public func isPlayerOrigin(host: String) -> Bool {
        playerOrigins.contains { $0 == host.lowercased() }
    }
}
