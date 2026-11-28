import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// Root DJ console: top bar, waveform stage,
/// proportional decks + 404pt mixer, slim bottom crate dock, and full-height YT Music Sign-In sheet.
@MainActor
public struct MainConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                AmbientBackdropHost(
                    telemetry: viewModel.telemetry,
                    crossfader: viewModel.masterParams.crossfader,
                    isPlayingA: viewModel.deckA.isPlaying,
                    isPlayingB: viewModel.deckB.isPlaying,
                    theme: theme
                )

                VStack(spacing: 10) {
                    ConsoleTopBar(viewModel: viewModel, isNarrow: proxy.size.width < 1480)
                        .layoutPriority(2)

                    // Short windows drop the waveform strip (like Compact mode) so the
                    // decks, mixer and library dock always fit without overlapping.
                    if !viewModel.isCompactMode && proxy.size.height >= 920 {
                        WaveformStageHost(
                            telemetry: viewModel.telemetry,
                            viewModel: viewModel,
                            expandedMode: !viewModel.isLibraryExpanded && proxy.size.height >= 1060
                        )
                        .layoutPriority(2)
                    }

                    HStack(alignment: .top, spacing: 14) {
                        DeckView(deck: .a, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                        MixerCenterView(viewModel: viewModel)
                            .frame(width: 412)
                            .fixedSize(horizontal: false, vertical: true)
                        DeckView(deck: .b, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                    }
                    .layoutPriority(1)

                    // The AI DJ Live Strip (only while a set is active) takes its height from the crate's flexible
                    // space: collapsed, from the gap above the dock; open, from the crate itself (AIDJStripDock).
                    if !viewModel.isLibraryExpanded {
                        AIDJCollapsedStripSlot(session: viewModel.aiDJSession)
                    }

                    AIDJStripDock(session: viewModel.aiDJSession, isCrateExpanded: viewModel.isLibraryExpanded) {
                        LibraryDrawerView(viewModel: viewModel, isFullOverlay: false)
                    }
                    .layoutPriority(viewModel.isLibraryExpanded ? 0 : 2)
                }
                .padding(.top, 26)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)

                if viewModel.showFullLibrarySheet {
                    FullLibraryOverlay(viewModel: viewModel, size: proxy.size)
                }
            }
        }
        .frame(minWidth: 1320, minHeight: 840)
        .background(ConsoleShortcutButtons(viewModel: viewModel))
        .sheet(isPresented: $viewModel.showSettings) {
            StudioSettingsView(viewModel: viewModel)
        }
        .tutorialOverlay(viewModel: viewModel)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

@MainActor
struct AmbientBackdropHost: View {
    let telemetry: TelemetryStore
    var crossfader: Float
    var isPlayingA: Bool
    var isPlayingB: Bool
    var theme: StudioColorTheme

    var body: some View {
        StudioBackdrop(
            crossfader: crossfader,
            bassEnergyA: 0,
            bassEnergyB: 0,
            isPlayingA: isPlayingA,
            isPlayingB: isPlayingB,
            theme: theme
        )
    }
}
