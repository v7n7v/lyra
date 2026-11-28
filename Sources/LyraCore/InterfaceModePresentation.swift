import Foundation

/// Pure presentation rules for the Lite and Advanced consoles (M2). The Lite crate's layout rules are at
/// the end of this file (`LiteCrateLayout`, `LiteCrateSources`). Kept in LyraCore so the mapping
/// between what the Lite console shows and what the engine stores is unit-testable.

/// The four transition-style words the Lite console shows, and how they map onto the stored
/// `TransitionStyle`. `.variety` has no Lite word of its own: Lite shows it as Auto.
public enum LiteTransitionStyle: String, CaseIterable, Sendable, Hashable {
    case auto
    case smooth
    case crossfade
    case cut

    /// The word on the keycap.
    public var label: String {
        switch self {
        case .auto: return "Auto"
        case .smooth: return "Smooth"
        case .crossfade: return "Crossfade"
        case .cut: return "Cut"
        }
    }

    /// One-line explanation for the tooltip.
    public var detail: String {
        switch self {
        case .auto: return "Lyra picks the best blend for each pair of songs"
        case .smooth: return "Long, beat-matched EQ blends"
        case .crossfade: return "A plain volume crossfade, no beat-matching"
        case .cut: return "A hard cut on the beat"
        }
    }

    /// The stored style this word selects.
    public var style: TransitionStyle {
        switch self {
        case .auto: return .smart
        case .smooth: return .classic
        case .crossfade: return .crossfade
        case .cut: return .cut
        }
    }

    /// The word that represents a stored style (`.variety` shows as Auto).
    public init(style: TransitionStyle) {
        switch style {
        case .smart, .variety: self = .auto
        case .classic: self = .smooth
        case .crossfade: self = .crossfade
        case .cut: self = .cut
        }
    }

    /// The style to store after the user taps `word` while `current` is stored. Tapping the word that
    /// already represents `current` changes nothing, so tapping Auto while on Variety keeps Variety.
    public static func style(selecting word: LiteTransitionStyle, current: TransitionStyle) -> TransitionStyle {
        LiteTransitionStyle(style: current) == word ? current : word.style
    }
}

/// The half/double-time keys on a BPM badge (M1 behaviour, driven from the Lite console).
public enum TempoFixKey: Sendable, Hashable {
    case half
    case double

    /// The multiplier this key sets.
    public var multiplier: Double { self == .half ? 0.5 : 2 }

    /// The multiplier after pressing this key while `current` is set: a lit key pressed again
    /// returns to 1 (the detected tempo).
    public func multiplier(afterPressingFrom current: Double) -> Double {
        abs(current - multiplier) < 0.001 ? 1 : multiplier
    }

    /// Whether this key is lit for the deck's current multiplier.
    public func isLit(for current: Double) -> Bool {
        abs(current - multiplier) < 0.001
    }
}

/// Things a keyboard shortcut or menu command can do. Used to decide what each console allows.
public enum ConsoleAction: String, CaseIterable, Sendable, Hashable {
    case playPause
    case crossfaderNudge
    case mixNow
    case autopilot
    case recording
    case library
    case settings
    case colorTheme
    case agentWindow
    case cueReturn
    case tapBPM
    case hotCue
    case effects
    case stunt
    case xyPad
    /// Channel EQ and filter (Lite has no knobs for them; reached only from a MIDI controller).
    case eqFilter
    /// Headphone cue level and cue/master mix (Lite has no headphone section; MIDI only).
    case headphoneCue
}

public enum InterfaceModePresentation {
    /// Actions the Lite console has no visible control for. A stray key or menu command must not
    /// trigger something the user cannot see, so these are disabled in Lite.
    public static let hiddenInLite: Set<ConsoleAction> = [.cueReturn, .tapBPM, .hotCue, .effects, .stunt, .xyPad,
                                                          .eqFilter, .headphoneCue]

    /// Whether `action` may run in `mode`. Advanced allows everything.
    public static func isAllowed(_ action: ConsoleAction, in mode: InterfaceMode) -> Bool {
        switch mode {
        case .advanced: return true
        case .lite: return !hiddenInLite.contains(action)
        }
    }

    /// The Lite defaults: AI DJ style Auto, "when the queue ends: keep going" and silence trim on.
    /// Applied once, when the user picks Lite at first launch.
    public static func applyLiteDefaults(to autopilot: inout AutopilotSettings) {
        autopilot.style = .smart
        autopilot.continueWhenQueueEnds = true
        autopilot.skipSilence = true
    }

    /// The first-launch choice: records the mode and that the user chose, and applies the Lite
    /// defaults when Lite is picked.
    public static func applyFirstLaunchChoice(_ mode: InterfaceMode, to settings: inout StudioSettings) {
        if mode == .lite { applyLiteDefaults(to: &settings.autopilot) }
        settings.interfaceMode = mode
        settings.interfaceModeChosen = true
    }

    /// A later switch: changes only the mode (and marks it chosen); every other setting is untouched.
    public static func applyModeSwitch(_ mode: InterfaceMode, to settings: inout StudioSettings) {
        settings.interfaceMode = mode
        settings.interfaceModeChosen = true
    }
}

/// The plain-language status line on the Lite AI DJ panel, built from the Autopilot controller's phase (the AI DJ's hands).
public struct LiteAutopilotReadout: Equatable, Sendable {
    public var title: String
    public var detail: String?
    /// 0...1 while a transition runs, otherwise nil.
    public var progress: Double?
    public var isWarning: Bool

    public init(title: String, detail: String? = nil, progress: Double? = nil, isWarning: Bool = false) {
        self.title = title
        self.detail = detail
        self.progress = progress
        self.isWarning = isWarning
    }

    /// `m:ss`, rounded up, never negative.
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    public static func make(enabled: Bool, phase: AutopilotPhase, summary: String?) -> LiteAutopilotReadout {
        guard enabled else {
            return LiteAutopilotReadout(title: "AI DJ OFF", detail: "Press the AI DJ key and Lyra mixes your queue")
        }
        switch phase {
        case .off:
            return LiteAutopilotReadout(title: "STARTING", detail: nil)
        case .waitingForTracks:
            return LiteAutopilotReadout(title: "WAITING FOR TRACKS", detail: "Add songs from the crate")
        case .playing(let secondsToMix):
            if let secondsToMix {
                return LiteAutopilotReadout(title: "NEXT MIX IN \(clock(secondsToMix))", detail: summary)
            }
            return LiteAutopilotReadout(title: "PLAYING", detail: summary ?? "Planning the next mix")
        case .preparing(let nextTitle):
            return LiteAutopilotReadout(title: "GETTING READY", detail: nextTitle)
        case .armed(let secondsToStart):
            return LiteAutopilotReadout(title: "MIXING IN \(clock(secondsToStart))", detail: summary)
        case .transitioning(let beat, let lengthBeats):
            let length = max(1, lengthBeats)
            let done = beat.isFinite ? min(1, max(0, beat / length)) : 0
            return LiteAutopilotReadout(title: "MIXING", detail: summary, progress: done)
        case .recovering(let reason):
            return LiteAutopilotReadout(title: "RECOVERING", detail: reason, isWarning: true)
        }
    }
}

// MARK: - Lite crate (overhaul ownership: L1, wave 3)

// menu where the Advanced console has the sidebar. Pure rules, so the mapping from the stored crate state to what the
// Lite console draws is unit-testable. The views live in `LyraApp/Views/Lite/`.

/// What the Lite console draws for a stored crate height (`StudioViewModel.crateBrowseState`).
///
/// The Lite console has no waveform stage, so Browse never has to turn into Full for lack of rows (the Advanced
/// console's `CrateBrowseRules.effectiveState` does, on a short window). Lite shows what was asked for:
///  - collapsed: the two deck cards with the AI DJ panel between them, the Up next tiles and the crate's one-line strip;
///  - browse: the decks folded into one line and the crate under it (search, songs, Up next);
///  - full: the crate alone under the header (a streaming site gets the whole height; the menu's "Sign-In Studio"
///    asks for it). The decks' keys stay on the keyboard.
public struct LiteCrateLayout: Equatable, Sendable {
    /// The stored request, shown as is.
    public var state: CrateBrowseState
    /// The two deck cards, the AI DJ panel and the Up next tiles are drawn (the crate is collapsed).
    public var showsDecks: Bool
    /// The one-line folded decks are drawn above the open crate.
    public var showsFoldedDecks: Bool

    /// The folded deck line's height (the same as the Advanced console's).
    public static let foldedBarHeight: Double = 40

    public static func make(requested: CrateBrowseState) -> LiteCrateLayout {
        LiteCrateLayout(state: requested,
                        showsDecks: requested == .collapsed,
                        showsFoldedDecks: requested == .browse)
    }

    /// The song table's optional columns in Lite: neither (crate plan §7).
    public static let tableColumns: (waveform: Bool, energy: Bool) = (waveform: false, energy: false)
}

/// The Lite source menu: the sidebar's rows in one list, with the current choice named on the menu's button.
public enum LiteCrateSources {
    /// The name the menu's button shows for `source`: its row's title, else "Search everything" (a crate that was
    /// deleted, a folder that is gone, a service that was removed).
    public static func title(for source: CrateSource, in sections: [CrateSidebarSection]) -> String {
        for section in sections {
            if let row = section.rows.first(where: { $0.source == source }) { return row.title }
        }
        return "Search everything"
    }

    /// A menu row's text: the title and, when the source counts songs, the count ("History  12").
    public static func menuTitle(for row: CrateSidebarRow) -> String {
        guard let count = row.count else { return row.title }
        return "\(row.title)  \(count)"
    }
}
