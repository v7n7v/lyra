import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LyraCore

// Overhaul FROZEN contracts, app side (C0). Nobody edits this file during the waves.
// Implemented by: E5 (keycap poses and metrics, in Theme/HardwareKeycap.swift). Consumed by: U1, U2, U3, U6
// (keycaps), U4 / U5 / U6 (crate drags). See docs/plans/overhaul-ownership.md.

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
    public static let standard = KeycapMetrics(cornerRadius: 11, wallHeight: 6, latchedDrop: 4)
    /// Small keys (mixer menus, row keycaps A / B / + in the song table).
    public static let small = KeycapMetrics(cornerRadius: 7, wallHeight: 3, latchedDrop: 2)
}

// MARK: - Waveform stage layout (U4 implements, U5 chooses)

/// How the stage is laid out. `overviewsOnly` is the crate's Full height on small screens.
public enum WaveformStageLayout: Sendable, Equatable {
    case standard
    case expanded
    case overviewsOnly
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
