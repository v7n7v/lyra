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

    /// Runs the shortcut a key press stands for. Returns true when the key was used (the window then swallows it).
    static func handle(_ e: KeyEvent, console: ConsoleRootView) -> Bool {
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
