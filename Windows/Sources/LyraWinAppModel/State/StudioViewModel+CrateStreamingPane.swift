import Foundation
import LyraCore

// Mac: Views/Crate/CratePaneHeader.swift and Views/Crate/CrateStreamingPanes.swift: the non-drawing half of a
// streaming pane's header and drop zones. The web views are the Windows helper's (WebView2).

extension StudioViewModel {
    /// Below this pane width the header drops its search field (Mac: `CratePaneHeader.compactBreakpoint`).
    public nonisolated static let cratePaneCompactBreakpoint: Double = 460

    /// Whether a pane's service is signed in (YouTube Music has its own flag).
    public func isCratePaneSignedIn(_ slot: CratePaneSlot) -> Bool {
        slot.service == .youtubeMusic ? isYouTubeSignedIn : serviceSignedIn.contains(slot.service)
    }

    /// The services the pane's service menu offers to add.
    public var crateAddableServices: [StreamingService] {
        StreamingService.allCases.filter { !settings.enabledServices.contains($0) }
    }

    /// The pane search field's placeholder.
    public nonisolated static func cratePaneSearchPrompt(for service: StreamingService) -> String {
        service == .youtubeMusic ? "Search songs, artists, remixes…" : "Search \(service.displayName)…"
    }

    /// The page a pane's search field submits to (nil for an empty query).
    public nonisolated static func cratePaneSearchURL(for service: StreamingService, query: String) -> URL? {
        CrateServiceSections.searchURL(for: service, query: query)
    }

    /// "Load copied link to A / B": a YouTube video ID found in `clipboardText` loads on the deck.
    @discardableResult
    public func loadCopiedYouTubeVideo(_ clipboardText: String?, on deck: DeckID) -> Bool {
        guard let clipboardText, let videoID = Self.extractYouTubeVideoID(from: clipboardText) else { return false }
        loadYouTubeTrack(deck: deck, videoID: videoID, title: "YouTube Track", artist: "",
                         artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg", autoPlay: nil)
        return true
    }

    /// A page or link dropped from a streaming site onto a deck's drop zone.
    @discardableResult
    public func dropStreamingText(_ text: String, on deck: DeckID) -> Bool {
        handleDroppedURLOrText(deck: deck, text: text)
    }

    /// "Done" in the full crate: the status line after the shown services' logins were synced to both decks (the host
    /// runs the per-slot sync for `crateSlotsToSyncLogin`).
    public func crateLoginSyncStatusMessage() -> String {
        guard selectedLibraryTab.streamingService != nil else { return "Synced YouTube Music login to Deck A & Deck B" }
        let layout = crateStreamingLayout
        let names = layout.visibleServices.map(\.displayName).joined(separator: " & ")
        return layout.visibleServices == [.youtubeMusic]
            ? (isYouTubeSignedIn ? "YouTube Music crate updated" : "Synced YouTube Music login to Deck A & Deck B")
            : "\(names) crate updated; syncing login to Deck A & Deck B"
    }
}
