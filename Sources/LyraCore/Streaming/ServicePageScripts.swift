import Foundation

// Phase D shared contract (orchestrator scaffold). Owner of the implementation: S2. Consumer: S3.
//
// Library page scripts: JavaScript injected (document end, main frame) into the Library's web view for
// a service's player page. They add Lyra's in-page affordances (Load to A / Load to B, Add to Queue,
// drag to a deck) and the "Queue Playlist" scraper, and talk to the app ONLY through
// `window.webkit.messageHandlers.lyra.postMessage(body)` with these bodies:
//
//   { action: "load", deck: "A" | "B", trackID: String, title: String, artist: String,
//     artworkURL: String | null, autoPlay: Bool | undefined }
//   { action: "queueItems", source: String,             // playlist / album name, shown in the status line
//     items: [ { trackID: String, title: String, artist: String,
//                durationSeconds: Number | null, artworkURL: String | null } ] }
//   { action: "dragStart", title: String }   { action: "dragEnd" }
//   { action: "copyLink", url: String }
//
// `trackID` is the service's own ID (no key prefix). The app accepts messages only from
// `service.playerOrigins` main frames and validates every field (see StreamImportParser).
// The app starts the playlist scrape by evaluating `window.__lyraQueuePlaylist && window.__lyraQueuePlaylist()`;
// the page answers with one "queueItems" message, or none when the page shows no playlist/album.
// YouTube Music keeps its existing script in LibraryDrawerView (not moved in Phase D).

public enum ServicePageScripts {
    /// The Library page script for `service`, or nil when the service has none yet.
    public static func libraryScript(for service: StreamingService) -> String? {
        switch service {
        case .youtubeMusic: return nil          // existing script stays in LibraryDrawerView
        case .appleMusic, .spotify: return nil  // S2
        }
    }
}
