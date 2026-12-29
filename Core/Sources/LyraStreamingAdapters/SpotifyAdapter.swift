import Foundation
import LyraCore

// Phase D: Spotify (open.spotify.com) page automation. Owner: S2.
//
// What the live test established (docs/research/apple-music-integration.md): the web player plays
// through a <video> element that is NEVER attached to the DOM (only the document-start media tracker,
// `window.__lyraActiveMedia()`, finds it), the stream is encrypted (EME/MSE), and
// `navigator.mediaSession.metadata` carries title and artist. Spotify has no public in-page player API,
// so the adapter drives the page's own controls, which Spotify marks with `data-testid` attributes.
// Every selector has fallbacks and lives only in this file.
//
// Design choices (flagged for live verification):
//  - Load: navigate to /track/<id>, wait for the track page's big Play button and click it. A track is
//    only "loaded" by playing it, so a cued (not autoPlay) load plays, verifies, and pauses straight
//    away through the now-playing bar (the helper core also enforces a cue guard).
//  - Play/pause: the now-playing bar's play/pause button, with the media element as the fallback.
//  - Seek: NOT `currentTime` on the encrypted MSE element (that can stall Spotify's player). The script
//    clicks the now-playing progress bar at the position computed from the duration, then reads the
//    position back and corrects up to two times. Only when the page has no progress bar at all (so no
//    service path exists) does it fall back to `currentTime`.
//  - Fire-and-forget scripts return `true` synchronously (the helper cannot await a Promise);
//    query scripts return JSON text or a boolean synchronously.
//  - Nothing here logs, stores or reads cookies, tokens or web storage.
public struct SpotifyAdapter: ServiceAdapter {
    public init() {}
    public var service: StreamingService { .spotify }

    // MARK: Shared script fragments

    /// DOM helpers shared by every script: selectors for the now-playing bar and its controls.
    static let prelude = #"""
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const q = (sel, root) => { try { return (root || document).querySelector(sel); } catch (e) { return null; } };
    const media = () => {
      try { return window.__lyraActiveMedia ? window.__lyraActiveMedia() : (document.querySelector('audio, video') || null); }
      catch (e) { return null; }
    };
    const clock = s => {
      const m = String(s || '').trim().match(/^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})$/);
      return m ? parseInt(m[1] || '0', 10) * 3600 + parseInt(m[2], 10) * 60 + parseInt(m[3], 10) : null;
    };
    const nowBar = () => q('[data-testid="now-playing-bar"]') || q('footer');
    const npButton = () => {
      const bar = nowBar();
      if (!bar) return null;
      return q('[data-testid="control-button-playpause"]', bar) || q('[data-testid="control-button-pause"]', bar) ||
             q('[data-testid="control-button-play"]', bar);
    };
    // The button is a toggle: its label / test id names the action it would perform.
    const btnIsPlaying = b => !!b && (/pause/i.test(b.getAttribute('aria-label') || '') || (b.getAttribute('data-testid') || '') === 'control-button-pause');
    const isPlaying = () => {
      const v = media();
      if (v && !v.paused && !v.ended) return true;
      return btnIsPlaying(npButton());
    };
    """#

    /// Formats a seconds value for embedding in a script (finite, non-negative, millisecond precision).
    static func number(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, seconds) : 0
        return String(format: "%.3f", value)
    }

    /// The seek routine (progress-bar click with read-back), shared by the load script and `seekScript`.
    /// Defines `seekTo(target) -> Promise<Bool>`; needs `prelude`.
    static let seekRoutine = #"""
    const seekTo = async (target) => {
      const bar = () => q('[data-testid="progress-bar"]') || q('[data-testid="playback-progressbar"]');
      const duration = () => {
        const v = media();
        if (v && isFinite(v.duration) && v.duration > 0) return v.duration;
        const el = q('[data-testid="playback-duration"]');
        const c = el ? clock(el.textContent) : null;
        return c && c > 0 ? c : 0;
      };
      const position = () => {
        const v = media();
        if (v && isFinite(v.currentTime)) return v.currentTime;
        const el = q('[data-testid="playback-position"]');
        const c = el ? clock(el.textContent) : null;
        return c === null ? 0 : c;
      };
      // Wait for the bar and the duration (a freshly started track reports them a moment later).
      let el = null, total = 0;
      for (let i = 0; i < 25 && !(el && total); i++) { el = bar(); total = duration(); if (!(el && total)) await sleep(160); }
      if (!el) {
        // No progress bar on the page = no service path to seek with: last resort, the media element.
        const v = media();
        if (v) { try { v.currentTime = target; return true; } catch (e) {} }
        return false;
      }
      if (!total) return false;
      const clickAt = frac => {
        const r = el.getBoundingClientRect();
        if (!r.width) return false;
        const x = r.left + r.width * Math.min(1, Math.max(0, frac));
        const y = r.top + r.height / 2;
        const targetEl = document.elementFromPoint(x, y) || el;
        const base = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, button: 0, view: window };
        const fire = (type, Ctor, extra) => targetEl.dispatchEvent(new Ctor(type, Object.assign({}, base, extra)));
        fire('pointerdown', PointerEvent, { pointerId: 1, pointerType: 'mouse', isPrimary: true, buttons: 1 });
        fire('mousedown', MouseEvent, { buttons: 1 });
        fire('pointerup', PointerEvent, { pointerId: 1, pointerType: 'mouse', isPrimary: true, buttons: 0 });
        fire('mouseup', MouseEvent, { buttons: 0 });
        fire('click', MouseEvent, { buttons: 0 });
        return true;
      };
      let frac = target / total;
      for (let attempt = 0; attempt < 3; attempt++) {
        if (!clickAt(frac)) return false;
        await sleep(700);
        const p = position();
        if (Math.abs(p - target) <= 2.5) return true;       // playing on, so allow the elapsed 0.7 s
        frac += (target - p) / total;                        // correct by the observed error
      }
      return false;
    };
    """#

    // MARK: Loading

    public func loadPlan(trackID: String, autoPlay: Bool, startSeconds: Double, pageIsOnService: Bool) -> ServiceLoadPlan {
        // Spotify offers no in-page "load this track" API, so a load is always a navigation to the track
        // page followed by a press of its Play control.
        guard let url = service.trackURL(id: trackID) else { return .script("void 0") }
        return .navigate(url: url, afterLoadScript: afterLoadScript(trackID: trackID, autoPlay: autoPlay, startSeconds: startSeconds))
    }

    /// Runs on the track page after it loads. The script presses only the track page's own Play button
    /// (never the now-playing bar's, which would resume whatever was last playing); the track ID is used
    /// as a guard so it does nothing if the page ended up somewhere else (a login redirect, a newer load).
    func afterLoadScript(trackID: String, autoPlay: Bool, startSeconds: Double) -> String {
        """
        (() => {
          \(Self.prelude)
          \(Self.seekRoutine)
          const ID = \(ServiceAdapterJS.literal(trackID));
          if (location.pathname.indexOf('/track/' + ID) < 0) return false;
          const AUTOPLAY = \(autoPlay ? "true" : "false");
          const START = \(Self.number(startSeconds));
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

          // The track page's big Play button: skip anything inside the now-playing bar, and never fall back
          // to "Play <other track>" row buttons (that could start the wrong song).
          const pagePlayButton = () => {
            const selectors = [
              '[data-testid="action-bar-row"] [data-testid="play-button"]',
              'main [data-testid="play-button"]',
              '[data-testid="play-button"]',
              'main button[aria-label="Play"]'
            ];
            for (const s of selectors) {
              for (const b of document.querySelectorAll(s)) {
                if (b.closest('[data-testid="now-playing-bar"], footer') || b.disabled) continue;
                return b;
              }
            }
            return null;
          };

          // The web player registers itself as a Spotify device a few seconds after load, so an early click
          // can be swallowed: retry up to three times, verifying that playback really started.
          const startPlayback = async () => {
            for (let attempt = 0; attempt < 3 && !stale(); attempt++) {
              const b = await waitFor(pagePlayButton, attempt === 0 ? 10000 : 3000);
              if (!b || stale()) continue;
              if (isPlaying()) return true;
              b.click();
              if (await waitFor(isPlaying, 4500)) return true;
            }
            return false;
          };

          const pausePlayback = async () => {
            const b = npButton();
            if (btnIsPlaying(b)) { try { b.click(); } catch (e) {} }
            if (await waitFor(() => !isPlaying(), 2000)) return;
            const v = media();
            if (v) { try { v.pause(); } catch (e) {} }
          };

          (async () => {
            if (!(await startPlayback()) || stale()) return;
            if (START > 0) { try { await seekTo(START); } catch (e) {} }
            if (!AUTOPLAY && !stale()) await pausePlayback();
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
          const b = npButton();
          if (b && !b.disabled) { if (!btnIsPlaying(b)) b.click(); return true; }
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
          const b = npButton();
          if (b && !b.disabled) {
            if (btnIsPlaying(b)) b.click();
            // Belt and braces: if the element is still running a moment later, pause it directly.
            setTimeout(() => { const v = media(); if (v && !v.paused && !btnIsPlaying(npButton())) { try { v.pause(); } catch (e) {} } }, 350);
            return true;
          }
          const v = media();
          if (v) { try { v.pause(); return true; } catch (e) {} }
          return false;
        })()
        """
    }

    /// Seeks by clicking the now-playing progress bar (see the file header); asynchronous, returns `true`.
    public func seekScript(seconds: Double) -> String {
        """
        (() => {
          \(Self.prelude)
          \(Self.seekRoutine)
          const token = (window.__lyraSeekToken = (window.__lyraSeekToken || 0) + 1);
          // Only the newest seek runs its read-back loop to completion; an older one just ends.
          Promise.resolve().then(() => token === window.__lyraSeekToken ? seekTo(\(Self.number(seconds))) : false).catch(() => {});
          return true;
        })()
        """
    }

    // MARK: Queries

    /// `{ title, artist, artworkURL, trackID, duration }`: Media Session first, then the now-playing widget.
    public var metadataScript: String {
        """
        (() => {
          \(Self.prelude)
          const out = { title: '', artist: '', artworkURL: null, trackID: null, duration: null };
          const https = u => (typeof u === 'string' && u.indexOf('https://') === 0) ? u : null;
          const text = el => (el && (el.textContent || '').trim()) || '';
          try {
            const m = navigator.mediaSession && navigator.mediaSession.metadata;
            if (m) {
              out.title = m.title || '';
              out.artist = m.artist || '';
              let best = null, bestSize = -1;
              for (const a of (m.artwork || [])) {
                const size = parseInt(String(a.sizes || '').split('x')[0], 10) || 0;
                if (https(a.src) && size >= bestSize) { best = a.src; bestSize = size; }
              }
              out.artworkURL = best;
            }
          } catch (e) {}
          const widget = q('[data-testid="now-playing-widget"]') || nowBar();
          if (widget) {
            const link = q('[data-testid="context-item-link"]', widget) || q('a[href*="/track/"]', widget);
            if (!out.title) out.title = text(link);
            if (!out.artist) {
              const names = [];
              widget.querySelectorAll('[data-testid="context-item-info-artist"], a[href*="/artist/"]').forEach(a => {
                const t = text(a); if (t && names.indexOf(t) < 0) names.push(t);
              });
              out.artist = names.join(', ');
            }
            if (!out.artworkURL) {
              const img = q('[data-testid="cover-art-image"]', widget) || q('img', widget);
              out.artworkURL = https(img && img.src);
            }
            // Only a /track/ link names the playing track; anything else (album, playlist) is ignored.
            const href = link && link.getAttribute ? (link.getAttribute('href') || '') : '';
            const idMatch = /\\/track\\/([A-Za-z0-9]{22})(?![A-Za-z0-9])/.exec(href);
            if (idMatch) out.trackID = idMatch[1];
          }
          const v = media();
          if (v && isFinite(v.duration) && v.duration > 0) out.duration = v.duration;
          else { const c = clock(text(q('[data-testid="playback-duration"]'))); if (c) out.duration = c; }
          return JSON.stringify(out);
        })()
        """
    }

    /// Signed in = the account widget is present (it replaces the "Log in" button). Before the page has
    /// rendered, neither exists and the answer is `false` (unknown = not signed in).
    public var signedInScript: String {
        """
        (() => {
          \(Self.prelude)
          if (q('[data-testid="login-button"], [data-testid="signup-button"]')) return false;
          return !!q('[data-testid="user-widget-link"], [data-testid="user-widget-name"], button[data-testid="user-widget-link"]');
        })()
        """
    }

    /// Without a sign-in Spotify shows its "Log in" button and plays nothing.
    public var signedOutScript: String {
        """
        (() => {
          \(Self.prelude)
          return q('[data-testid="login-button"], [data-testid="signup-button"]') ? 'signed-out' : '';
        })()
        """
    }

    /// `{ ok, code, detail }` with stable codes: `ok`, `no-media` (no tracked media element),
    /// `no-controls` (no now-playing bar / progress bar to drive), `no-metadata` (no title anywhere).
    public var selfTestScript: String {
        """
        (() => {
          \(Self.prelude)
          const done = (ok, code, detail) => JSON.stringify({ ok, code, detail });
          if (!media()) return done(false, 'no-media', 'no media element has been created by the page');
          if (!npButton() || !(q('[data-testid="progress-bar"]') || q('[data-testid="playback-progressbar"]'))) {
            return done(false, 'no-controls', 'now-playing bar controls not found');
          }
          let title = '';
          try { const m = navigator.mediaSession && navigator.mediaSession.metadata; title = (m && m.title) || ''; } catch (e) {}
          if (!title) { const l = q('[data-testid="context-item-link"]'); title = l ? (l.textContent || '').trim() : ''; }
          if (!title) return done(false, 'no-metadata', 'no title in Media Session or the now-playing widget');
          return done(true, 'ok', '');
        })()
        """
    }
}
