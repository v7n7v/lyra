import CLyraWinUI

public struct Modifiers: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: UInt32(LW_MOD_SHIFT))
    public static let control = Modifiers(rawValue: UInt32(LW_MOD_CTRL))
    public static let alt = Modifiers(rawValue: UInt32(LW_MOD_ALT))
    public static let meta = Modifiers(rawValue: UInt32(LW_MOD_META))
}

public enum MouseButton: Int32, Sendable { case left = 0, right = 1, middle = 2 }

public struct MouseEvent {
    /// In the receiving view's local coordinates.
    public var location: Point
    public var button: MouseButton
    public var clickCount: Int
    public var modifiers: Modifiers
    public init(location: Point, button: MouseButton = .left, clickCount: Int = 1, modifiers: Modifiers = []) {
        self.location = location; self.button = button; self.clickCount = clickCount; self.modifiers = modifiers
    }
}

public struct ScrollEvent {
    public var location: Point
    /// Wheel notches; positive dy scrolls content up (wheel away from the user).
    public var dx: Double
    public var dy: Double
    public var modifiers: Modifiers
    public init(location: Point, dx: Double = 0, dy: Double, modifiers: Modifiers = []) {
        self.location = location; self.dx = dx; self.dy = dy; self.modifiers = modifiers
    }
}

public struct KeyEvent {
    /// Windows virtual-key code.
    public var keyCode: UInt32
    public var modifiers: Modifiers
    public var isRepeat: Bool
    public init(keyCode: UInt32, modifiers: Modifiers = [], isRepeat: Bool = false) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.isRepeat = isRepeat
    }
}

/// Windows virtual-key codes used by the toolkit.
public enum Key {
    public static let backspace: UInt32 = 0x08
    public static let tab: UInt32 = 0x09
    public static let `return`: UInt32 = 0x0D
    public static let escape: UInt32 = 0x1B
    public static let space: UInt32 = 0x20
    public static let pageUp: UInt32 = 0x21
    public static let pageDown: UInt32 = 0x22
    public static let end: UInt32 = 0x23
    public static let home: UInt32 = 0x24
    public static let left: UInt32 = 0x25
    public static let up: UInt32 = 0x26
    public static let right: UInt32 = 0x27
    public static let down: UInt32 = 0x28
    public static let delete: UInt32 = 0x2E
}

public enum Cursor: Int32, Sendable {
    case arrow = 0, ibeam, hand, resizeVertical, resizeHorizontal, resizeAll, notAllowed, crosshair
}
