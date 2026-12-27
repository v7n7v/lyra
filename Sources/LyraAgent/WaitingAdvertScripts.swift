import Foundation
import LyraCore

/// What the deck's page runs for `WaitingAdvert`. A silent page keeps reading back the volume it set itself, so that it
/// never remembers "muted" as the listener's wish.
enum WaitingAdvertScripts {
    /// The page opens with an advert, and nothing of it has played yet.
    static let isDue = """
    (() => { try {
      const p = document.getElementById('movie_player');
      if (!p || p.getPlayerState() !== -1) return false;
      return ((p.getPlayerResponse() || {}).adPlacements || []).some((a) =>
        ((((a || {}).adPlacementRenderer || {}).config || {}).adPlacementConfig || {}).kind === 'AD_PLACEMENT_KIND_START');
    } catch (_) { return false; } })()
    """

    private static let media = "document.querySelector('#movie_player video, video.html5-main-video, video')"

    private static let quieten = """
      const own = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted');
      document.querySelectorAll('video').forEach((el) => {
        if (!el.__lyraQuiet) {
          const quiet = el.__lyraQuiet = { wanted: own.get.call(el) };
          Object.defineProperty(el, 'muted', { configurable: true, enumerable: true,
            get() { return quiet.wanted; }, set(on) { quiet.wanted = !!on; } });
        }
        if (!own.get.call(el)) own.set.call(el, true);
      });
    """

    /// Whatever players the page has by now, none of them is heard.
    static let staySilent = "(() => { \(quieten) })();"

    /// Silent, and on it goes.
    static let play = """
    (() => {
      \(quieten)
      const p = document.getElementById('movie_player'), v = \(media);
      // The song's start position was set before anything had loaded: the advert does not begin there, but at its start.
      if (v && !window.__lyraAdvertBegan) { window.__lyraAdvertBegan = true; if (v.currentTime > 0) v.currentTime = 0; }
      if (p && typeof p.playVideo === 'function') p.playVideo();
      if (v && v.paused) v.play().catch(() => {});
    })();
    """

    /// Still silent, and back to the start of the song.
    static func hold(at seconds: Double) -> String {
        """
        (() => {
          \(quieten)
          const p = document.getElementById('movie_player'), v = \(media), start = \(max(0, seconds));
          if (p && typeof p.pauseVideo === 'function') p.pauseVideo();
          document.querySelectorAll('video, audio').forEach((el) => { try { el.pause(); } catch (_) {} });
          if (v && Math.abs(v.currentTime - start) > 0.05) { try { v.currentTime = start; } catch (_) {} }
        })();
        """
    }

    /// The page may be heard again, just as loud as it wants to be.
    static let release = """
    (() => {
      const own = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted');
      document.querySelectorAll('video').forEach((el) => {
        const quiet = el.__lyraQuiet;
        if (!quiet) return;
        delete el.__lyraQuiet;
        delete el.muted;
        own.set.call(el, quiet.wanted);
      });
    })();
    """
}
