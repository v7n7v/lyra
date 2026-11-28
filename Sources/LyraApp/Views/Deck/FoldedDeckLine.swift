import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: U3 (wave 2). The folded deck line the crate shows while browsing (crate plan §3 Browse,
// owner decision 2026-11-28): per deck play, name, time, BPM and key, SYNC; a mini crossfader between the two.
// FROZEN: `FoldedDeckLine(deck:viewModel:)`, `FoldedDecksBar(viewModel:)`, `FoldedDecksBar.height`.
// U5 places `FoldedDecksBar` under the waveforms in Browse. Scaffold placeholder: draws nothing (unused).
// The fold animates with layer transforms only (no per-frame relayout).

@MainActor
struct FoldedDeckLine: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    var body: some View { EmptyView() }
}

@MainActor
struct FoldedDecksBar: View {
    @ObservedObject var viewModel: StudioViewModel

    /// The bar's fixed height (one line).
    static let height: CGFloat = 40

    var body: some View { EmptyView() }
}
