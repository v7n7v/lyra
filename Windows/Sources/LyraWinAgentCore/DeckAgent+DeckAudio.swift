import CLyraWinWebView
import Foundation
import LyraCore

/// Audio handling for the deck: in-page capture (the primary path) and, for services whose media cannot be
/// tapped in the page (DRM), routing of the direct audio to a second endpoint. See `DeckAudioTapScript`.
///
/// The goal on both paths is the Mac's: the stream reaches the deck only through Lyra's engine.
///  - In-page capture: the page renders to a silent gain node; the helper republishes the audio in a named
///    shared-memory ring (`Local\Lyra-DeckAudio-<A|B>-<appPID>`) that the app reads. Nothing plays directly.
///  - Direct audio (EME media gives silence through a media element source, so the element plays normally and
///    the app captures it with process loopback, which sits AFTER the session volume and so cannot also mute
///    it): when the system has a second active render endpoint that is not Lyra's master (or cue) output,
///    the media element is moved to it with `setSinkId` and that endpoint is muted with `IAudioEndpointVolume`
///    while the deck is tapped (process loopback captures ahead of the endpoint volume). The endpoint is
///    restored on release, on exit and, via a marker file, after a crash. With no second endpoint the helper
///    reports an `error` event (`stream:direct-audio:...`) instead of silently double-playing.
final class DirectAudioRoute {
    enum State: Equatable {
        case idle
        /// The sink / mute work is under way (script round trip).
        case engaging
        case routed(endpointName: String)
        /// No second endpoint (or it could not be used): the warning was sent.
        case unavailable(reason: String)
    }
    var state: State = .idle
    var mute: OpaquePointer?
    var warnedReason: String?
    var lastAttempt: Date = .distantPast
    /// When the deck was first seen playing without the tap carrying it (the grace before it counts as direct).
    var untappedPlayingSince: Date?
}

extension DeckAgent {
    /// How long a playing deck may stay un-tapped (mode "none": the page has not set a tap up yet) before it
    /// counts as playing directly.
    static let untappedGrace: TimeInterval = 2.0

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
        var info = LyraDeckAudioInfo()
        lyra_deckaudio_info(audio, &info)

        let mode = info.page_mode
        let tapped = mode == 1   // LYRA_DECKAUDIO_MODE_INPAGE
        let drm = mode == 2 || mode == 3
        var direct = drm
        if !direct && !tapped && playing {
            // Playing, but the page never set the tap up (no runtime support, a page the script cannot reach).
            let since = directRoute.untappedPlayingSince ?? Date()
            directRoute.untappedPlayingSince = since
            direct = Date().timeIntervalSince(since) > Self.untappedGrace
        } else if !playing || tapped {
            directRoute.untappedPlayingSince = nil
        }

        if direct {
            engageDirectRouteIfNeeded(detail: info.page_detail)
        } else if tapped, directRoute.state != .idle {
            releaseDirectRoute()
        }
    }

    private func engageDirectRouteIfNeeded(detail: UInt32) {
        switch directRoute.state {
        case .engaging, .routed:
            return
        case .unavailable(let reason):
            // A second output may appear later: look again every few seconds (the warning is sent once). Any
            // other reason (the page cannot name its outputs, the mute was refused) will not change by itself.
            guard reason == "no-second-output", Date().timeIntervalSince(directRoute.lastAttempt) > 5 else { return }
        case .idle:
            break
        }
        directRoute.lastAttempt = Date()

        var idBuffer = [CChar](repeating: 0, count: 512)
        var nameBuffer = [CChar](repeating: 0, count: 256)
        let found = lyra_route_pick_secondary(masterDeviceID, cueDeviceID, &idBuffer, Int32(idBuffer.count), &nameBuffer, Int32(nameBuffer.count))
        guard found == 1 else {
            directRoute.state = .unavailable(reason: "no-second-output")
            warnDirectAudio("no-second-output", detail: detail)
            return
        }
        let endpointID = String(cString: idBuffer)
        let endpointName = String(cString: nameBuffer)
        directRoute.state = .engaging
        AgentTrace.log("direct audio: routing to \"\(endpointName)\"")
        let label = ServiceAdapterJSLiteral.string(endpointName)
        host.evaluate("window.__lyraTap ? window.__lyraTap.routeStart(\(label)) : { ok: false, reason: 'no-tap-script' }")
        awaitRoute(endpointID: endpointID, endpointName: endpointName, detail: detail, attempt: 0)
    }

    /// Polls the page's route result (the sink work is a promise; ExecuteScript does not wait for it).
    private func awaitRoute(endpointID: String, endpointName: String, detail: UInt32, attempt: Int) {
        MainLoop.after(milliseconds: 150) { [weak self] in
            guard let self, self.directRoute.state == .engaging else { return }
            self.host.evaluate("window.__lyraTap ? window.__lyraTap.routeResult() : { ok: false, pending: false, reason: 'no-tap-script' }") { [weak self] result in
                guard let self, self.directRoute.state == .engaging else { return }
                let info = ScriptResult.dictionary(result)
                if (ScriptResult.bool(info?["pending"]) ?? false), attempt < 60 {
                    self.awaitRoute(endpointID: endpointID, endpointName: endpointName, detail: detail, attempt: attempt + 1)
                    return
                }
                let ok = ScriptResult.bool(info?["ok"]) ?? false
                let reason = (info?["reason"] as? String) ?? "timeout"
                guard ok else {
                    AgentTrace.log("direct audio: setSinkId route failed (\(reason))")
                    self.directRoute.state = .unavailable(reason: "sink-\(reason)")
                    self.warnDirectAudio("sink-\(reason)", detail: detail)
                    return
                }
                // The media now renders on that endpoint: silence it. Never Lyra's master or cue endpoint.
                guard let mute = lyra_endpoint_mute_begin(Self.deckLetter(self.deck), endpointID, self.masterDeviceID, self.cueDeviceID) else {
                    self.directRoute.state = .unavailable(reason: "mute-refused")
                    self.warnDirectAudio("mute-refused", detail: detail)
                    return
                }
                self.directRoute.mute = mute
                self.directRoute.state = .routed(endpointName: endpointName)
                if let audio = self.deckAudio { lyra_deckaudio_set_direct_routed(audio, 1) }
                AgentTrace.log("direct audio: routed to \"\(endpointName)\" and muted there")
            }
        }
    }

    /// Un-mutes the second endpoint and puts the media back on the default output.
    func releaseDirectRoute() {
        if let mute = directRoute.mute {
            lyra_endpoint_mute_end(mute)
            directRoute.mute = nil
        }
        if let audio = deckAudio { lyra_deckaudio_set_direct_routed(audio, 0) }
        if directRoute.state != .idle {
            host.evaluate("window.__lyraTap && window.__lyraTap.routeStart(null)")
        }
        directRoute.state = .idle
        directRoute.warnedReason = nil
    }

    private func warnDirectAudio(_ reason: String, detail: UInt32) {
        guard directRoute.warnedReason != reason else { return }
        directRoute.warnedReason = reason
        let name = currentService.displayName
        let why: String
        switch reason {
        case "sink-no-labels":
            why = "\(name) plays through the helper directly (protected audio). Lyra found a second audio output but the web player does not name its outputs without microphone access, so it could not move the audio there to silence it; this deck may sound twice."
        case "no-second-output":
            why = "\(name) plays through the helper directly (protected audio) and Lyra found no second audio output to silence it, so this deck may sound twice. Connect another audio output."
        default:
            why = "\(name) plays through the helper directly (protected audio) and Lyra could not move it to a second audio output to silence it (\(reason)), so this deck may sound twice."
        }
        sendError("stream:direct-audio: \(why)")
    }

    func stopDeckAudio() {
        releaseDirectRoute()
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
