import Foundation
import LyraCore

// YouTube Music adapter (Phase D, owner S1).
//
// YouTube Music is the shipped, working path. This adapter DESCRIBES the existing page automation so the
// rest of the helper can treat every service uniformly; the helper core keeps its original YouTube cue /
// autoplay / poll logic and only borrows the play, pause and seek scripts below (verbatim from the
// pre-Phase-D helper). Do not "improve" these scripts without a live YouTube check.
public struct YouTubeAdapter: ServiceAdapter {
    public init() {}
    public var service: StreamingService { .youtubeMusic }

    /// YouTube loads by navigation to the watch page; the `t=` offset is the existing start-position hint.
    /// (The helper's own load path additionally runs its cue guard; see `DeckAgentController.loadYouTube`.)
    public func loadPlan(trackID: String, autoPlay: Bool, startSeconds: Double, pageIsOnService: Bool) -> ServiceLoadPlan {
        guard let base = service.trackURL(id: trackID) else { return .script("void 0") }
        let offset = startSeconds.isFinite ? Int(max(0, startSeconds).rounded()) : 0
        let url = offset > 0 ? URL(string: "\(base.absoluteString)&t=\(offset)s") ?? base : base
        return .navigate(url: url, afterLoadScript: nil)
    }

    /// The player API first, then the element (the page's own player resumes more reliably than `play()`).
    public var playScript: String {
        """
        (() => {
          const mp = document.getElementById('movie_player');
          if (mp && typeof mp.playVideo === 'function') { mp.playVideo(); }
          const v = document.querySelector('#movie_player video, video.html5-main-video, video');
          if (v && v.paused) { v.play().catch(() => {}); }
        })();
        """
    }

    /// Pause through the player API and every media element; if the page still reports playing 50 ms later,
    /// press its own play/pause button (YouTube Music sometimes resumes by itself).
    public var pauseScript: String {
        """
        (() => {
          const mp = document.getElementById('movie_player');
          if (mp && typeof mp.pauseVideo === 'function') { mp.pauseVideo(); }
          document.querySelectorAll('video, audio').forEach(el => {
            try { el.pause(); } catch (_) {}
          });
          setTimeout(() => {
            try {
              const mpCheck = document.getElementById('movie_player');
              const vCheck = document.querySelector('#movie_player video, video.html5-main-video, video');
              const stillPlaying = (mpCheck && typeof mpCheck.getPlayerState === 'function')
                ? (mpCheck.getPlayerState() === 1)
                : (vCheck ? !vCheck.paused : false);
              if (stillPlaying) {
                const btn = document.querySelector('ytmusic-player-bar #play-pause-button, ytmusic-player-bar tp-yt-paper-icon-button.play-pause-button');
                if (btn) btn.click();
              }
            } catch (_) {}
          }, 50);
        })();
        """
    }

    /// One look at whether the song is about to end. If so it is held there, or YouTube Music would go on to a song of its
    /// own on this deck. An advert is never held: the song after it would not start.
    ///
    /// The page also looks by itself, but while nobody sees it the browser slows its timers to about one a second, which is
    /// too seldom for the last 0.3 s. So whoever watches the page runs this with every look of theirs.
    public var endHoldScript: String {
        """
        (() => {
          if (!window.__lyraEndHold) {
            window.__lyraEndHold = () => {
              const v = document.querySelector('#movie_player video, video.html5-main-video, video');
              if (!v || v.paused || !isFinite(v.duration) || v.duration < 5) return;
              const mp = document.getElementById('movie_player');
              if (mp && mp.classList && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting'))) return;
              if (v.duration - v.currentTime >= 0.3 * Math.max(1, v.playbackRate || 1)) return;
              try { v.pause(); } catch (_) {}
              if (mp && typeof mp.pauseVideo === 'function') { try { mp.pauseVideo(); } catch (_) {} }
            };
            setInterval(window.__lyraEndHold, 100);
          }
          window.__lyraEndHold();
        })();
        """
    }

    public func seekScript(seconds: Double) -> String {
        let target = seconds.isFinite ? max(0, seconds) : 0
        // In a function of its own: the page keeps what a script declares outside one, and a second `const v` is an error,
        // so that only the first seek in a song would do anything.
        return "(() => { const v=document.querySelector('#movie_player video, video.html5-main-video, video, audio'); if(v){v.currentTime=\(target);} })();"
    }

    /// Player-bar selectors (the same ones the helper's poll uses), falling back to the page title.
    public var metadataScript: String {
        """
        (() => {
          const titleEl = document.querySelector(
            'ytmusic-player-bar .title, ytmusic-player-bar .title.ytmusic-player-bar, .title.ytmusic-player-bar');
          const artistEl = document.querySelector(
            'ytmusic-player-bar .byline a, ytmusic-player-bar .byline, .byline.ytmusic-player-bar a');
          const artworkEl = document.querySelector(
            'ytmusic-player-bar img#song-image, ytmusic-player-bar .image img, ytmusic-player-bar img');
          let id = null;
          try { id = new URL(window.location.href).searchParams.get('v'); } catch (e) {}
          let title = titleEl && titleEl.textContent ? titleEl.textContent.trim() : '';
          if (!title && document.title) {
            title = document.title.replace(/ - YouTube Music$/, '').trim();
            if (title === 'YouTube Music') title = '';
          }
          const v = window.__lyraActiveMedia && window.__lyraActiveMedia();
          return JSON.stringify({
            title: title,
            artist: artistEl && artistEl.textContent ? artistEl.textContent.trim() : '',
            artworkURL: artworkEl ? (artworkEl.src || null) : null,
            trackID: id,
            duration: v && isFinite(v.duration) && v.duration > 0 ? v.duration : null
          });
        })()
        """
    }

    /// Heuristic (needs a live check): signed in when the account button exists and no "Sign in" link does.
    public var signedInScript: String {
        """
        (() => {
          const signIn = document.querySelector('ytmusic-nav-bar a[href*="ServiceLogin"], ytmusic-nav-bar a.sign-in-link, a.sign-in-link');
          const account = document.querySelector('ytmusic-settings-button, ytmusic-nav-bar #avatar-btn');
          return !signIn && !!account;
        })()
        """
    }

    public var selfTestScript: String {
        """
        (() => {
          const mp = document.getElementById('movie_player');
          const v = document.querySelector('#movie_player video, video.html5-main-video, video')
            || (window.__lyraActiveMedia && window.__lyraActiveMedia());
          if (!v && !mp) return JSON.stringify({ ok: false, code: 'no-media', detail: 'no player or media element' });
          return JSON.stringify({ ok: true, code: 'ok', detail: '' });
        })()
        """
    }
}
