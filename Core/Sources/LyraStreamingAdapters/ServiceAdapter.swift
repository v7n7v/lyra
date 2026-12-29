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

    /// Returns what the page does for someone who is not signed in, or "" when it doesn't say that nobody is: "signed-out"
    /// (it plays nothing) or "preview" (only the start of a song). `signedInScript` also says no while a page is still opening.
    var signedOutScript: String { get }

    /// Returns a JSON object string `{ ok: Bool, code: String, detail: String }`: can the adapter find
    /// what it needs (player API or media element, metadata)? `code` is stable, e.g. "no-media", "no-player-api".
    var selfTestScript: String { get }
}

public extension ServiceAdapter {
    var signedOutScript: String { "''" }   // plays whole songs without a sign-in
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
    ///
    /// Off-DOM elements are held through `WeakRef` where available, so ones the page dropped can be
    /// collected over a long set; and once more than `MAX_TRACKED` are tracked, detached idle ones
    /// (not `isConnected`, paused or ended) are evicted, never-played first, oldest first, never the
    /// newest. Lookup order is unchanged: DOM elements, then tracked ones in first-seen order.
    public static let mediaTracker = """
    (() => {
      if (window.__lyraActiveMedia) return;
      const MAX_TRACKED = 8;
      const HAS_WEAKREF = typeof WeakRef === 'function';
      let tracked = [];
      const deref = (entry) => {
        try { return HAS_WEAKREF ? entry.deref() : entry; } catch (e) { return undefined; }
      };
      const isEvictable = (el) => {
        try { return !el.isConnected && (el.paused || el.ended); } catch (e) { return true; }
      };
      const hasPlayed = (el) => {
        try { return el.currentTime > 0; } catch (e) { return false; }
      };
      const pruneTracked = () => {
        try {
          const live = [];
          for (const entry of tracked) {
            const el = deref(entry);
            if (el) live.push({ entry: entry, el: el });
          }
          let excess = live.length - MAX_TRACKED;
          for (let pass = 0; pass < 2 && excess > 0; pass++) {
            for (let i = 0; i < live.length - 1 && excess > 0; i++) {
              const item = live[i];
              if (!item || !isEvictable(item.el)) continue;
              if (pass === 0 && hasPlayed(item.el)) continue;
              live[i] = null;
              excess--;
            }
          }
          tracked = live.filter(Boolean).map(item => item.entry);
        } catch (e) {}
      };
      const remember = (el) => {
        try {
          if (!el) return;
          for (const entry of tracked) { if (deref(entry) === el) return; }
          tracked.push(HAS_WEAKREF ? new WeakRef(el) : el);
          if (tracked.length > MAX_TRACKED) pruneTracked();
        } catch (e) {}
      };
      const trackedMedia = () => {
        pruneTracked();
        const out = [];
        for (const entry of tracked) {
          const el = deref(entry);
          if (el) out.push(el);
        }
        return out;
      };
      const origPlay = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function () { remember(this); return origPlay.apply(this, arguments); };
      const origCreate = Document.prototype.createElement;
      Document.prototype.createElement = function (tag, opts) {
        const el = origCreate.call(this, tag, opts);
        try { if (/^(audio|video)$/i.test(String(tag))) remember(el); } catch (e) {}
        return el;
      };
      window.__lyraAllMedia = () => {
        let inDOM = [];
        try { inDOM = Array.from(document.querySelectorAll('audio, video')); } catch (e) {}
        return Array.from(new Set([...inDOM, ...trackedMedia()]));
      };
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
