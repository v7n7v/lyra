import Foundation

// Overhaul U3 (plan C4 and the folded deck line). Pure, testable logic behind the decluttered deck: the one
// effect key ("Echo Out · ½ beat ▾"), the effect bank the key opens, the BPM long-press menu, the folded
// one-line deck and its fold animation. No UI types, no I/O.

// MARK: - Beat fraction

/// The beat lengths the effect key offers (the old ½ ¾ 1 keys). Any other stored value still prints sensibly.
public enum DeckBeatFraction {
    /// The choices in the effect menu, shortest first.
    public static let options: [Double] = [0.5, 0.75, 1.0]

    /// "½", "¾", "1": the short legend for a beat-fraction key ("1½" for 1.5; other values print as a number).
    public static func symbol(for fraction: Double) -> String {
        guard fraction.isFinite, fraction > 0 else { return "1" }
        let whole = Int(fraction.rounded(.down))
        let rest = fraction - Double(whole)
        let part: String
        if abs(rest) < 0.001 { part = "" }
        else if abs(rest - 0.25) < 0.001 { part = "¼" }
        else if abs(rest - 0.5) < 0.001 { part = "½" }
        else if abs(rest - 0.75) < 0.001 { part = "¾" }
        else { return trimmed(fraction) }
        if whole == 0 { return part }
        return "\(whole)\(part)"
    }

    /// "½ beat", "¾ beat", "1 beat", "2 beats".
    public static func label(for fraction: Double) -> String {
        let symbol = symbol(for: fraction)
        let isSingular = !fraction.isFinite || fraction <= 1.0001
        return isSingular ? "\(symbol) beat" : "\(symbol) beats"
    }

    /// The option closest to `fraction` (the menu shows it as selected).
    public static func nearestOption(to fraction: Double) -> Double {
        guard fraction.isFinite else { return 1.0 }
        return options.min { abs($0 - fraction) < abs($1 - fraction) } ?? 1.0
    }

    private static func trimmed(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

// MARK: - The effect key

/// The two lines of the deck's one effect key, and its one-line summary for tooltips and accessibility. The key's
/// main area switches the effect on and off, so the detail line says which ("½ beat · tap to switch on").
public struct DeckEffectKeyText: Equatable, Sendable {
    /// The effect name ("Echo Out").
    public var title: String
    /// "½ beat · tap to switch on" while the effect is off, "½ beat · on" while it is on.
    public var detail: String
    /// "Echo Out · ½ beat".
    public var summary: String
    /// "Echo Out · ½ beat · on" (the accessibility value).
    public var stateSummary: String
    /// The tooltip of the key's main area.
    public var toggleHelp: String

    /// The tooltip of the chevron zone.
    public static let menuHelp = "Open the effect menu: beat length, your 4 slots, all \(DeckFXMode.allCases.count) effects and the XY pad."

    public static func make(mode: DeckFXMode, beatFraction: Double, isOn: Bool = false) -> DeckEffectKeyText {
        let beat = DeckBeatFraction.label(for: beatFraction)
        let summary = "\(mode.rawValue) · \(beat)"
        return DeckEffectKeyText(
            title: mode.rawValue,
            detail: isOn ? "\(beat) · on" : "\(beat) · tap to switch on",
            summary: summary,
            stateSummary: summary + (isOn ? " · on" : " · off"),
            toggleHelp: isOn ? "\(summary) is on. Click to switch the effect off."
                             : "\(summary) is off. Click to switch the effect on."
        )
    }
}

// MARK: - The effect bank (slots and the 20 effects)

/// One effect in the menu.
public struct DeckEffectBankEntry: Equatable, Sendable, Identifiable {
    public var id: String { mode.rawValue }
    public var mode: DeckFXMode
    /// This is the deck's current effect.
    public var isCurrent: Bool
    /// The slot (0...3) the effect sits in, nil when it is in none.
    public var slotIndex: Int?
}

/// One category of the bank.
public struct DeckEffectBankSection: Equatable, Sendable, Identifiable {
    public var id: String { category.rawValue }
    public var category: DeckFXCategory
    public var entries: [DeckEffectBankEntry]
}

/// The effect menu's data: the four favourite slots and the 20 effects grouped by category. Slots are stored in
/// the settings (`favoriteFXSlots`); the menu only reads and edits them through the view model.
public enum DeckEffectBank {
    public static let slotCount = 4

    /// Always exactly four slots (a short or damaged list falls back to the defaults).
    public static func normalizedSlots(_ raw: [DeckFXMode]) -> [DeckFXMode] {
        raw.count >= slotCount ? Array(raw.prefix(slotCount)) : DeckFXMode.defaultFavoriteSlots
    }

    public static func clampedSlot(_ index: Int) -> Int {
        min(max(index, 0), slotCount - 1)
    }

    /// The slot holding `mode`, nil when none does.
    public static func slotIndex(of mode: DeckFXMode, in slots: [DeckFXMode]) -> Int? {
        normalizedSlots(slots).firstIndex(of: mode)
    }

    /// The slot a bank tap assigns to: the one holding the current effect when there is one, else `previous`.
    public static func targetSlot(current: DeckFXMode, slots: [DeckFXMode], previous: Int) -> Int {
        slotIndex(of: current, in: slots) ?? clampedSlot(previous)
    }

    /// The bank grouped by category, in the order of `DeckFXCategory.allCases`.
    public static func sections(slots: [DeckFXMode], current: DeckFXMode) -> [DeckEffectBankSection] {
        let slots = normalizedSlots(slots)
        return DeckFXCategory.allCases.map { category in
            DeckEffectBankSection(
                category: category,
                entries: DeckFXMode.allCases.filter { $0.category == category }.map { mode in
                    DeckEffectBankEntry(mode: mode, isCurrent: mode == current, slotIndex: slots.firstIndex(of: mode))
                }
            )
        }
    }
}

// MARK: - BPM long-press menu

extension DeckTempoFixChoice {
    /// The choice for a stored tempo multiplier (0.5 / 1 / 2; anything in between rounds to the nearest).
    public init(multiplier: Double) {
        if !multiplier.isFinite || multiplier <= 0 { self = .normal }
        else if multiplier < 0.75 { self = .half }
        else if multiplier > 1.5 { self = .double }
        else { self = .normal }
    }

    /// The menu row ("÷2  Half time").
    public var menuTitle: String {
        switch self {
        case .half: return "÷2  Half time"
        case .normal: return "Detected tempo"
        case .double: return "×2  Double time"
        }
    }

    /// Short legend for a segmented control.
    public var shortTitle: String {
        switch self {
        case .half: return "÷2"
        case .normal: return "Normal"
        case .double: return "×2"
        }
    }

    /// One sentence for the tooltip.
    public var explanation: String {
        switch self {
        case .half: return "The tempo was detected at double speed: halve it (remembered for this track)"
        case .normal: return "Use the tempo as detected"
        case .double: return "The tempo was detected at half speed: double it (remembered for this track)"
        }
    }
}

// MARK: - Clock text

/// Minutes and seconds for the deck's time readouts.
public enum DeckClockText {
    /// "1:41"; "—:——" when the time is not known.
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—:——" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "−0:35" (a real minus sign); "—:——" when the length is not known.
    public static func remaining(elapsed: Double, duration: Double) -> String {
        guard elapsed.isFinite, duration.isFinite, duration > 0 else { return "—:——" }
        let left = max(0, duration - max(0, elapsed))
        let total = Int(left.rounded(.down))
        return String(format: "−%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Key fit word

/// The word beside a deck's key badge: how the idle deck's key sits against the playing song.
public enum DeckKeyFitWord {
    /// "fits", "lifts", "clashes"; nil for unknown or not compared (the on-air deck stays neutral).
    public static func word(for verdict: HarmonicBadge?) -> String? {
        switch verdict {
        case .match: return "fits"
        case .boost: return "lifts"
        case .clash: return "clashes"
        case .unknown, .none: return nil
        }
    }

    /// "8A fits", "8A".
    public static func badgeText(camelot: String, verdict: HarmonicBadge?) -> String {
        guard let word = word(for: verdict) else { return camelot }
        return "\(camelot) \(word)"
    }
}

// MARK: - The folded deck line

/// The text of one folded deck line: name, time, BPM and key.
public struct FoldedDeckLineText: Equatable, Sendable {
    public static let maxNameLength = 80
    public static let maxKeyLength = 4
    public static let emptyName = "No song loaded"

    public var name: String
    public var hasTrack: Bool
    /// "1:41".
    public var elapsed: String
    /// "−0:35".
    public var remaining: String
    /// "128.0 BPM", "— BPM" when unknown.
    public var bpm: String
    /// "8B", nil when the key is not known.
    public var key: String?

    /// `title` comes from a page or a file, so it is treated as untrusted: control characters and line breaks go,
    /// runs of spaces collapse and the length is capped.
    public static func make(title: String?, currentTime: Double, duration: Double, bpm: Double?, keyCamelot: String?) -> FoldedDeckLineText {
        let name = sanitized(title, limit: maxNameLength)
        let bpmText: String
        if let bpm, bpm.isFinite, bpm > 0 { bpmText = String(format: "%.1f BPM", bpm) } else { bpmText = "— BPM" }
        return FoldedDeckLineText(
            name: name ?? emptyName,
            hasTrack: name != nil,
            elapsed: DeckClockText.clock(currentTime),
            remaining: DeckClockText.remaining(elapsed: currentTime, duration: duration),
            bpm: bpmText,
            key: sanitized(keyCamelot, limit: maxKeyLength)
        )
    }

    /// Control characters become spaces, space runs collapse, the result is capped; nil when nothing is left.
    static func sanitized(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        var out = ""
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            let isBreak = CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.newlines.contains(scalar)
                || scalar == " "
            if isBreak {
                if !lastWasSpace { out.append(" "); lastWasSpace = true }
            } else {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        if out.hasSuffix(" ") { out.removeLast() }
        guard !out.isEmpty else { return nil }
        return String(out.prefix(limit))
    }
}

// MARK: - The fold

/// How far the deck area has folded into the one-line bar, as render-time transforms (scale and opacity only:
/// the layout never changes per frame).
public struct DeckFoldFrame: Equatable, Sendable {
    /// Vertical scale of the full decks, anchored at the top.
    public var deckScaleY: Double
    public var deckOpacity: Double
    /// Vertical scale of the folded bar, anchored at the top.
    public var lineScaleY: Double
    public var lineOpacity: Double
}

public enum DeckFoldMath {
    /// Seconds for the fold, in either direction.
    public static let duration: Double = 0.32

    /// 0 = full decks, 1 = folded line. Out-of-range and non-finite values clamp.
    public static func frame(progress: Double) -> DeckFoldFrame {
        let p = progress.isFinite ? min(max(progress, 0), 1) : 0
        // The decks fade over the first 55 % while they flatten; the line grows in over the last 55 %.
        let out = smooth(p / 0.55)
        let into = smooth((p - 0.45) / 0.55)
        return DeckFoldFrame(
            deckScaleY: 1 - 0.9 * smooth(p),
            deckOpacity: 1 - out,
            lineScaleY: 0.55 + 0.45 * into,
            lineOpacity: into
        )
    }

    private static func smooth(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }
}
