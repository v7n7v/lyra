import Foundation

// Overhaul ownership: U5 (wave 2). Scaffold placeholder for the crate height rules (crate plan §3 "Three heights",
// §10 small screens). FROZEN: the names below. U5 sets the real numbers and tests them.

public enum CrateBrowseRules {
    /// Below this window height Browse becomes Full by itself.
    public static let fullBelowHeight: Double = 900
    /// Browse must show at least this many song rows (else Full).
    public static let minimumRows = 8
    /// The collapsed strip's height.
    public static let collapsedHeight: Double = 40

    /// The state actually shown for a requested state at a window height. Placeholder: as requested.
    public static func effectiveState(requested: CrateBrowseState, windowHeight: Double) -> CrateBrowseState {
        requested
    }
}
