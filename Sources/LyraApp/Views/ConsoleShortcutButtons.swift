import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). Console keyboard shortcuts. See docs/plans/overhaul-ownership.md.
// U6 adds no global keys: table keys live in the table. Space, Shift+Space, [ and ] yield to the song table while it
// has focus (`CrateTableKeyFocus.route`, frozen in Overhaul/OverhaulAppContracts.swift); U5 keeps that yield.

/// Hidden keyboard-shortcut buttons shared by both consoles (text fields / web views keep their keys; the song
/// table takes Space, Shift+Space, [ and ] while it has focus).
/// Every action goes through `isActionAllowed`, so in Lite an action with no visible control stays disabled.
@MainActor
struct ConsoleShortcutButtons: View {
    @ObservedObject var viewModel: StudioViewModel

    static var isTypingInTextInput: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if responder is NSTextView { return true }
        let className = NSStringFromClass(type(of: responder))
        return className.contains("WKWebView") || className.contains("WKContentView")
    }

    var body: some View {
        // The first-launch choice owns the keyboard until the user picks a mode.
        let locked = viewModel.needsInterfaceModeChoice
        Group {
            if !viewModel.showFullLibrarySheet && !locked {
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.space),
                          viewModel.isActionAllowed(.playPause) else { return }
                    viewModel.togglePlayPause(.a)
                }
                .keyboardShortcut(" ", modifiers: [])
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.shiftSpace),
                          viewModel.isActionAllowed(.playPause) else { return }
                    viewModel.togglePlayPause(.b)
                }
                .keyboardShortcut(" ", modifiers: [.shift])
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.nudgeLeft),
                          viewModel.isActionAllowed(.crossfaderNudge) else { return }
                    viewModel.nudgeCrossfader(delta: -0.08)
                }
                .keyboardShortcut("[", modifiers: [])
                Button("") {
                    guard !Self.isTypingInTextInput, !CrateTableKeyFocus.route(.nudgeRight),
                          viewModel.isActionAllowed(.crossfaderNudge) else { return }
                    viewModel.nudgeCrossfader(delta: 0.08)
                }
                .keyboardShortcut("]", modifiers: [])
            }
            if !locked {
                Button("") {
                    guard viewModel.isActionAllowed(.recording) else { return }
                    viewModel.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("") {
                    guard viewModel.isActionAllowed(.library) else { return }
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        viewModel.isLibraryExpanded.toggle()
                    }
                }
                .keyboardShortcut("l", modifiers: [.command])
                Button("") {
                    guard viewModel.isActionAllowed(.mixNow) else { return }
                    viewModel.mixNow()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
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
                    if viewModel.showFullLibrarySheet {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                            viewModel.showFullLibrarySheet = false
                        }
                    }
                }
                .keyboardShortcut(.escape, modifiers: [])
                Button("") {
                    viewModel.showSettings.toggle()
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
