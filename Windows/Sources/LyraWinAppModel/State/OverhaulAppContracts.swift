import Foundation
import LyraCore

// Mac: Sources/LyraApp/Overhaul/OverhaulAppContracts.swift (the frozen app-side contracts of the console overhaul).
// The value types are the same; the AppKit pieces (`CrateDragItem` over `NSItemProvider`, `CrateTableKeyFocus` over
// `NSApp.keyWindow?.firstResponder`) are replaced by plain registration, since the Windows UI owns its own drag and
// focus plumbing. A crate drag travels as the validated "lyra-track:" text of `CrateTrackDrag(dragText:)`.

// MARK: - Hardware keycaps (C5)

/// The physical state of a keycap. Light still lives only in the LED and the lit legend.
public enum KeycapPose: Sendable, Equatable {
    /// Full wall height.
    case rest
    /// An on/off key that is on: the face sits about 4 pt lower and the LED is on.
    case latched
    /// Momentary press: fully sunk, inner shadow, face slightly darker.
    case pressed
}

/// Keycap construction sizes. The visible wall must not grow the layout: the wall is drawn inside the key's frame.
public struct KeycapMetrics: Sendable, Equatable {
    public var cornerRadius: Double
    /// Wall height at rest.
    public var wallHeight: Double
    /// How far a latched face drops.
    public var latchedDrop: Double

    public init(cornerRadius: Double, wallHeight: Double, latchedDrop: Double) {
        self.cornerRadius = cornerRadius
        self.wallHeight = wallHeight
        self.latchedDrop = latchedDrop
    }

    /// Deck, mixer and header keys.
    public static let standard = KeycapMetrics(cornerRadius: 11, wallHeight: 6, latchedDrop: 4)
    /// Small keys (mixer menus, row keycaps A / B / + in the song table).
    public static let small = KeycapMetrics(cornerRadius: 7, wallHeight: 3, latchedDrop: 2)
}

// MARK: - Waveform stage layout

/// How the stage is laid out. `overviewsOnly` is the crate's Full height on small screens; `compact` is the collapsed
/// console on a short window (the lanes sized to the height the stage is given, `WaveformStageMath.compactMetrics`).
public enum WaveformStageLayout: Sendable, Equatable {
    case standard
    case expanded
    case overviewsOnly
    case compact
}

// MARK: - Song table keys

/// The console keys that the song table takes over while it has keyboard focus.
public enum CrateTableConsoleKey: Sendable, Equatable, CaseIterable {
    /// Space (plays / pauses deck A elsewhere).
    case space
    /// Shift+Space (plays / pauses deck B elsewhere).
    case shiftSpace
    /// `[` (nudges the crossfader left elsewhere).
    case nudgeLeft
    /// `]` (nudges the crossfader right elsewhere).
    case nudgeRight
}

/// Focus marker for the song table. While the table has keyboard focus it registers itself here, and the console's
/// shortcuts do not play / pause a deck or nudge the crossfader for these keys: they hand them to the owner instead,
/// so pressing Space while browsing never toggles a deck (the live deck included).
@MainActor
public protocol CrateTableKeyOwner: AnyObject {
    /// A console key arrived while this table had the keyboard.
    func handleConsoleKey(_ key: CrateTableConsoleKey)
}

/// Finds the song table when it holds keyboard focus.
@MainActor
public enum CrateTableKeyFocus {
    /// The table that holds the keyboard now (nil when none does). The Windows table sets it on focus and clears it
    /// on blur.
    public static weak var owner: (any CrateTableKeyOwner)?

    /// Hands `key` to the focused song table. Returns true when the table took it (the console then does nothing).
    @discardableResult
    public static func route(_ key: CrateTableConsoleKey) -> Bool {
        guard let owner else { return false }
        owner.handleConsoleKey(key)
        return true
    }
}
