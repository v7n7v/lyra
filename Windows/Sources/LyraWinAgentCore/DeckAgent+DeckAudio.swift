import CLyraWinWebView
import Foundation
import LyraCore

/// Audio handling for the deck: in-page capture, the one path that puts a stream through Lyra's mixer.
/// See `DeckAudioTapScript`.
///
///  - In-page capture: the page renders to a silent gain node; the helper republishes the audio in a named
///    shared-memory ring (`Local\Lyra-DeckAudio-<A|B>-<appPID>`) that the app reads. Nothing plays directly.
///  - Protected media (EME: Spotify, Apple Music) cannot be tapped in the page (a media element source gives
///    silence), so the element plays directly on the default output. There used to be a route that moved the
///    element to a second endpoint (`setSinkId`) and muted that endpoint while process loopback captured it. It
///    cannot work: WebView2 denies the media permission, so the page never gets device labels and cannot pick
///    the endpoint, and the result was Spotify heard directly AND through the loopback. It is gone. The page
///    reports mode DRM in the ring header; the app then captures nothing (no doubled audio) and tells the user
///    the deck plays outside Lyra's mixer (see `ProcessTapCapture.directAudioDecks`). Only the crash-recovery
///    restore of an endpoint that an older build muted remains (`lyra_route_recover`).
extension DeckAgent {
    /// Creates the cross-process ring for this app process and lets the page ring feed it. Returns the
    /// document scripts to install (the tap script only when the ring exists).
    func startDeckAudio() -> [String] {
        guard let appPID, ProcessInfo.processInfo.environment["LYRA_AGENT_NO_TAP"] == nil else { return [] }
        lyra_route_recover(Self.deckLetter(deck))
        var error: Int32 = 0
        guard let audio = lyra_deckaudio_create(Self.deckLetter(deck), UInt32(appPID), &error) else {
            AgentTrace.log("deck audio ring unavailable (error \(error))")
            return []
        }
        deckAudio = audio
        host.enableDeckAudioTap(audio)
        AgentTrace.log("deck audio ring \(String(cString: lyra_deckaudio_mapping_name_of(audio)))")
        return [DeckAudioTapScript.current]
    }

    static func deckLetter(_ deck: DeckID) -> CChar {
        deck == .b ? CChar(UInt8(ascii: "B")) : CChar(UInt8(ascii: "A"))
    }

    /// Called from the playback poll (every 120 ms) with what the page reports.
    func deckAudioTick(playing: Bool) {
        guard let audio = deckAudio else { return }
        lyra_deckaudio_set_playing(audio, playing ? 1 : 0)
    }

    func stopDeckAudio() {
        if let audio = deckAudio {
            deckAudio = nil
            host.disableDeckAudioTap()
            lyra_deckaudio_destroy(audio)
        }
    }
}

/// JSON string literal for embedding a value in a script.
enum ServiceAdapterJSLiteral {
    static func string(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
