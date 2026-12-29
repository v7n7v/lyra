import Foundation
import LyraCore

// Phase D: Apple Music (music.apple.com) page automation. Owner: S2.
//
// What the live test established (docs/research/apple-music-integration.md): the web player plays
// through an <audio> element attached to the page (FairPlay EME, src on aod-ssl.itunes.apple.com),
// `navigator.mediaSession.metadata` carries title and artist, and the page runs on MusicKit JS, so a
// configured instance should be reachable as `MusicKit.getInstance()`.
//
// Strategy: drive the page's own player through MusicKit (setQueue / play / pause / seekToTime), because
// that is the service's supported control path (and the only one that keeps the page's UI and state in
// sync with the audio). Every MusicKit use is defensive (`typeof`, try/catch) and falls back to the media
// element or the song page's DOM, so a page change degrades instead of throwing. Selectors and API names
// live only in this file.
//
// Conventions for the scripts:
//  - Fire-and-forget scripts (load, seek) start async work and return `true` synchronously: the helper
//    cannot await a Promise through evaluateJavaScript.
//  - Query scripts (metadata, signed-in, self-test) are synchronous and return JSON text / a boolean.
//  - IDs and numbers are embedded only through `ServiceAdapterJS.literal` / validated numeric formatting.
//  - Nothing here logs, stores or reads cookies, tokens or web storage.
public struct AppleMusicAdapter: ServiceAdapter {
    public init() {}
    public var service: StreamingService { .appleMusic }

    // MARK: Shared script fragments

    /// Helpers every script starts with. `getMK()` returns the page's MusicKit instance or null; `media()`
    /// the tracked media element (the document-start tracker is the source of truth).
    static let prelude = #"""
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const getMK = () => {
      try {
        const MK = window.MusicKit;
        if (!MK) return null;
        let m = typeof MK.getInstance === 'function' ? MK.getInstance() : null;
        if (!m && typeof MK.getInstances === 'function') { const all = MK.getInstances() || []; m = all[0] || null; }
        return m || null;
      } catch (e) { return null; }
    };
    const media = () => {
      try { return window.__lyraActiveMedia ? window.__lyraActiveMedia() : (document.querySelector('audio, video') || null); }
      catch (e) { return null; }
    };
    """#

    /// Formats a seconds value for embedding in a script (finite, non-negative, millisecond precision).
    static func number(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, seconds) : 0
        return String(format: "%.3f", value)
    }

    // MARK: Loading

    public func loadPlan(trackID: String, autoPlay: Bool, startSeconds: Double, pageIsOnService: Bool) -> ServiceLoadPlan {
        guard service.isValidTrackID(trackID) else { return .script("void 0") }
        let script = loadScript(trackID: trackID, autoPlay: autoPlay, startSeconds: startSeconds)
        // Already on music.apple.com: MusicKit is live in the page, so use the player API directly
        // (the script waits for it for up to ~10 s, covering a page that is still starting).
        if pageIsOnService { return .script(script) }
        // Otherwise load the song page (library "i." IDs have no public page: any player page will do,
        // MusicKit is configured on all of them) and run the same script once it has finished loading.
        let url = service.trackURL(id: trackID) ?? service.homeURL
        return .navigate(url: url, afterLoadScript: script)
    }

    /// Queues the song through MusicKit and leaves it paused at `start` unless `autoPlay`.
    /// Order of attempts: `setQueue({ song })`, `setQueue({ songs: [id] })` (library IDs), then, on a
    /// public song page only, a DOM click on the page's own Play button.
    func loadScript(trackID: String, autoPlay: Bool, startSeconds: Double) -> String {
        """
        (() => {
          \(Self.prelude)
          const ID = \(ServiceAdapterJS.literal(trackID));
          const AUTOPLAY = \(autoPlay ? "true" : "false");
          const START = \(Self.number(startSeconds));
          // A newer load supersedes this one (the polling below can outlive a track change).
          const token = (window.__lyraLoadToken = (window.__lyraLoadToken || 0) + 1);
          const stale = () => window.__lyraLoadToken !== token;
          const waitFor = async (fn, ms) => {
            const end = Date.now() + ms;
            for (;;) {
              try { const v = fn(); if (v) return v; } catch (e) {}
              if (Date.now() >= end) return null;
              await sleep(150);
            }
          };

          const viaPlayer = async (mk) => {
            try { mk.volume = 1; } catch (e) {}
            let queued = false;
            for (const descriptor of [{ song: ID }, { songs: [ID] }]) {
              try { await mk.setQueue(Object.assign({ startPlaying: false }, descriptor)); queued = true; break; } catch (e) {}
            }
            if (!queued || stale()) return false;
            if (START > 0) {
              // Seeking an item that has not started may be ignored: verify, and only then play-seek-pause.
              try { await mk.seekToTime(START); } catch (e) {}
              const near = () => Math.abs((Number(mk.currentPlaybackTime) || 0) - START) < 1.5;
              if (!near() && !stale()) {
                try {
                  await mk.play();
                  await waitFor(() => mk.isPlaying || (Number(mk.currentPlaybackTime) || 0) > 0, 4000);
                  await mk.seekToTime(START);
                } catch (e) {}
                if (!AUTOPLAY) { try { await mk.pause(); } catch (e) {} }
              }
            }
            if (AUTOPLAY && !mk.isPlaying) {
              try { await mk.play(); } catch (e) { return false; }
            }
            return true;
          };

          const playButton = () => Array.from(document.querySelectorAll('button')).find(b =>
            !b.closest('amp-chrome-player, [class*="chrome-player"], [class*="player-bar"], footer') &&
            /^play\\b/i.test((b.getAttribute('aria-label') || b.textContent || '').trim()));

          const viaDOM = async () => {
            if (!/^\\d+$/.test(ID)) return;                       // library IDs have no song page
            const button = await waitFor(playButton, 6000);
            if (!button || stale()) return;
            button.click();
            if (AUTOPLAY && START <= 0) return;
            const element = await waitFor(() => { const v = media(); return v && v.currentTime > 0 ? v : null; }, 6000);
            if (!element || stale()) return;
            if (START > 0) { try { element.currentTime = START; } catch (e) {} }
            if (!AUTOPLAY) { try { element.pause(); } catch (e) {} }
          };

          (async () => {
            // Prefer an authorized instance (the page authorizes shortly after it starts); after the
            // wait, take whatever instance exists.
            const mk = (await waitFor(() => { const m = getMK(); return m && m.isAuthorized ? m : null; }, 10000)) || getMK();
            if (stale()) return;
            if (mk && await viaPlayer(mk)) return;
            if (stale()) return;
            await viaDOM();
          })().catch(() => {});
          return true;
        })()
        """
    }

    // MARK: Transport

    public var playScript: String {
        """
        (() => {
          \(Self.prelude)
          const mk = getMK();
          if (mk && mk.nowPlayingItem && typeof mk.play === 'function') {
            try { const r = mk.play(); if (r && r.catch) r.catch(() => {}); return true; } catch (e) {}
          }
          const v = media();
          if (v) { try { const r = v.play(); if (r && r.catch) r.catch(() => {}); return true; } catch (e) {} }
          return false;
        })()
        """
    }

    public var pauseScript: String {
        """
        (() => {
          \(Self.prelude)
          const mk = getMK();
          if (mk && mk.nowPlayingItem && typeof mk.pause === 'function') {
            try { const r = mk.pause(); if (r && r.catch) r.catch(() => {}); return true; } catch (e) {}
          }
          const v = media();
          if (v) { try { v.pause(); return true; } catch (e) {} }
          return false;
        })()
        """
    }

    /// Seeks through MusicKit's `seekToTime` (the service's own path); the media element's `currentTime`
    /// is only the fallback when no player API exists.
    public func seekScript(seconds: Double) -> String {
        """
        (() => {
          \(Self.prelude)
          const t = \(Self.number(seconds));
          const mk = getMK();
          if (mk && mk.nowPlayingItem && typeof mk.seekToTime === 'function') {
            try { const r = mk.seekToTime(t); if (r && r.catch) r.catch(() => {}); return true; } catch (e) {}
          }
          const v = media();
          if (v) { try { v.currentTime = t; return true; } catch (e) {} }
          return false;
        })()
        """
    }

    // MARK: Queries

    /// `{ title, artist, artworkURL, trackID, duration }`: Media Session first, then MusicKit's now-playing item.
    public var metadataScript: String {
        """
        (() => {
          \(Self.prelude)
          const out = { title: '', artist: '', artworkURL: null, trackID: null, duration: null };
          const idOK = s => /^(\\d{1,12}|i\\.[A-Za-z0-9]{6,40})$/.test(String(s || ''));
          const https = u => (typeof u === 'string' && u.indexOf('https://') === 0) ? u : null;
          const bestArt = list => {
            let best = null, bestSize = -1;
            for (const a of (list || [])) {
              const size = parseInt(String(a.sizes || '').split('x')[0], 10) || 0;
              if (https(a.src) && size >= bestSize) { best = a.src; bestSize = size; }
            }
            return best;
          };
          try {
            const m = navigator.mediaSession && navigator.mediaSession.metadata;
            if (m) { out.title = m.title || ''; out.artist = m.artist || ''; out.artworkURL = bestArt(m.artwork); }
          } catch (e) {}
          let item = null;
          const mk = getMK();
          try { item = mk && mk.nowPlayingItem; } catch (e) {}
          if (item) {
            const a = item.attributes || {};
            if (!out.title) out.title = a.name || item.title || '';
            if (!out.artist) out.artist = a.artistName || item.artistName || '';
            if (!out.artworkURL) {
              const template = (a.artwork && a.artwork.url) || (item.artwork && item.artwork.url) || '';
              out.artworkURL = https(String(template).replace(/\\{w\\}/g, '600').replace(/\\{h\\}/g, '600')
                                                      .replace(/\\{c\\}/g, 'bb').replace(/\\{f\\}/g, 'jpg'));
            }
            if (idOK(item.id)) out.trackID = String(item.id);
            else if (a.playParams && idOK(a.playParams.id)) out.trackID = String(a.playParams.id);
          }
          const v = media();
          if (v && isFinite(v.duration) && v.duration > 0) out.duration = v.duration;
          else if (mk && isFinite(mk.currentPlaybackDuration) && mk.currentPlaybackDuration > 0) out.duration = mk.currentPlaybackDuration;
          else if (item && item.attributes && item.attributes.durationInMillis > 0) out.duration = item.attributes.durationInMillis / 1000;
          return JSON.stringify(out);
        })()
        """
    }

    /// MusicKit's `isAuthorized` when the instance exists; otherwise the page must have rendered its
    /// navigation and show no "Sign In" control. (Before the page renders this is `false`: unknown = not signed in.)
    public var signedInScript: String {
        """
        (() => {
          \(Self.prelude)
          const mk = getMK();
          if (mk && typeof mk.isAuthorized === 'boolean') return mk.isAuthorized;
          if (!document.querySelector('nav, [class*="navigation"], amp-chrome-player')) return false;
          const signIn = Array.from(document.querySelectorAll('button, a')).some(e =>
            /^(sign in|log in)$/i.test((e.textContent || '').trim()) ||
            /sign-?in/i.test(e.getAttribute('data-testid') || '') || /sign-?in/i.test(e.className && e.className.toString ? e.className.toString() : ''));
          return !signIn;
        })()
        """
    }

    /// Without a sign-in Apple Music plays the first 30 seconds of a song.
    public var signedOutScript: String {
        """
        (() => {
          \(Self.prelude)
          const mk = getMK();
          return mk && mk.isAuthorized === false ? 'preview' : '';
        })()
        """
    }

    /// `{ ok, code, detail }` with stable codes: `ok`, `no-musickit`, `no-player-instance`, `no-player-api` (incomplete instance),
    /// `no-media` (no tracked audio element), `not-signed-in` (nothing loaded, MusicKit unauthorized),
    /// `no-metadata` (neither Media Session nor now-playing item has a title).
    public var selfTestScript: String {
        """
        (() => {
          \(Self.prelude)
          const done = (ok, code, detail) => JSON.stringify({ ok, code, detail });
          const mk = getMK();
          if (!window.MusicKit) return done(false, 'no-musickit', 'the page has no MusicKit global');
          if (!mk) return done(false, 'no-player-instance', 'MusicKit has no configured instance');
          if (typeof mk.setQueue !== 'function' || typeof mk.seekToTime !== 'function') {
            return done(false, 'no-player-api', 'the MusicKit instance lacks setQueue / seekToTime');
          }
          if (!media()) return done(false, 'no-media', 'no audio element has been created by the page');
          let title = '';
          try { const m = navigator.mediaSession && navigator.mediaSession.metadata; title = (m && m.title) || ''; } catch (e) {}
          try { if (!title && mk.nowPlayingItem) title = (mk.nowPlayingItem.attributes && mk.nowPlayingItem.attributes.name) || mk.nowPlayingItem.title || ''; } catch (e) {}
          if (!title) {
            // Nothing queued and no authorized user: the load failed because nobody is signed in.
            let authorized = true;
            try { authorized = mk.isAuthorized !== false; } catch (e) {}
            if (!authorized) return done(false, 'not-signed-in', 'MusicKit is not authorized');
            return done(false, 'no-metadata', 'no title in Media Session or MusicKit');
          }
          return done(true, 'ok', '');
        })()
        """
    }
}
