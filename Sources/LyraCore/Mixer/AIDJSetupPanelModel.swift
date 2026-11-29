import Foundation

// Overhaul ownership: U1 (wave 2). The AI DJ setup panel's pure logic (plan §3 Controls): the choices it offers,
// their names and one-line explanations, how a request is cleaned before it is stored, and the one-line summary the
// key shows while the AI DJ is off. The panel (LyraApp/AIDJ/AIDJSetupPanel.swift) only draws these.
//
// Nothing here is stored or decided: `AIDJSetup` (E1) is the stored projection; this only describes it.

public enum AIDJSetupPanelModel {
    // MARK: What to play

    public static let sources: [AIDJSourceKind] = [.yourQueue, .pickForMe]

    public static func sourceTitle(_ kind: AIDJSourceKind) -> String {
        switch kind {
        case .yourQueue: return "My queue"
        case .pickForMe: return "Pick for me"
        }
    }

    public static func sourceCaption(_ kind: AIDJSourceKind) -> String {
        switch kind {
        case .yourQueue:
            return "Mixes the songs you load and queue. It adds nothing while something is ready to play."
        case .pickForMe:
            return "Finds and plays songs for a genre, vibe and length. Your own queue still plays first."
        }
    }

    /// "Pick for me" lengths, in minutes (0 = endless).
    public static let lengthOptions: [(minutes: Int, label: String)] = [
        (30, "30 min"), (60, "60 min"), (90, "90 min"), (120, "120 min"), (0, "Endless")
    ]

    public static func lengthLabel(minutes: Int) -> String {
        lengthOptions.first { $0.minutes == minutes }?.label ?? (minutes <= 0 ? "Endless" : "\(minutes) min")
    }

    public static let modes: [AIDJMode] = [.handsFree, .coPilot]

    public static func modeTitle(_ mode: AIDJMode) -> String {
        mode == .handsFree ? "Hands-free" : "Co-pilot"
    }

    public static func modeCaption(_ mode: AIDJMode) -> String {
        mode == .handsFree
            ? "Lyra picks and mixes everything."
            : "Lyra proposes the next songs with reasons. You approve, swap or remove them."
    }

    /// The "Traditional / Electronic" slider belongs to the Ethiopian genre only.
    public static func showsStyleBias(for genre: AIDJGenre) -> Bool { genre == .ethiopian }

    /// The longest vibe text kept (the request type caps it too).
    public static let maxVibeLength = 200

    /// A request as it is stored: the vibe is trimmed of line breaks and capped, and the Traditional / Electronic bias
    /// is 0 for genres it does not apply to, so it never steers a set invisibly. (The panel keeps the slider position
    /// in its own state, so switching genres and back does not lose it.)
    public static func sanitized(_ request: AIDJSessionRequest) -> AIDJSessionRequest {
        var vibe = request.vibe.unicodeScalars.map { $0.properties.isWhitespace ? " " : String($0) }.joined()
        vibe = vibe.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return AIDJSessionRequest(
            genre: request.genre, mode: request.mode, vibe: String(vibe.prefix(maxVibeLength)),
            lengthMinutes: request.lengthMinutes, eraBias: request.eraBias,
            styleBias: showsStyleBias(for: request.genre) ? request.styleBias : 0,
            allowExplicit: request.allowExplicit
        )
    }

    /// The bias a request shows after an edit: the slider position the panel remembers comes back when the genre
    /// returns to Ethiopian, and the position the user just set is what is remembered.
    /// - Parameters:
    ///   - before: the stored request before the edit.
    ///   - after: the request after the edit (before sanitising).
    ///   - remembered: the panel's remembered slider position, if any.
    /// - Returns: the request to store and the slider position to remember.
    public static func carryingStyleBias(before: AIDJSessionRequest, after: AIDJSessionRequest,
                                         remembered: Double?) -> (request: AIDJSessionRequest, remembered: Double?) {
        var request = after
        var memory = remembered
        if after.styleBias != before.styleBias {
            memory = after.styleBias
        } else if before.genre == .ethiopian, after.genre != .ethiopian {
            memory = before.styleBias
        } else if after.genre == .ethiopian, before.genre != .ethiopian, let memory {
            request.styleBias = memory
        }
        return (sanitized(request), memory)
    }

    // MARK: Mixing

    /// Style, in the order the panel shows them.
    public static let styles: [TransitionStyle] = [.smart, .classic, .variety, .crossfade, .cut]

    public static func styleName(_ style: TransitionStyle) -> String {
        switch style {
        case .smart: return "Smart"
        case .classic: return "Classic"
        case .variety: return "Variety"
        case .crossfade: return "Crossfade"
        case .cut: return "Cut"
        }
    }

    public static func styleCaption(_ style: TransitionStyle) -> String {
        switch style {
        case .smart: return "The best move for each pair, by key, tempo and energy."
        case .classic: return "Smooth EQ blends. Falls back to a crossfade when the tempos are too far apart."
        case .variety: return "Rotates the techniques so no two mixes in a row feel the same."
        case .crossfade: return "A plain fade between the songs, with no beat-matching."
        case .cut: return "A hard cut on the one."
        }
    }

    /// Blend length choices in beats, with their names (bars).
    public static var blendOptions: [(beats: Double, label: String)] {
        AIDJMixingSetup.blendChoices.map { (beats: $0, label: blendLabel(beats: $0)) }
    }

    public static func blendLabel(beats: Double) -> String {
        let bars = Int((AIDJMixingSetup.nearestBlendChoice(to: beats) / 4).rounded())
        return "\(bars) bars"
    }

    public static let blendCaption = "How long a blend lasts. The planner may shorten it when the songs have no room."

    public static let tempoModes: [AutopilotTempoMode] = [.holdNative, .sync, .syncThenGlide]

    public static func tempoName(_ mode: AutopilotTempoMode) -> String {
        switch mode {
        case .holdNative: return "Hold tempo"
        case .sync: return "Sync"
        case .syncThenGlide: return "Sync, then glide"
        }
    }

    public static func tempoCaption(_ mode: AutopilotTempoMode) -> String {
        switch mode {
        case .holdNative: return "Never changes a song's tempo. Only songs already at the same tempo are beat-matched."
        case .sync: return "Matches the next song to the one playing and stays at that tempo."
        case .syncThenGlide: return "Matches the tempo, then eases the new song back to its own after the mix."
        }
    }

    public static let arcs: [EnergyArc] = [.steady, .build, .peakThenCool]

    public static func arcName(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "Steady"
        case .build: return "Build"
        case .peakThenCool: return "Peak, then cool"
        }
    }

    public static func arcCaption(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "Keeps the energy level across the set."
        case .build: return "Rises song by song."
        case .peakThenCool: return "Climbs to a peak in the middle, then eases down."
        }
    }

    // MARK: When the queue ends

    public static let queueEnds: [AIDJQueueEndBehavior] = [.keepGoing, .stop]

    public static func queueEndName(_ behavior: AIDJQueueEndBehavior) -> String {
        behavior == .keepGoing ? "Keep going" : "Stop"
    }

    public static func queueEndCaption(_ behavior: AIDJQueueEndBehavior, genre: String?) -> String {
        switch behavior {
        case .keepGoing:
            if let genre, !genre.isEmpty { return "Carries on with songs like what was playing (now \(genre))." }
            return "Carries on with songs like what was playing, from your library and history."
        case .stop:
            return "Stops when the last song ends."
        }
    }

    // MARK: The panel's action and summaries

    /// The footer button: starts the AI DJ from this setup, or turns it off.
    public static func primaryActionTitle(isOn: Bool) -> String { isOn ? "Turn off" : "Start AI DJ" }

    /// Changes to "Pick for me" apply to the next start; the source itself switches a running session at once.
    public static func runningNote(isOn: Bool, source: AIDJSourceKind) -> String? {
        guard isOn, source == .pickForMe else { return nil }
        return "Genre, vibe, length, era and mode apply the next time you start."
    }

    /// "Smart, 8 bars" (what a mix will use).
    public static func mixingSummary(_ mixing: AIDJMixingSetup) -> String {
        switch mixing.style {
        case .crossfade, .cut:
            return styleName(mixing.style)
        default:
            return "\(styleName(mixing.style)), \(blendLabel(beats: mixing.blendBeats))"
        }
    }

    /// What the key says while the AI DJ is off: "Off · My queue · Smart, 8 bars" or "Off · Ethiopian · Smart, 8 bars".
    public static func idleSummary(_ setup: AIDJSetup) -> String {
        let what: String
        switch setup.source {
        case .yourQueue: what = sourceTitle(.yourQueue)
        case .pickForMe: what = setup.request.genre.displayName
        }
        return "Off · \(what) · \(mixingSummary(setup.mixing))"
    }
}

/// What an AI DJ key (mixer, header) shows: its light, its two lines and its tooltip, from the one shared status.
public struct AIDJKeyDisplay: Equatable, Sendable {
    public enum Tone: String, Sendable {
        case off, green, amber, red
    }

    /// Which key the text is for. The two keys behave differently, so their tooltips must too: a click on the mixer key
    /// starts or stops the AI DJ (right-click or the sliders icon open the setup); a click on the header key opens the
    /// setup (start / stop sit there; right-click turns it on or off or skips).
    public enum Surface: String, Sendable {
        case mixer, header
    }

    public var isOn: Bool
    public var tone: Tone
    public var title: String
    /// One line, never empty.
    public var detail: String
    public var tooltip: String

    public init(isOn: Bool, tone: Tone, title: String, detail: String, tooltip: String) {
        self.isOn = isOn
        self.tone = tone
        self.title = title
        self.detail = detail
        self.tooltip = tooltip
    }

    /// - Parameters:
    ///   - status: the shared key status (`StudioViewModel.aiDJKeyStatus`).
    ///   - setup: the stored setup (what the key explains while it is off).
    ///   - mixNowReady: whether "Mix now" can run, which the old idle readout said ("Mix now is ready").
    ///   - surface: the key the text is for (the mixer key by default).
    public static func make(status: AIDJKeyStatus, setup: AIDJSetup, mixNowReady: Bool,
                            surface: Surface = .mixer) -> AIDJKeyDisplay {
        let tone: Tone
        switch status.led {
        case .off: tone = .off
        case .green: tone = .green
        case .amber: tone = .amber
        case .red: tone = .red
        }
        let title = status.title.isEmpty ? "AI DJ" : status.title
        let mixNow = mixNowReady ? "Mix now is ready." : "Play one deck and load the other to use Mix now."
        let setupHint = "Right-click the key, or use the sliders icon, for the setup."
        if surface == .header {
            // The header key's own copy (HeaderAIDJKeyCopy), so the key and this display never disagree.
            let detail = status.isOn ? (status.detail.isEmpty ? "Starting" : status.detail)
                                     : AIDJSetupPanelModel.idleSummary(setup)
            return AIDJKeyDisplay(isOn: status.isOn, tone: status.isOn ? tone : .off, title: title, detail: detail,
                                  tooltip: HeaderAIDJKeyCopy.help(for: status))
        }
        if status.isOn {
            let detail = status.detail.isEmpty ? "Starting" : status.detail
            let who: String
            switch status.led {
            case .green: who = "The AI answers."
            case .amber: who = "Working without the AI right now."
            case .red: who = "Something went wrong."
            case .off: who = ""
            }
            let tip = ["AI DJ is on: \(detail).", who, "Click to turn it off.", setupHint].filter { !$0.isEmpty }.joined(separator: " ")
            return AIDJKeyDisplay(isOn: true, tone: tone, title: title, detail: detail, tooltip: tip)
        }
        let idle = AIDJSetupPanelModel.idleSummary(setup)
        let tip = "AI DJ is off. Click to start it: \(AIDJSetupPanelModel.sourceCaption(setup.source)) "
            + "\(AIDJSetupPanelModel.mixingSummary(setup.mixing)). \(mixNow) \(setupHint)"
        return AIDJKeyDisplay(isOn: false, tone: .off, title: title, detail: idle, tooltip: tip)
    }
}
