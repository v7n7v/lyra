import Foundation

// Overhaul ownership: U1 (wave 2). The mixer's one moves row: Drop / Echo / Brake aimed at a deck, then Mix now.
// Pure labels and "is this move running on that deck" logic, so the keycaps stay thin views.

public enum MixerMove: String, CaseIterable, Sendable, Identifiable {
    case drop
    case echo
    case brake

    public var id: String { rawValue }

    /// The key's name ("Drop"; the target letter follows it).
    public var title: String {
        switch self {
        case .drop: return "Drop"
        case .echo: return "Echo"
        case .brake: return "Brake"
        }
    }

    /// The word the running move puts in `activeStuntLabel` ("DROP • DECK A").
    public var marker: String {
        switch self {
        case .drop: return "DROP"
        case .echo: return "ECHO"
        case .brake: return "BRAKE"
        }
    }

    /// What the move does, for the tooltip.
    public var summary: String {
        switch self {
        case .drop: return "a bass drop: the low end builds, then hits"
        case .echo: return "an echo freeze: the deck trails off into its own echo"
        case .brake: return "a vinyl brake: the deck spins down"
        }
    }

    /// The deck a running move is on, read from the running move's label ("ECHO • DECK B"), nil when none runs.
    public static func runningDeck(in activeStunt: String?) -> DeckID? {
        guard let activeStunt else { return nil }
        if activeStunt.hasSuffix("DECK B") { return .b }
        if activeStunt.hasSuffix("DECK A") { return .a }
        return nil
    }

    /// The key lights only while this move runs on the deck the key aims at. A move still running on the other deck
    /// is shown in the top-bar stunt banner.
    public func isLit(activeStunt: String?, target: DeckID) -> Bool {
        guard let activeStunt, activeStunt.contains(marker) else { return false }
        return Self.runningDeck(in: activeStunt) == target
    }

    /// "Drop A".
    public func label(target: DeckID) -> String { "\(title) \(target.rawValue)" }

    /// The tooltip: always names the deck a tap will hit and how to aim at the other one.
    public func help(target: DeckID) -> String {
        let other = MovesTargetRules.other(than: target).rawValue
        return "\(title) on Deck \(target.rawValue): \(summary). Click the letter to aim at Deck \(other) instead; touching a deck aims here at it."
    }
}

/// The crossfader's right-click menu (Blend / Power / Cut), as rows ready to show.
public struct CrossfaderCurveEntry: Equatable, Sendable, Identifiable {
    public var id: String { curve.rawValue }
    public var curve: CrossfaderCurve
    public var title: String
    public var caption: String
    public var isChecked: Bool

    public static func entries(current: CrossfaderCurve) -> [CrossfaderCurveEntry] {
        CrossfaderCurve.allCases.map { curve in
            CrossfaderCurveEntry(curve: curve, title: curve.rawValue, caption: caption(for: curve), isChecked: curve == current)
        }
    }

    public static func caption(for curve: CrossfaderCurve) -> String {
        switch curve {
        case .smoothBlend: return "A straight fade: both songs are at half in the middle"
        case .constantPower: return "Even loudness through the middle (the default)"
        case .sharpCut: return "Full volume almost to the edge, for quick cuts and scratching"
        }
    }

    /// The tooltip of the crossfader, which says where the curve lives now.
    public static func crossfaderHelp(current: CrossfaderCurve) -> String {
        "Crossfader: \(current.rawValue) curve. Double-click centres it; right-click for the curve."
    }
}
