import SwiftUI
import LyraCore

// Overhaul ownership: U4 (wave 2). The waveform options in Settings (waveform plan §6): style RGB (default) /
// 3-band / Simple, default zoom, bar numbers, the AI DJ mix window.
// FROZEN: `WaveformSettingsSection(viewModel:)` (placed in the General tab of StudioSettingsView by the scaffold).
// Scaffold placeholder: shows nothing yet.

@MainActor
struct WaveformSettingsSection: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View { EmptyView() }
}
