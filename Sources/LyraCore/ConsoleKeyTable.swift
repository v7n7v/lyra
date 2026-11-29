import Foundation

/// One keyboard shortcut of the console or the menus.
public struct ConsoleKey: Equatable, Sendable {
    /// The character the shortcut is declared with ("" for keys with no character: Return, Escape).
    public let character: String
    /// The US keyboard's physical key code (`NSEvent.keyCode`), the way the sound-pad keys are matched.
    public let keyCode: UInt16
    /// True when the shortcut needs Command (so the bare key stays free).
    public let usesCommand: Bool
    public let action: String
}

/// Every keyboard shortcut the console and the menus declare, in one table. The views build their shortcuts from it
/// (`ConsoleShortcutButtons`, the menu commands), and the sound pads' keys are tested against it, so a new shortcut
/// cannot land on a pad key without a test failing.
public enum ConsoleKeyTable {
    public static let playPause = ConsoleKey(character: " ", keyCode: 49, usesCommand: false, action: "Play / pause (Shift: Deck B)")
    public static let crossfaderLeft = ConsoleKey(character: "[", keyCode: 33, usesCommand: false, action: "Crossfader nudge left")
    public static let crossfaderRight = ConsoleKey(character: "]", keyCode: 30, usesCommand: false, action: "Crossfader nudge right")
    public static let escape = ConsoleKey(character: "", keyCode: 53, usesCommand: false, action: "Collapse / exit")
    public static let defaultAction = ConsoleKey(character: "", keyCode: 36, usesCommand: false, action: "Default button")

    public static let recording = ConsoleKey(character: "r", keyCode: 15, usesCommand: true, action: "Record")
    public static let library = ConsoleKey(character: "l", keyCode: 37, usesCommand: true, action: "Open or close the crate")
    public static let crateSearch = ConsoleKey(character: "k", keyCode: 40, usesCommand: true, action: "Search the crate")
    public static let crateFind = ConsoleKey(character: "f", keyCode: 3, usesCommand: true, action: "Search the crate")
    public static let mixNow = ConsoleKey(character: "m", keyCode: 46, usesCommand: true, action: "Mix now (Command-Shift)")
    public static let settings = ConsoleKey(character: ",", keyCode: 43, usesCommand: true, action: "Studio Settings")
    public static let liteMode = ConsoleKey(character: "1", keyCode: 18, usesCommand: true, action: "Lite mode")
    public static let advancedMode = ConsoleKey(character: "2", keyCode: 19, usesCommand: true, action: "Advanced mode")
    public static let autopilot = ConsoleKey(character: "a", keyCode: 0, usesCommand: true, action: "Start / stop Autopilot (Command-Shift)")

    public static let all: [ConsoleKey] = [
        playPause, crossfaderLeft, crossfaderRight, escape, defaultAction,
        recording, library, crateSearch, crateFind, mixNow, settings, liteMode, advancedMode, autopilot,
    ]

    /// The keys that work with no modifier: a sound pad may never sit on one of these.
    public static var bareKeyCodes: Set<UInt16> { Set(all.filter { !$0.usesCommand }.map(\.keyCode)) }

    /// The keys that need Command: a pad key may share one of these only because pads ignore Command.
    public static var commandKeyCodes: Set<UInt16> { Set(all.filter(\.usesCommand).map(\.keyCode)) }
}
