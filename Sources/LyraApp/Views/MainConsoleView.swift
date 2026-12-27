import SwiftUI
import LyraCore
import LyraDSP

// Lyra's one console, top to bottom: the top bar, both waveforms, Deck A | mixer | Deck B, and the song list, which is
// always there. `OneConsoleLayout` decides the heights; this view draws them. The bigger list folds the decks into one
// line. A change of layout is a clean cut: nothing here is laid out frame by frame.

@MainActor
public struct MainConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel
    /// The decks' and the mixer's own height, measured (an open "Pads and effects" drawer makes the row taller).
    @State private var deckRowHeight: Double?
    /// The strip AppKit keeps for the window's buttons.
    @State private var titleBarHeight: CGFloat = 0

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    public var body: some View {
        GeometryReader { proxy in
            let layout = OneConsoleLayout.make(wantsBigList: viewModel.isListBig, width: proxy.size.width,
                                               height: proxy.size.height, deckRowHeight: deckRowHeight)
            ZStack(alignment: .top) {
                StudioBackdrop(crossfader: viewModel.masterParams.crossfader, bassEnergyA: 0, bassEnergyB: 0,
                               isPlayingA: viewModel.deckA.isPlaying, isPlayingB: viewModel.deckB.isPlaying,
                               theme: viewModel.colorTheme)

                VStack(spacing: CGFloat(OneConsoleLayout.gap)) {
                    ConsoleTopBar(viewModel: viewModel)
                    WaveformLanes(viewModel: viewModel, laneHeight: CGFloat(layout.laneHeight))
                    if layout.isListBig {
                        FoldedDecksBar(viewModel: viewModel)
                    } else {
                        deckRow
                            // The decks keep their own height: the list and the lanes give the room.
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { deckRowHeight = Double($0) }
                    }
                    SongListPanel(viewModel: viewModel, layout: layout, windowWidth: proxy.size.width)
                        .frame(height: CGFloat(layout.listHeight))
                        .clipped()
                }
                .padding(.top, CGFloat(OneConsoleLayout.topInset))
                .padding(.horizontal, CGFloat(OneConsoleLayout.sideInset))
                .padding(.bottom, CGFloat(OneConsoleLayout.bottomInset))
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                .transaction(value: layout) { $0.animation = nil }
            }
        }
        // The window's buttons sit in `topInset`, not in a strip of their own above it. AppKit adds that strip to the
        // content's minimum height, so it is taken off here: the window's own minimum fits a 1280 × 800 screen.
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: CGFloat(OneConsoleLayout.minimumWidth),
               minHeight: CGFloat(OneConsoleLayout.minimumHeight) - titleBarHeight)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { titleBarHeight = $0 }
        .background(ConsoleShortcutButtons(viewModel: viewModel))
        // Z X C V / M , . / play the sound pads (press and release) while a deck's pads are sounds.
        .background(SoundPadKeyboardHost(viewModel: viewModel))
        .sheet(isPresented: $viewModel.showSettings) { StudioSettingsView(viewModel: viewModel) }
        .tutorialOverlay(viewModel: viewModel)
        #if DEBUG || LYRA_DEV_HOOKS
        .onAppear { ConsoleQAHooks.applyIfRequested(viewModel: viewModel) }
        #endif
        // A write to the service tab from outside (a lesson, a sign-in) moves the list.
        .onReceive(viewModel.crateTabChanges) { viewModel.crateShellFollowsLibraryTab($0) }
    }

    private var deckRow: some View {
        HStack(alignment: .top, spacing: CGFloat(OneConsoleLayout.deckGap)) {
            DeckView(deck: .a, viewModel: viewModel)
                .frame(maxWidth: .infinity)
            MixerCenterView(viewModel: viewModel)
                .frame(width: CGFloat(OneConsoleLayout.mixerWidth))
            DeckView(deck: .b, viewModel: viewModel)
                .frame(maxWidth: .infinity)
        }
    }
}
