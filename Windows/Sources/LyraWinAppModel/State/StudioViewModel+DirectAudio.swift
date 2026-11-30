import Foundation
import LyraCore
import LyraWinAudio

// Windows only: streaming players that play OUTSIDE Lyra's mixer, and the other deck-helper health rules.
//
// Spotify and Apple Music play protected media (EME). A media element source gives silence for it, so the page
// cannot be tapped in-page like YouTube Music, and Windows has no way to take the player's sound away from the
// speakers while also capturing it: the old route (move the element to a second muted render endpoint with
// `setSinkId`) cannot work because WebView2 denies the media permission, so the page never learns device labels.
// Capturing the player with process loopback anyway made it audible twice (directly and through the mixer).
//
// So the honest behaviour: a deck whose page reports protected media (`DirectAudioDecks`) is NOT captured (see
// ProcessTapCapture+Windows), plays directly, and says so on the deck. Its faders, EQ, filter and effects do not
// apply, and neither does the crossfader. The Mac already marks these services (`StreamingService.exclusiveStreaming`,
// which also makes same-service pairs "no overlap": a cut or an echo out, never a blend); on Windows that same
// set is also the "mixer bypass" set. Autopilot and the AI DJ never beat-match into or out of such a deck:
//  - `beatMatchStreamingIncoming` is forced off while a deck is direct or the next queued track is from such a
//    service (the shared controller then plans a tempo-agnostic cut/echo/wash for streaming incoming tracks);
//  - a direct deck has no live beat estimate (`liveBeat` is nil: nothing is captured), so the controller never has a
//    grid for it as the outgoing side either, and plans its grid-less fallback.
extension StudioViewModel {
    /// The line shown on a deck whose player plays outside the mixer.
    func directAudioMessage(for deck: DeckID) -> String {
        let name = deckState(deck).track?.source.streamingService?.displayName ?? "This service"
        return "\(name) plays outside Lyra's mixer on Windows — faders and effects don't apply"
    }

    /// Keeps `deckAdapterStatus` (the per-deck status line every console already shows) in step with the capture's
    /// verdict, and the beat-match policy. Called from the telemetry tick; cheap when nothing changed.
    func refreshDirectAudioNotices() {
        for deck in DeckID.allCases {
            let direct = !deckState(deck).isLocalMode && DirectAudioDecks.isDirect(deck)
            if direct {
                let message = directAudioMessage(for: deck)
                if deckAdapterStatus[deck] != message { deckAdapterStatus[deck] = message }
                if directAudioNotices.insert(deck).inserted { statusMessage = "Deck \(deck.rawValue): \(message)" }
            } else if directAudioNotices.remove(deck) != nil {
                deckAdapterStatus[deck] = nil
            }
        }
        applyBeatMatchPolicy()
    }

    /// True while a deck plays outside the mixer, or the next queued track is from a service that does.
    var mixerBypassInPlay: Bool {
        if DeckID.allCases.contains(where: { !deckState($0).isLocalMode && DirectAudioDecks.isDirect($0) }) { return true }
        return autopilot.nextItem?.source.service?.exclusiveStreaming == true
    }

    /// The effective `beatMatchStreamingIncoming`: what the AI DJ asked for, unless a deck bypasses the mixer.
    func applyBeatMatchPolicy() {
        let effective = beatMatchStreamsRequested && !mixerBypassInPlay
        if autopilot.beatMatchStreamingIncoming != effective { autopilot.beatMatchStreamingIncoming = effective }
    }

    /// A deck's tap is alive when it runs and the helper's ROOT process is alive. The descendants (the web view's
    /// browser, GPU and audio processes) come and go by themselves and the capture follows them, so requiring all of
    /// them made every web-view restart look like a dead tap and re-attached the capture over and over.
    func isTapAlive(_ deck: DeckID) -> Bool {
        guard engine.isTapActive(for: deck), !engine.tappedObjectIDs(for: deck).isEmpty,
              let root = engine.tappedPIDs(for: deck).first else { return false }
        return ProcessTree.isProcessAlive(root)
    }

    /// No WebView2 runtime: say what to do, on both decks, and do not respawn helpers.
    func reportWebView2RuntimeMissing() {
        webView2RuntimeMissing = true
        let message = "Install the Microsoft Edge WebView2 Runtime to play streaming services"
        for deck in DeckID.allCases { deckAdapterStatus[deck] = message }
        statusMessage = message
        postSystemNotice(SystemNotice(
            kind: .webView2Missing,
            title: "Streaming needs the WebView2 runtime",
            detail: "YouTube Music and the other streaming decks play through Microsoft's free WebView2 runtime. "
                + "Install it, then restart Lyra. Your own music files work without it.",
            actions: [.downloadWebView2, .dismiss]))
    }
}

extension StudioViewModel {
    /// A streaming deck's playback rate reaches the capture, whose in-page latency depends on it (31 ms at 1x, 34 ms
    /// at 2x). Called wherever the rate is sent to the helper or reported back by it; a local deck has no capture.
    func noteCaptureRate(_ deck: DeckID, _ rate: Double) {
        guard !deckState(deck).isLocalMode else { return }
        engine.setCapturePlaybackRate(rate, for: deck)
    }
}
