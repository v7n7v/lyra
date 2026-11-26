import Foundation
import LyraCore

// Phase D shared contract (orchestrator-owned, frozen for the swarm round).
// A ServiceAdapter holds everything page-specific about one streaming web player, as JavaScript
// the helper evaluates in its WKWebView. The helper core (main.swift) owns navigation, polling,
// IPC, rate re-application, pop-ups and session sync; adapters only describe the page.
//
// Every script runs in the page's main world. Track IDs reaching an adapter are already validated
// with `StreamingService.isValidTrackID`; adapters still embed them only via JSON encoding
// (`ServiceAdapterJS.literal`). Scripts must be side-effect free unless their name says otherwise.

/// How a load is carried out.
public enum ServiceLoadPlan: Sendable, Equatable {
    /// Navigate the main frame to `url`; after the page finishes loading, run `afterLoadScript` (may be nil).
    case navigate(url: URL, afterLoadScript: String?)
    /// Stay on the current page (already on this service) and run `script`.
    case script(String)
}

public protocol ServiceAdapter: Sendable {
    var service: StreamingService { get }

    /// How to load `trackID`. `pageIsOnService` is true when the helper's page is already on this
    /// service's player (so an in-page player API can be used instead of a navigation).
    /// The plan must leave the track paused at `startSeconds` unless `autoPlay`.
    func loadPlan(trackID: String, autoPlay: Bool, startSeconds: Double, pageIsOnService: Bool) -> ServiceLoadPlan

    /// Start / pause playback (side effects).
    var playScript: String { get }
    var pauseScript: String { get }
    /// Seek to `seconds` (side effect). Must use the service's own seek path when setting
    /// `currentTime` on the media element would stall its player (encrypted MSE streams).
    func seekScript(seconds: Double) -> String

    /// Returns a JSON object string (or object): `{ title, artist, artworkURL, trackID, duration }`.
    /// Prefer `navigator.mediaSession.metadata`; fall back to page selectors. Missing fields = "" / null.
    var metadataScript: String { get }

    /// Returns `true` when the page shows a signed-in user.
    var signedInScript: String { get }

    /// Returns a JSON object string `{ ok: Bool, code: String, detail: String }`: can the adapter find
    /// what it needs (player API or media element, metadata)? `code` is stable, e.g. "no-media", "no-player-api".
    var selfTestScript: String { get }
}

/// Helpers for writing adapter scripts safely.
public enum ServiceAdapterJS {
    /// A JSON literal for a string (quotes and escapes included), safe to embed in a script.
    public static func literal(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Document-start script (main world, all frames) that records every audio/video element the page
    /// creates or plays, including ones never attached to the DOM (Spotify), and exposes:
    /// `window.__lyraAllMedia()` and `window.__lyraActiveMedia()` (the playing one, else the most recent).
    /// The helper core injects it for every service; adapters and the core use `__lyraActiveMedia()`.
    public static let mediaTracker = """
    (() => {
      if (window.__lyraActiveMedia) return;
      const seen = new Set();
      const origPlay = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function () { seen.add(this); return origPlay.apply(this, arguments); };
      const origCreate = Document.prototype.createElement;
      Document.prototype.createElement = function (tag, opts) {
        const el = origCreate.call(this, tag, opts);
        if (/^(audio|video)$/i.test(String(tag))) seen.add(el);
        return el;
      };
      window.__lyraAllMedia = () => Array.from(new Set([...document.querySelectorAll('audio, video'), ...seen]));
      window.__lyraActiveMedia = () => {
        const all = window.__lyraAllMedia();
        return all.find(e => !e.paused && !e.ended) || all.find(e => e.currentTime > 0) || all[all.length - 1] || null;
      };
    })();
    """
}

/// The adapter for each service.
public enum ServiceAdapters {
    public static func adapter(for service: StreamingService) -> any ServiceAdapter {
        switch service {
        case .youtubeMusic: return YouTubeAdapter()
        case .appleMusic: return AppleMusicAdapter()
        case .spotify: return SpotifyAdapter()
        }
    }
}
