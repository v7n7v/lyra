import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). Console keyboard shortcuts. See docs/plans/overhaul-ownership.md.
// U6 adds no global keys: table keys live in the table. Space, Shift+Space, [ and ] yield to the song table while it
// has focus (`CrateTableKeyFocus.route`, frozen in Overhaul/OverhaulAppContracts.swift); U5 keeps that yield.
// ⌘K and ⌘F open the crate in Browse with the cursor in the search field; Esc collapses it.

extension ConsoleKey {
    /// The SwiftUI key equivalent of a key declared with a character (not for Return or Escape).
    var keyEquivalent: KeyEquivalent { character.first.map { KeyEquivalent($0) } ?? .escape }
}

/// Hidden keyboard-shortcut buttons shared by both consoles (text fields / web views keep their keys; the song
/// table takes Space, Shift+Space, [ and ] while it has focus).
/// Every action goes through `isActionAllowed`, so in Lite an action with no visible control stays disabled.
@MainActor
struct ConsoleShortcutButtons: View {
    @ObservedObject var viewModel: StudioViewModel
    /// The Lite console shows the full crate as a sheet that hides the decks, so the transport keys stay off while it
    /// is open. The Advanced console keeps the decks (folded) and its transport keys in the open crate.
    var blocksTransportInFull = true

    static var isTypingInTextInput: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if responder is NSTextView { return true }
        let className = NSStringFromClass(type(of: responder))
        return className.contains("WKWebView") || className.contains("WKContentView")
    }

    /// A streaming site's page has the keyboard: its own keys (Esc closes its dialogs) are not the console's.
    static var isWebViewFocused: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        let className = NSStringFromClass(type(of: responder))
        return className.contains("WKWebView") || className.contains("WKContentView")
    }

    var body: some View {
        // The first-launch choice owns the keyboard until the user picks a mode.
        let locked = viewModel.needsInterfaceModeChoice
        let transportOn = !(blocksTransportInFull && viewModel.showFullLibrarySheet)
        Group {
            if transportOn && !locked {
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.space),
                          viewModel.isActionAllowed(.playPause) else { return }
                    viewModel.togglePlayPause(.a)
                }
                .keyboardShortcut(ConsoleKeyTable.playPause.keyEquivalent, modifiers: [])
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.shiftSpace),
                          viewModel.isActionAllowed(.playPause) else { return }
                    viewModel.togglePlayPause(.b)
                }
                .keyboardShortcut(ConsoleKeyTable.playPause.keyEquivalent, modifiers: [.shift])
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.nudgeLeft),
                          viewModel.isActionAllowed(.crossfaderNudge) else { return }
                    viewModel.nudgeCrossfader(delta: -0.08)
                }
                .keyboardShortcut(ConsoleKeyTable.crossfaderLeft.keyEquivalent, modifiers: [])
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.nudgeRight),
                          viewModel.isActionAllowed(.crossfaderNudge) else { return }
                    viewModel.nudgeCrossfader(delta: 0.08)
                }
                .keyboardShortcut(ConsoleKeyTable.crossfaderRight.keyEquivalent, modifiers: [])
            }
            if !locked {
                Button("") {
                    guard viewModel.isActionAllowed(.recording) else { return }
                    viewModel.toggleRecording()
                }
                .keyboardShortcut(ConsoleKeyTable.recording.keyEquivalent, modifiers: [.command])
                Button("") {
                    guard viewModel.isActionAllowed(.library) else { return }
                    if blocksTransportInFull {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            viewModel.isLibraryExpanded.toggle()
                        }
                    } else {
                        // Advanced: ⌘L opens the crate (Browse) or collapses it from any height, never animating layout.
                        withCrateRegionSwap {
                            viewModel.crateBrowseState = viewModel.crateBrowseState == .collapsed ? .browse : .collapsed
                        }
                    }
                }
                .keyboardShortcut(ConsoleKeyTable.library.keyEquivalent, modifiers: [.command])
                // ⌘K and ⌘F: the one search field, with the cursor in it (the Advanced console's crate).
                if !blocksTransportInFull {
                    Button("") {
                        guard viewModel.isActionAllowed(.library) else { return }
                        withCrateRegionSwap { viewModel.openCrateSearch() }
                    }
                    .keyboardShortcut(ConsoleKeyTable.crateSearch.keyEquivalent, modifiers: [.command])
                    Button("") {
                        guard viewModel.isActionAllowed(.library) else { return }
                        withCrateRegionSwap { viewModel.openCrateSearch() }
                    }
                    .keyboardShortcut(ConsoleKeyTable.crateFind.keyEquivalent, modifiers: [.command])
                }
                Button("") {
                    guard viewModel.isActionAllowed(.mixNow) else { return }
                    viewModel.mixNow()
                }
                .keyboardShortcut(ConsoleKeyTable.mixNow.keyEquivalent, modifiers: [.command, .shift])
                Button("") {
                    // Esc always gets the learner out of Learn Lyra first (stopping a demo on the way).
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
                    if blocksTransportInFull {
                        // Lite: Esc closes the full crate sheet, as it always did.
                        if viewModel.showFullLibrarySheet {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                                viewModel.showFullLibrarySheet = false
                            }
                        }
                    } else if CrateSearchFocus.isNaming {
                        // A crate name is being typed in the sidebar: Esc cancels that, not the crate.
                        CrateSearchFocus.cancelNamingRequests.send()
                    } else if CrateSearchFocus.isFocused, !viewModel.crateShell.searchText.isEmpty {
                        // The search field has the keyboard and text in it: Esc clears the search first.
                        viewModel.crateShell.searchText = ""
                    } else if viewModel.crateBrowseState != .collapsed, !Self.isWebViewFocused {
                        // Advanced: Esc collapses the crate (a streaming page that has the keyboard keeps its own Esc).
                        withCrateRegionSwap { viewModel.collapseCrate() }
                    }
                }
                .keyboardShortcut(.escape, modifiers: [])
                Button("") {
                    viewModel.showSettings.toggle()
                }
                .keyboardShortcut(ConsoleKeyTable.settings.keyEquivalent, modifiers: [.command])
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
