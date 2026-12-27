import SwiftUI
import LyraCore
import LyraDSP

/// The tempo you hear, as a number: the song's own at the deck's speed, so two matched decks show the same. Click it for
/// the tempo panel; a long press or a right-click corrects a song that was read at half or double its tempo. A changed
/// speed and a correction stay visible in amber beside the number.
@MainActor
struct DeckBPMControl: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    @State private var showPanel = false
    @State private var showHalfOrDouble = false
    /// A long-press that just opened the menu must not also count as a click when the button comes up.
    @State private var longPressFired = false

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var hasTrack: Bool { state.track != nil }
    private var choice: DeckTempoFixChoice { DeckTempoFixChoice(multiplier: state.tempoMultiplier) }
    private var isExact: Bool { state.bpmOverride != nil && state.manualBPM == nil }
    private var isSpeedChanged: Bool { hasTrack && abs(state.playbackRate - 1) > 0.0005 }

    var body: some View {
        Button { if !longPressFired { showPanel.toggle() } } label: { readout }
            .buttonStyle(KeyButtonStyle(fill: .soft, color: nil, isOn: showPanel))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                longPressFired = true
                showPanel = false
                showHalfOrDouble = true
            })
            .onChange(of: showHalfOrDouble) { _, isShown in if !isShown { longPressFired = false } }
            .disabled(!hasTrack)
            .contextMenu {
                if hasTrack { halfOrDoubleItems }
            }
            .popover(isPresented: $showPanel, arrowEdge: .bottom) { DeckTempoPanel(deck: deck, viewModel: viewModel) }
            .popover(isPresented: $showHalfOrDouble, arrowEdge: .bottom) { halfOrDoubleMenu }
            .hint(hasTrack ? ConsoleHints.songTempo : "")
            .accessibilityLabel("Tempo")
            .accessibilityValue(state.heardBPM > 0 ? String(format: "%.1f BPM", state.heardBPM) : "unknown")
            .accessibilityAction(named: "Half or double time") { if hasTrack { showHalfOrDouble = true } }
            .tutorialAnchor(.deckBPM(deck))
            .tutorialAnchor(.deckTempoFix(deck))
    }

    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if isSpeedChanged {
                Text(ConsoleWords.tempo(rate: state.playbackRate))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(StudioPalette.amber)
                    .padding(.trailing, 2)
            }
            if choice != .normal {
                Text(choice.shortTitle)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(StudioPalette.amber)
            }
            Text(state.heardBPM > 0 ? String(format: "%.1f", state.heardBPM) : "—")
                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                // Amber: a tempo you set yourself.
                .foregroundStyle(isExact ? StudioPalette.amber : .white)
            Text("BPM")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
            if hasTrack {
                // The number is a button: it opens the tempo panel.
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .offset(y: -1)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 8)
        .frame(height: 26)
    }

    // MARK: Half or double

    @ViewBuilder
    private var halfOrDoubleItems: some View {
        ForEach(DeckTempoFixChoice.allCases) { item in
            Button {
                viewModel.setTempoFix(item, on: deck)
            } label: {
                if item == choice { Label(item.menuTitle, systemImage: "checkmark") } else { Text(item.menuTitle) }
            }
        }
    }

    private var halfOrDoubleMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(DeckTempoFixChoice.allCases) { item in
                Button {
                    viewModel.setTempoFix(item, on: deck)
                    showHalfOrDouble = false
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .opacity(item == choice ? 1 : 0)
                            .frame(width: 12)
                        Text(item.menuTitle)
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(minWidth: 190, maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
                }
                .buttonStyle(FlatButtonStyle(isOn: item == choice))
                .help(item.explanation)
            }
        }
        .padding(10)
        .frame(width: 214)
        .background(HardwareSurface.panel)
    }
}
