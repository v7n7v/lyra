import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). The song table (crate plan §3 table, §4 interaction, §6): an NSTableView
// wrapped for SwiftUI with reused row views, the columns, mini RGB waveforms (cached CGImages from the overview
// mip level), deck edges and ON A / ON B tags, played dimming, row keycaps A / B / +, keyboard (1 / 2, Return,
// ⇧Return, Space), drags onto lanes and Up next (`CrateDragItem`), the context menu.
// FROZEN: `SongTableView(viewModel:rows:sort:showsWaveform:showsEnergy:)`. U5 embeds it; L1's Lite crate
// passes `showsWaveform: false, showsEnergy: false`. Scaffold placeholder: draws nothing (unused).

@MainActor
struct SongTableView: View {
    @ObservedObject var viewModel: StudioViewModel
    var rows: [SongTableRow]
    @Binding var sort: TrackSort
    var showsWaveform: Bool = true
    var showsEnergy: Bool = true

    var body: some View { EmptyView() }
}
