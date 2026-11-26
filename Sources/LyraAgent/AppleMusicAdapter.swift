import Foundation
import LyraCore

// Phase D stub (orchestrator scaffold). Owner: S2. Replace the generic element-based scripts
// with this service's page automation; keep the type name and conformance.
public struct AppleMusicAdapter: ServiceAdapter {
    public init() {}
    public var service: StreamingService { .appleMusic }

    public func loadPlan(trackID: String, autoPlay: Bool, startSeconds: Double, pageIsOnService: Bool) -> ServiceLoadPlan {
        guard let url = service.trackURL(id: trackID) else { return .script("void 0") }
        return .navigate(url: url, afterLoadScript: nil)
    }

    public var playScript: String { "(() => { const v = window.__lyraActiveMedia && window.__lyraActiveMedia(); if (v) v.play(); })()" }
    public var pauseScript: String { "(() => { const v = window.__lyraActiveMedia && window.__lyraActiveMedia(); if (v) v.pause(); })()" }
    public func seekScript(seconds: Double) -> String {
        "(() => { const v = window.__lyraActiveMedia && window.__lyraActiveMedia(); if (v) v.currentTime = \(max(0, seconds)); })()"
    }

    public var metadataScript: String {
        """
        (() => {
          const m = navigator.mediaSession && navigator.mediaSession.metadata;
          const v = window.__lyraActiveMedia && window.__lyraActiveMedia();
          const art = m && m.artwork && m.artwork.length ? m.artwork[m.artwork.length - 1].src : null;
          return JSON.stringify({ title: m ? m.title : '', artist: m ? m.artist : '', artworkURL: art,
                                  trackID: null, duration: v && isFinite(v.duration) ? v.duration : null });
        })()
        """
    }

    public var signedInScript: String { "false" }

    public var selfTestScript: String {
        "JSON.stringify({ ok: !!(window.__lyraActiveMedia && window.__lyraActiveMedia()), code: 'stub', detail: '' })"
    }
}
