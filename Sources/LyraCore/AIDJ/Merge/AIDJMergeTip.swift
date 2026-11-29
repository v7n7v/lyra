import Foundation

/// The one-time tip after the AI DJ merge (docs/plans/ai-dj-merge-clean-console-plan.md §8, muscle memory): people who
/// knew the old AUTO row and the A/B target key are told once where those went. It is shown once per user, only to
/// users whose settings file predates the merge (`StudioSettings.mergeTipShown` decodes false only for such a file),
/// never on a fresh install.
public enum AIDJMergeTip {
    /// Plain English, one quiet message.
    public static let message = "AUTO is now the AI DJ key in the mixer. Its options moved to the AI DJ setup (top bar). "
        + "Moves aim at the deck you touched last."

    /// True when the tip is still owed and may show now. While the first-launch Lite / Advanced choice is on screen
    /// it waits (and stays owed), so it never competes with that choice.
    public static func isDue(_ settings: StudioSettings, needsInterfaceModeChoice: Bool) -> Bool {
        !settings.mergeTipShown && !needsInterfaceModeChoice
    }

    /// Returns the tip when it is due and marks it shown in `settings` (the caller saves them), so it shows once.
    /// Returns nil, changing nothing, when it is not due.
    public static func take(from settings: inout StudioSettings, needsInterfaceModeChoice: Bool) -> String? {
        guard isDue(settings, needsInterfaceModeChoice: needsInterfaceModeChoice) else { return nil }
        settings.mergeTipShown = true
        return message
    }
}
