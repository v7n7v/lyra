import SwiftUI
import AppKit
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The Advanced console's layout (crate plan §3 "Three heights"):
//  - Collapsed: the waveform stage, the two decks with the mixer between them, and the crate's one 40 pt strip. Below
//    920 pt the stage is the compact one, sized to the room the decks leave (`CompactCollapsedRegion`).
//  - Browse (the default when the crate opens): the waveforms stay on top, the decks fold into the one-line bar, the
//    crate fills the rest.
//  - Full: Browse with the lanes shrunk to overviews. A requested Browse turns into Full by itself on a short window
//    (`CrateBrowseRules`).
// `CrateShellLayout` decides; this view draws. The crate's height stays stored in `isLibraryExpanded` /
// `showFullLibrarySheet` (the menu and the lessons write them).

/// Root DJ console: top bar, waveform stage, then either the two decks with the mixer and the crate strip, or the
/// folded decks and the open crate.
@MainActor
public struct MainConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    /// The console starts with the crate collapsed (the decks are the instrument); applied once per launch.
    private static var appliedLaunchState = false

    public var body: some View {
        GeometryReader { proxy in
            let layout = CrateShellLayout.make(
                requested: viewModel.crateBrowseState, width: proxy.size.width, height: proxy.size.height,
                isCompactMode: Self.userChoseCompact(viewModel))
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

                    // The waveforms stay on top while the crate is open. Short windows with the crate collapsed draw
                    // the compact stage inside the collapsed region instead (sized to the room the decks leave);
                    // Compact mode drops the stage.
                    if layout.stage != .hidden && layout.stage != .compact {
                        WaveformStageHost(
                            telemetry: viewModel.telemetry,
                            viewModel: viewModel,
                            expandedMode: layout.stage == .expanded,
                            layout: Self.stageLayout(layout.stage)
                        )
                        .layoutPriority(2)
                        // The stage's height change is a cut, never an animated relayout.
                        .transaction { $0.animation = nil }
                    }

                    // Every branch fills this region, so a change of height swaps views (opacity and a small scale on
                    // the render server) and never animates the table's frame.
                    ZStack(alignment: .top) {
                        if layout.showsDecks {
                            collapsedRegion(compactStage: layout.stage == .compact)
                                .transaction(value: layout.showsDecks) { $0.animation = nil }
                                .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                        } else {
                            openRegion(layout, windowWidth: proxy.size.width)
                                .transaction(value: layout.showsDecks) { $0.animation = nil }
                                .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                        }
                    }
                    // Only the insert / remove transitions animate (render-server opacity and scale). The animation sits
                    // inside the frame and the nil transaction outside it, so the frame itself is never animated.
                    .animation(.easeInOut(duration: 0.22), value: layout.showsDecks)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transaction { $0.animation = nil }
                }
                .padding(.top, 26)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
        }
        .frame(minWidth: 1320, minHeight: 840)
        .background(ConsoleShortcutButtons(viewModel: viewModel, blocksTransportInFull: false))
        .sheet(isPresented: $viewModel.showSettings) {
            StudioSettingsView(viewModel: viewModel)
        }
        .tutorialOverlay(viewModel: viewModel)
        .onAppear(perform: applyLaunchState)
        // A write to the old tab from outside (the menu's Show Queue, a lesson, adding a service) moves the crate.
        // The menu's "Hide Library" only writes `isLibraryExpanded`: in Full that has to collapse the crate too.
        .onChange(of: viewModel.isLibraryExpanded) { _, expanded in
            if !expanded, viewModel.showFullLibrarySheet { withCrateRegionSwap { viewModel.collapseCrate() } }
        }
        .onReceive(viewModel.crateTabChanges) { viewModel.crateShellFollowsLibraryTab($0) }
        // The "YouTube Music Sign-In Studio" menu command opens the full crate on the site it names.
        .onChange(of: viewModel.showFullLibrarySheet) { _, isFull in
            guard isFull else { return }
            let shell = viewModel.crateShell
            if shell.fullRequestedFromShell {
                shell.fullRequestedFromShell = false
            } else if let service = viewModel.selectedLibraryTab.streamingService, shell.source.streamingService == nil {
                shell.select(.streaming(service))
            }
        }
    }

    // MARK: Regions

    /// The two decks with the mixer between them, and the crate's strip below. On a short window (`compactStage`) the
    /// compact waveform stage sits above the decks, in the room the decks, the mixer and the strips leave.
    @ViewBuilder
    private func collapsedRegion(compactStage: Bool) -> some View {
        if compactStage {
            CompactCollapsedRegion(session: viewModel.aiDJSession) {
                WaveformStageHost(telemetry: viewModel.telemetry, viewModel: viewModel, expandedMode: false,
                                  layout: .compact)
            } decks: {
                deckRow
            } dock: {
                collapsedDock
            }
        } else {
            VStack(spacing: 10) {
                deckRow
                    .layoutPriority(1)

                // The AI DJ Live Strip (only while a set is active) takes its height from the gap above the crate strip.
                AIDJCollapsedStripSlot(session: viewModel.aiDJSession)

                collapsedDock
                    .layoutPriority(2)
            }
        }
    }

    private var deckRow: some View {
        HStack(alignment: .top, spacing: 14) {
            DeckView(deck: .a, viewModel: viewModel)
                .frame(maxWidth: .infinity)
            MixerCenterView(viewModel: viewModel)
                .frame(width: 412)
                .fixedSize(horizontal: false, vertical: true)
            DeckView(deck: .b, viewModel: viewModel)
                .frame(maxWidth: .infinity)
        }
    }

    private var collapsedDock: some View {
        AIDJStripDock(session: viewModel.aiDJSession, isCrateExpanded: false) {
            CrateCollapsedStrip(viewModel: viewModel)
        }
    }

    /// The folded decks (play, name, time, BPM and key, SYNC, a mini crossfader) and the crate under the waveforms.
    private func openRegion(_ layout: CrateShellLayout, windowWidth: CGFloat) -> some View {
        VStack(spacing: 10) {
            FoldedDecksBar(viewModel: viewModel)
                .frame(height: FoldedDecksBar.height)
                .tutorialAnchor(.foldedDecks)

            // The live strip sits above the crate while a set runs, taking its height from the crate's space.
            AIDJStripDock(session: viewModel.aiDJSession, isCrateExpanded: true) {
                CrateShellView(viewModel: viewModel, layout: layout, windowWidth: Double(windowWidth))
            }
        }
    }

    private static func stageLayout(_ stage: CrateStageChoice) -> WaveformStageLayout {
        switch stage {
        case .hidden, .standard: return .standard
        case .compact: return .compact
        case .expanded: return .expanded
        case .overviewsOnly: return .overviewsOnly
        }
    }

    /// Compact as the user's own choice. The header switches Compact on by itself below 920 pt; that automatic
    /// Compact does not hide the waveforms (the console draws the compact stage instead), only the user's Compact does.
    /// `isCompactAutomatic` is written right after `isCompactMode` (`setCompactLayout`), so the console's next render
    /// sees both.
    private static func userChoseCompact(_ viewModel: StudioViewModel) -> Bool {
        viewModel.isCompactMode && !viewModel.headerStatus.isCompactAutomatic
    }

    private func applyLaunchState() {
        guard !Self.appliedLaunchState else { return }
        Self.appliedLaunchState = true
        if viewModel.crateBrowseState == .browse { viewModel.crateBrowseState = .collapsed }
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
