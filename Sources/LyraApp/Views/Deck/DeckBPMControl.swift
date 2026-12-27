import SwiftUI
import LyraCore
import LyraDSP

/// The tempo you hear, as a number: the song's own at the deck's speed, so two matched decks show the same. Click it for
/// the tempo panel; a long press or a right-click corrects a song that was read at half or double its tempo. A changed
/// speed and a correction stay visible as small lit tags beside the number.
@MainActor
struct DeckBPMControl: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    @State private var showPanel = false
    @State private var showHalfOrDouble = false
    @State private var isPressing = false
    /// A long-press that just opened the menu must not also count as a click when the button comes up.
    @State private var longPressFired = false

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var hasTrack: Bool { state.track != nil }
    private var choice: DeckTempoFixChoice { DeckTempoFixChoice(multiplier: state.tempoMultiplier) }
    private var isExact: Bool { state.bpmOverride != nil && state.manualBPM == nil }
    private var isSpeedChanged: Bool { hasTrack && abs(state.playbackRate - 1) > 0.0005 }

    var body: some View {
        readout
            .contentShape(Rectangle())
            .opacity(hasTrack ? (isPressing ? 0.72 : 1) : 0.45)
            .onTapGesture {
                guard hasTrack, !longPressFired else { return }
                showPanel.toggle()
            }
            .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 8) {
                guard hasTrack else { return }
                longPressFired = true
                showPanel = false
                showHalfOrDouble = true
            } onPressingChanged: { pressing in
                isPressing = pressing && hasTrack
                if !pressing && longPressFired {
                    // The click that follows a long-press arrives right after the release: ignore it, then reset.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        longPressFired = false
                    }
                }
            }
            .contextMenu {
                if hasTrack { halfOrDoubleItems }
            }
            .popover(isPresented: $showPanel, arrowEdge: .bottom) { DeckTempoPanel(deck: deck, viewModel: viewModel) }
            .popover(isPresented: $showHalfOrDouble, arrowEdge: .bottom) { halfOrDoubleMenu }
            .hint(hasTrack ? ConsoleHints.songTempo : "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tempo")
            .accessibilityValue(state.heardBPM > 0 ? String(format: "%.1f BPM", state.heardBPM) : "unknown")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if hasTrack { showPanel = true } }
            .accessibilityAction(named: "Half or double time") { if hasTrack { showHalfOrDouble = true } }
            .tutorialAnchor(.deckBPM(deck))
            .tutorialAnchor(.deckTempoFix(deck))
    }

    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if isSpeedChanged {
                Text(ConsoleWords.tempo(rate: state.playbackRate))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .ledLegend(StudioPalette.ledAmber, isOn: true)
                    .padding(.trailing, 2)
            }
            if choice != .normal {
                Text(choice.shortTitle)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .ledLegend(StudioPalette.ledAmber, isOn: true)
            }
            Text(state.heardBPM > 0 ? String(format: "%.1f", state.heardBPM) : "—")
                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                // Amber = a tempo you set yourself.
                .ledLegend(StudioPalette.ledAmber, isOn: isExact, offColor: .white)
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
        .frame(height: 24)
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
    }
}
