import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LyraCore
import LyraStyle

// Overhaul FROZEN contracts, app side (C0). Nobody edits this file during the waves.
// Implemented by: E5 (keycap poses and metrics, in Theme/HardwareKeycap.swift). Consumed by: U1, U2, U3, U6
// (keycaps), U4 / U5 / U6 (crate drags), U5 / U6 (song table keys). See docs/plans/overhaul-ownership.md.

// MARK: - Hardware keycaps (C5)

/// The physical state of a keycap (plan §5 "States"). Light still lives only in the LED and the lit legend.
public enum KeycapPose: Sendable, Equatable {
    /// Full wall height.
    case rest
    /// An on/off key that is on: the face sits about 4 pt lower and the LED is on.
    case latched
    /// Momentary press: fully sunk, inner shadow, face slightly darker.
    case pressed
}

/// Keycap construction sizes. The visible wall must not grow the layout (plan §8): the wall is drawn inside the
/// key's frame.
public struct KeycapMetrics: Sendable, Equatable {
    public var cornerRadius: CGFloat
    /// Wall height at rest.
    public var wallHeight: CGFloat
    /// How far a latched face drops.
    public var latchedDrop: CGFloat

    public init(cornerRadius: CGFloat, wallHeight: CGFloat, latchedDrop: CGFloat) {
        self.cornerRadius = cornerRadius
        self.wallHeight = wallHeight
        self.latchedDrop = latchedDrop
    }

    /// Deck, mixer and header keys.
    public static let standard = KeycapMetrics(style: .standard)
    /// Small keys (mixer menus, row keycaps A / B / + in the song table).
    public static let small = KeycapMetrics(style: .small)

    /// The metrics from LyraStyle's numbers (shared with the Windows app).
    public init(style: KeycapMetricsStyle) {
        self.init(cornerRadius: CGFloat(style.cornerRadius), wallHeight: CGFloat(style.wallHeight),
                  latchedDrop: CGFloat(style.latchedDrop))
    }
}

// MARK: - Waveform stage layout (U4 implements, U5 chooses)

/// How the stage is laid out. `overviewsOnly` is the crate's Full height on small screens; `compact` is the collapsed
/// console on a short window (the lanes sized to the height the stage is given, `WaveformStageMath.compactMetrics`).
public enum WaveformStageLayout: Sendable, Equatable {
    case standard
    case expanded
    case overviewsOnly
    case compact
}

// MARK: - Song table keys (U6 conforms; U5's console shortcuts yield to it)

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

/// Focus marker for the song table (U6's `NSTableView` subclass conforms). While the first responder of the key
/// window conforms, `ConsoleShortcutButtons` does not play / pause a deck or nudge the crossfader for these keys: it
/// hands them to the owner instead, so pressing Space while browsing never toggles a deck (the live deck included).
///
/// Owner decision (until the parked P1 lands): Space and Shift+Space are inert in the table; Space previews only once
/// `canPreviewCrateTracks` is true. `[` / `]` are inert in the table too. The owner should route the same keys from
/// its own `keyDown(with:)` to the same code, so the result does not depend on which path AppKit takes first.
@MainActor
public protocol CrateTableKeyOwner: AnyObject {
    /// A console key arrived while this view was the first responder of the key window.
    func handleConsoleKey(_ key: CrateTableConsoleKey)
}

/// Finds the song table when it holds keyboard focus.
@MainActor
public enum CrateTableKeyFocus {
    /// The key window's first responder when it is a `CrateTableKeyOwner`, else nil.
    public static var owner: (any CrateTableKeyOwner)? {
        NSApp.keyWindow?.firstResponder as? any CrateTableKeyOwner
    }

    /// Hands `key` to the focused song table. Returns true when the table took it (the console then does nothing).
    @discardableResult
    public static func route(_ key: CrateTableConsoleKey) -> Bool {
        guard let owner else { return false }
        owner.handleConsoleKey(key)
        return true
    }
}

// MARK: - Crate drags (U6 writes them; U4 lanes, U3 folded decks and U5 Up next read them)

/// Puts a `CrateTrackDrag` on a drag and reads it back from drop providers (plain text, validated).
@MainActor
public enum CrateDragItem {
    /// The item provider for dragging `drag` out of the song table.
    public static func provider(for drag: CrateTrackDrag) -> NSItemProvider {
        NSItemProvider(object: drag.dragText as NSString)
    }

    /// The drop types to accept (`.onDrop(of: CrateDragItem.types, …)`).
    public static let types: [UTType] = [.plainText]

    /// Reads crate songs from dropped providers and calls `handler` on the main actor for each valid one.
    /// Returns true when at least one provider carried text (the drop is accepted; invalid text is ignored).
    @discardableResult
    public static func read(_ providers: [NSItemProvider], handler: @escaping @MainActor @Sendable (CrateTrackDrag) -> Void) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let text: String?
                if let string = item as? String { text = string }
                else if let data = item as? Data { text = String(data: data, encoding: .utf8) }
                else { text = nil }
                guard let text, let drag = CrateTrackDrag(dragText: text) else { return }
                Task { @MainActor in handler(drag) }
            }
        }
        return accepted
    }
}
