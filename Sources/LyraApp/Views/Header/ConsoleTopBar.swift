import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2). The Advanced console header. See docs/plans/overhaul-ownership.md.
// FROZEN (called by MainConsoleView, U5): `ConsoleTopBar(viewModel:isNarrow:)`. Auto-Compact on short windows is
// measured by U2 itself at the window root in LyraStudioApp.swift, not through a new initializer argument.

/// The Advanced console's top bar (50 pt), seven items (plan §4 Header): Lyra, the AI DJ key, the A ▸ B strip,
/// the master block, Record, Cast and the ⋯ menu (View, Routing, Compact, Settings, Learn Lyra).
@MainActor
struct ConsoleTopBar: View {
    @ObservedObject var viewModel: StudioViewModel
    var isNarrow: Bool

    var body: some View {
        HeaderBar(viewModel: viewModel, isNarrow: isNarrow, showsRecord: true)
    }
}
