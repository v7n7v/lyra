import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2), then L1 (wave 3). The Lite console header. See docs/plans/overhaul-ownership.md.

/// The Lite console's top bar (50 pt): the same header as the Advanced console without Record. The ⋯ menu there
/// has View, Routing, Settings and Learn Lyra (Lite has no Compact layout).
@MainActor
struct LiteTopBar: View {
    @ObservedObject var viewModel: StudioViewModel
    var isNarrow: Bool

    var body: some View {
        HeaderBar(viewModel: viewModel, isNarrow: isNarrow, showsRecord: false)
    }
}
