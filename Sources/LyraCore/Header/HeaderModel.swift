import Foundation

// Overhaul ownership: U2 (wave 2). The pure logic behind the header (plan §4 Header): the ⋯ menu rows, the A ▸ B
// centre strip and its short messages, the AI DJ key's second line, and the automatic Compact layout.
// FROZEN signatures: `HeaderMenuModel.entries(mode:isCompact:)`, `HeaderStatusStrip.make(…)`,
// `HeaderMenuModel.autoCompactBelowHeight`. Everything else in this file is additive and owned by U2.

// MARK: - The ⋯ menu

public enum HeaderMenuModel {
    /// Compact switches on by itself below this window height.
    public static let autoCompactBelowHeight: Double = 920

    /// The window has to grow this much past the threshold before an automatic Compact switches off again, so a
    /// window resting near the threshold never flickers between the two layouts.
    public static let autoCompactReleaseMargin: Double = 40

    /// The ⋯ menu rows for the current mode. Lite has no Compact layout (its console is one size), so the row only
    /// exists in Advanced.
    public static func entries(mode: InterfaceMode, isCompact: Bool) -> [HeaderMenuEntry] {
        entries(mode: mode, isCompact: isCompact, isAutomatic: false)
    }

    /// The same rows; `isAutomatic` says the Compact layout was switched on by a short window (the row then says so).
    public static func entries(mode: InterfaceMode, isCompact: Bool, isAutomatic: Bool) -> [HeaderMenuEntry] {
        var rows = [
            HeaderMenuEntry(item: .viewLite, title: "Lite", shortcut: "⌘1", isChecked: mode == .lite),
            HeaderMenuEntry(item: .viewAdvanced, title: "Advanced", shortcut: "⌘2", isChecked: mode == .advanced),
            HeaderMenuEntry(item: .routing, title: "Audio Routing…"),
        ]
        if mode == .advanced {
            rows.append(HeaderMenuEntry(item: .compact, title: isCompact && isAutomatic ? "Compact Layout (automatic)" : "Compact Layout",
                                        isChecked: isCompact))
        }
        rows.append(HeaderMenuEntry(item: .settings, title: "Settings…", shortcut: "⌘,"))
        rows.append(HeaderMenuEntry(item: .learn, title: "Learn Lyra…"))
        return rows
    }

    /// The rows in three groups, for dividers: View, then Routing and Compact, then Settings and Learn.
    public static func groups(mode: InterfaceMode, isCompact: Bool, isAutomatic: Bool = false) -> [[HeaderMenuEntry]] {
        let rows = entries(mode: mode, isCompact: isCompact, isAutomatic: isAutomatic)
        let view: Set<HeaderMenuItem> = [.viewLite, .viewAdvanced]
        let layout: Set<HeaderMenuItem> = [.routing, .compact]
        return [
            rows.filter { view.contains($0.item) },
            rows.filter { layout.contains($0.item) },
            rows.filter { !view.contains($0.item) && !layout.contains($0.item) },
        ].filter { !$0.isEmpty }
    }

    /// The items that open the console's own windows (Settings, Learn) or popovers (Routing) rather than change a
    /// layout; the view closes the menu first and presents them.
    public static func opensPresentation(_ item: HeaderMenuItem) -> Bool {
        item == .routing
    }
}

// MARK: - Automatic Compact

/// Decides when the Compact layout switches by itself on a short window, and when it lets go again.
///
/// Rules: below `autoCompactBelowHeight` the layout goes Compact once; it returns to Full when the window grows
/// `autoCompactReleaseMargin` past the threshold, but only if the policy (not the user) switched it on. A user
/// choice always wins: turning Compact off on a short window keeps it off until the window has been tall again.
public struct AutoCompactPolicy: Sendable, Equatable {
    /// Compact is on because the window is short (not because the user asked).
    public private(set) var engagedAutomatically = false
    /// The user turned Compact off on a short window: do not switch it back on until the window has been tall.
    public private(set) var userDeclined = false

    public init() {}

    /// Call when the window height changes. Returns the new Compact value when it has to change, else nil.
    public mutating func evaluate(height: Double, isCompact: Bool) -> Bool? {
        guard height.isFinite, height > 0 else { return nil }
        let threshold = HeaderMenuModel.autoCompactBelowHeight
        // Compact was turned off from somewhere else while the policy had it on: that is the user's choice.
        if engagedAutomatically && !isCompact {
            engagedAutomatically = false
            userDeclined = height < threshold
        }
        if height < threshold {
            guard !isCompact, !userDeclined else { return nil }
            engagedAutomatically = true
            return true
        }
        if height >= threshold + HeaderMenuModel.autoCompactReleaseMargin {
            userDeclined = false
            if engagedAutomatically {
                engagedAutomatically = false
                return isCompact ? false : nil
            }
        }
        return nil
    }

    /// Call when the user sets Compact (the ⋯ menu): from now on the policy leaves it alone.
    public mutating func userSet(compact: Bool, height: Double) {
        engagedAutomatically = false
        userDeclined = !compact && height.isFinite && height < HeaderMenuModel.autoCompactBelowHeight
    }
}

// MARK: - The centre strip

extension HeaderStatusStrip {
    /// Builds the strip. `message` is shown while `now < messageUntil`; titles and messages are cleaned first
    /// (they come from tracks, pages and the AI, so they are untrusted text).
    public static func make(deckATitle: String, deckBTitle: String, liveDeck: DeckID?, mixProgress: Double?,
                            message: String?, messageUntil: Date?, now: Date = Date()) -> HeaderStatusStrip {
        let cleaned = message.flatMap { sanitized($0) }
        let showsMessage = cleaned != nil && (messageUntil.map { now < $0 } ?? false)
        return HeaderStatusStrip(deckATitle: sanitizedTitle(deckATitle), deckBTitle: sanitizedTitle(deckBTitle),
                                 liveDeck: liveDeck, mixProgress: mixProgress,
                                 message: showsMessage ? cleaned : nil)
    }

    /// A one-line title: control characters out, runs of whitespace (and line breaks) collapsed to one space.
    public static func sanitizedTitle(_ raw: String) -> String {
        String(oneLine(raw).prefix(maxTitleLength))
    }

    /// A one-line message, or nil when nothing readable is left.
    public static func sanitized(_ raw: String) -> String? {
        let line = String(oneLine(raw).prefix(maxMessageLength))
        return line.isEmpty ? nil : line
    }

    public static let maxMessageLength = 160

    private static func oneLine(_ raw: String) -> String {
        var out = ""
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            let isControl = scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
            if scalar.properties.isWhitespace || isControl {
                // Tabs and line breaks are whitespace for the reader; other controls are dropped silently.
                if scalar.properties.isWhitespace { pendingSpace = !out.isEmpty }
                continue
            }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    /// How long a message stays: at least `messageSeconds`, a little longer for long ones (about 0.4 s a word), at
    /// most 9 s.
    public static func messageDuration(for message: String) -> Double {
        let words = message.split(whereSeparator: { $0.isWhitespace }).count
        return min(9, max(messageSeconds, 2 + Double(words) * 0.4))
    }

    /// 0…1 through a song, or nil when the duration is not known yet.
    public static func trackFraction(position: Double, duration: Double) -> Double? {
        guard position.isFinite, duration.isFinite, duration > 1 else { return nil }
        return min(1, max(0, position / duration))
    }

    /// Where the A ▸ B marker sits (0 = deck A's end of the strip, 1 = deck B's) for a crossfader position of
    /// -1 ... +1. Anything not finite sits in the middle.
    public static func markerPosition(crossfader: Double) -> Double {
        guard crossfader.isFinite else { return 0.5 }
        return min(1, max(0, (crossfader + 1) / 2))
    }

    /// What VoiceOver reads for the strip.
    public var spokenSummary: String {
        if let message { return message }
        func title(_ t: String) -> String { t.isEmpty ? "empty" : t }
        var text = "Deck A: \(title(deckATitle)). Deck B: \(title(deckBTitle))."
        if let live = liveDeck { text += " Deck \(live.rawValue) is on air." }
        if let progress = mixProgress { text += " Mixing, \(Int((progress * 100).rounded())) percent." }
        return text
    }
}

/// Status messages arrive one per change of `statusMessage`; some code swaps the message for a moment and puts the
/// old one back in the same turn (a lesson queues songs quietly). The strip must not announce the restored message
/// again, so a burst that ends where it started shows nothing.
public enum HeaderStatusBurst {
    /// The message to show for the changes seen in one turn (`burst`, oldest first), given the message before them.
    public static func resolve(previous: String?, burst: [String]) -> String? {
        guard let last = burst.last else { return nil }
        if burst.count > 1, last == previous { return nil }
        return HeaderStatusStrip.sanitized(last)
    }
}

// MARK: - The AI DJ key

/// The header's AI DJ key: its LED and its second line.
public enum HeaderAIDJKeyCopy {
    /// "Ethiopian · mix in 1:25" when the session says so, otherwise a short invitation.
    public static func subtitle(for status: AIDJKeyStatus) -> String {
        let detail = status.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty { return detail }
        return status.isOn ? "On" : "Off · tap to set up"
    }

    /// The help text: what a click does and where the on / off switch is.
    public static func help(for status: AIDJKeyStatus) -> String {
        status.isOn
            ? "AI DJ is on. Click for its setup; right-click to turn it off or skip to the next mix"
            : "AI DJ is off. Click for its setup; right-click to turn it on"
    }
}

// MARK: - The centre of the header at a given width

/// Widths of the header's pieces, so the layout adds up at 1320 and up (all in points).
public enum HeaderLayoutMetrics {
    public static let height: Double = 50
    public static let keyHeight: Double = 38
    public static let aiDJKeyWidth: Double = 262
    public static let aiDJKeyWidthNarrow: Double = 224
    public static let masterWidth: Double = 196
    public static let masterWidthNarrow: Double = 170
    public static let recordKeyWidth: Double = 74
    public static let iconKeySize: Double = 34
    public static let stripMinWidth: Double = 200
    public static let spacing: Double = 12
    public static let sidePadding: Double = 14
    public static let lyraWidth: Double = 92

    /// Total width the fixed pieces take (everything but the strip), for tests and for the narrow switch.
    public static func fixedWidth(isNarrow: Bool, showsRecord: Bool) -> Double {
        var pieces = [lyraWidth, isNarrow ? aiDJKeyWidthNarrow : aiDJKeyWidth, isNarrow ? masterWidthNarrow : masterWidth,
                      iconKeySize, iconKeySize]
        if showsRecord { pieces.append(recordKeyWidth) }
        let gaps = Double(pieces.count) * spacing          // one gap before each piece, plus the strip's
        return pieces.reduce(0, +) + gaps + sidePadding * 2
    }
}
