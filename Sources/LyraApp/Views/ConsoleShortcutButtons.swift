import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// The console's plain keys: Space and Shift+Space play the decks, [ and ] move the crossfader, Esc steps back. The keys
// with ⌘ belong to menu commands, so they can be found there (`ConsoleCommands`); only ⌘K, the second key for the search,
// is here, because a menu command shows one key. A text field or a web page keeps its keys, and the song table takes
// Space, Shift+Space, [ and ] while it has the keyboard (`CrateTableKeyFocus.route`).

extension ConsoleKey {
    /// The SwiftUI key equivalent of a key declared with a character (not for Return or Escape).
    var keyEquivalent: KeyEquivalent { character.first.map { KeyEquivalent($0) } ?? .escape }
}

/// Hidden buttons that carry the keys.
@MainActor
struct ConsoleShortcutButtons: View {
    let viewModel: StudioViewModel

    static var isTypingInTextInput: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || isWebViewFocused
    }

    /// A streaming site's page has the keyboard: its own keys (Esc closes its dialogs) are not the console's.
    static var isWebViewFocused: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        let className = NSStringFromClass(type(of: responder))
        return className.contains("WKWebView") || className.contains("WKContentView")
    }

    var body: some View {
        Group {
            key(ConsoleKeyTable.playPause, table: .space) { viewModel.togglePlayPause(.a) }
            key(ConsoleKeyTable.playPause, modifiers: [.shift], table: .shiftSpace) { viewModel.togglePlayPause(.b) }
            key(ConsoleKeyTable.crossfaderLeft, table: .nudgeLeft) { viewModel.nudgeCrossfader(delta: -0.08) }
            key(ConsoleKeyTable.crossfaderRight, table: .nudgeRight) { viewModel.nudgeCrossfader(delta: 0.08) }
            Button("") { viewModel.openCrateSearch() }
                .keyboardShortcut(ConsoleKeyTable.crateSearch.keyEquivalent, modifiers: [.command])
            Button("") { stepBack() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func key(_ key: ConsoleKey, modifiers: EventModifiers = [], table: CrateTableConsoleKey,
                     action: @escaping @MainActor () -> Void) -> some View {
        Button("") {
            guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(table) else { return }
            action()
        }
        .keyboardShortcut(key.keyEquivalent, modifiers: modifiers)
    }

    /// Esc leaves one thing at a time: the tour offer, a lesson (stopping a demo on the way), a crate name being typed, a
    /// search, then the bigger list.
    private func stepBack() {
        if TutorialTourOffer.shared.isVisible {
            TutorialTourOffer.shared.decline()
            return
        }
        switch viewModel.tutorial.state {
        case .running, .finished:
            viewModel.tutorial.stopDemo()
            viewModel.tutorial.exit()
            return
        case .idle, .picker:
            break
        }
        if CrateSearchFocus.isNaming {
            CrateSearchFocus.cancelNamingRequests.send()
        } else if CrateSearchFocus.isFocused, !viewModel.crateShell.searchText.isEmpty {
            viewModel.crateShell.searchText = ""
        } else if !Self.isWebViewFocused {
            viewModel.setListBig(false)
        }
    }
}
