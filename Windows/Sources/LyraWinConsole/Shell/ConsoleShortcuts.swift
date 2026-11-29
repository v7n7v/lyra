import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// The console's global keyboard shortcuts (spec §5.1; Mac `ConsoleShortcutButtons` and the app menus). Mac Command
/// maps to Ctrl. The four transport keys (Space, Shift+Space, `[`, `]`) yield to a focused text field and to the song
/// table while it has the keyboard (the model's `CrateTableKeyFocus`); the Ctrl combinations stay live while typing.
/// Everything is off while the first-launch choice is on screen, and per action in Lite (`isActionAllowed`).
@MainActor
enum ConsoleShortcuts {
    // Windows virtual-key codes.
    static let vkOem4: UInt32 = 0xDB   // [
    static let vkOem6: UInt32 = 0xDD   // ]
    static let vkComma: UInt32 = 0xBC
    static let f11: UInt32 = 0x7A

    /// The computer keys that fire the sound pads: Z X C V are Deck A's pads 1-4, M , . / are Deck B's (Mac:
    /// `SoundPadKeyboardMap`, there by physical key code; here by Windows virtual-key code, the same keys on a US layout).
    static let padKeys: [(vk: UInt32, label: String, deck: DeckID, index: Int)] = [
        (0x5A, "Z", .a, 0), (0x58, "X", .a, 1), (0x43, "C", .a, 2), (0x56, "V", .a, 3),
        (0x4D, "M", .b, 0), (0xBC, ",", .b, 1), (0xBE, ".", .b, 2), (0xBF, "/", .b, 3),
    ]

    static func padTarget(forKeyCode vk: UInt32) -> (deck: DeckID, index: Int)? {
        padKeys.first { $0.vk == vk }.map { ($0.deck, $0.index) }
    }

    /// What a key press means, independent of the console (tested).
    enum Action: Equatable {
        case shortcut(ConsoleShortcut)
        case aiDJToggle, aiDJSkip
        case modeLite, modeAdvanced
        case fullscreen
    }

    static func action(for e: KeyEvent) -> Action? {
        let ctrl = e.modifiers.contains(.control), shift = e.modifiers.contains(.shift), alt = e.modifiers.contains(.alt)
        if alt { return nil }
        if ctrl {
            switch e.keyCode {
            case 0x52: return shift ? nil : .shortcut(.toggleRecording)      // R
            case 0x4C: return shift ? nil : .shortcut(.toggleLibrary)        // L
            case 0x4B: return shift ? nil : .shortcut(.openSearchK)          // K
            case 0x46: return shift ? nil : .shortcut(.openSearchF)          // F
            case 0x4D: return shift ? .shortcut(.mixNow) : nil               // Shift+M
            case 0x41: return shift ? .aiDJToggle : nil                      // Shift+A
            case Key.right: return shift ? .aiDJSkip : nil
            case vkComma: return shift ? nil : .shortcut(.settings)
            case 0x31: return shift ? nil : .modeLite
            case 0x32: return shift ? nil : .modeAdvanced
            default: return nil
            }
        }
        switch e.keyCode {
        case Key.space: return .shortcut(shift ? .playPauseB : .playPauseA)
        case vkOem4: return shift ? nil : .shortcut(.nudgeLeft)
        case vkOem6: return shift ? nil : .shortcut(.nudgeRight)
        case Key.escape: return .shortcut(.escape)
        case f11: return .fullscreen
        default: return nil
        }
    }

    /// A pad key goes down: fires the pad (press = fire; a holdable sound loops until the key comes up). Only while that
    /// deck is in Sounds mode, the Advanced console is showing, and no text field, the song table, a menu or a running
    /// lesson has the keyboard. Never with Ctrl or Alt (those are shortcuts). A held key does not repeat the sound.
    static func handlePadKeyDown(_ e: KeyEvent, console: ConsoleRootView) -> Bool {
        guard let target = padTarget(forKeyCode: e.keyCode) else { return false }
        // A key already down is ours until released: swallow its auto-repeat.
        if console.heldPadKeys[e.keyCode] != nil { return true }
        guard !e.modifiers.contains(.control), !e.modifiers.contains(.alt), !e.isRepeat else { return false }
        let model = console.model
        guard model.padMode(target.deck) == .sounds,
              !model.needsInterfaceModeChoice,
              !SoundPadKeyboardMap.tutorialBlocksPads(model.tutorial.state),
              model.interfaceMode == .advanced,
              !console.deckA.isHidden,
              !console.popupLayer.isOpen,
              !(console.window?.firstResponder is TextField),
              CrateTableKeyFocus.owner == nil else { return false }
        console.heldPadKeys[e.keyCode] = target
        console.setPadKeyHeld(target.deck, target.index, true)
        model.firePad(target.deck, index: target.index)
        return true
    }

    /// A pad key comes up: always lets go of the pad it fired, whatever has the keyboard now.
    static func handlePadKeyUp(_ e: KeyEvent, console: ConsoleRootView) -> Bool {
        guard let target = console.heldPadKeys.removeValue(forKey: e.keyCode) else { return false }
        console.setPadKeyHeld(target.deck, target.index, false)
        console.model.releasePad(target.deck, index: target.index)
        return true
    }

    /// Runs the shortcut a key press stands for. Returns true when the key was used (the window then swallows it).
    static func handle(_ e: KeyEvent, console: ConsoleRootView) -> Bool {
        if handlePadKeyDown(e, console: console) { return true }
        guard let action = action(for: e) else { return false }
        // Holding a key repeats only the crossfader nudges; a repeat of anything else is swallowed, not run again.
        if e.isRepeat, action != .shortcut(.nudgeLeft), action != .shortcut(.nudgeRight) { return true }
        let model = console.model
        if model.needsInterfaceModeChoice { return false }
        // The popup layer owns Esc and the arrow keys while it is open.
        if console.popupLayer.isOpen { return false }
        let typing = console.window?.firstResponder is TextField
        let context = ConsoleShortcutContext(blocksTransportInFull: model.interfaceMode == .lite, isTypingInTextInput: typing)
        switch action {
        case .shortcut(let s):
            if s == .escape, OverlayAdapter.handleEscape(model: model) { return true }
            return model.performConsoleShortcut(s, context: context)
        case .aiDJToggle:
            guard model.isActionAllowed(.autopilot) else { return true }
            model.toggleAIDJ()
            return true
        case .aiDJSkip:
            guard model.isActionAllowed(.autopilot) else { return true }
            model.skipAIDJ()
            return true
        case .modeLite:
            model.chooseHeaderMenuItem(.viewLite)
            return true
        case .modeAdvanced:
            model.chooseHeaderMenuItem(.viewAdvanced)
            return true
        case .fullscreen:
            console.window?.toggleFullscreen()
            return true
        }
    }
}
