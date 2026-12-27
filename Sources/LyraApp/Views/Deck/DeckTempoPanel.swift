import SwiftUI
import LyraCore
import LyraDSP

/// The deck's tempo, in two parts: how fast the song plays, and the tempo Lyra reads for it (with ways to correct it).
/// Opened from the BPM number on the deck and from the Tempo key in its drawer.
@MainActor
struct DeckTempoPanel: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var hasTrack: Bool { state.track != nil }
    private var choice: DeckTempoFixChoice { DeckTempoFixChoice(multiplier: state.tempoMultiplier) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            speed
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
            reading
        }
        .padding(16)
        .frame(width: 320)
    }

    // MARK: Speed

    private var speed: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Speed", value: ConsoleWords.tempo(rate: state.playbackRate), isChanged: abs(state.playbackRate - 1) > 0.0005)
            ZStack(alignment: .bottom) {
                SlotTickScale(orientation: .horizontal, majorEvery: 5, count: 11, sides: .start, endInset: 7)
                    .frame(height: 30)
                HardwarePitchSlider(value: state.playbackRate, accentColor: NSColor(viewModel.colorTheme.accent(for: deck))) { rate, isFinal in
                    viewModel.setPlaybackRateLive(deck, rate: rate, isFinal: isFinal)
                }
                .frame(height: 18)
            }
            .frame(height: 30)
            .accessibilityLabel("Speed")
            .accessibilityValue(ConsoleWords.tempo(rate: state.playbackRate))
            key("Normal speed", symbol: "arrow.uturn.backward", enabled: abs(state.playbackRate - 1) > 0.0005) {
                viewModel.setPlaybackRateLive(deck, rate: 1, isFinal: true)
            }
        }
    }

    // MARK: The tempo Lyra reads

    private var reading: some View {
        let analysed = state.analysedBPM
        let current = state.displayBPM
        let isYours = state.bpmOverride != nil || state.manualBPM != nil
        let isWhole = abs(current - current.rounded()) < 0.005
        return VStack(alignment: .leading, spacing: 10) {
            heading("Tempo reading", value: current > 0 ? String(format: "%.2f BPM", current) : "Unknown", isChanged: isYours)
            Text(source(analysed: analysed) + heardNow)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.6))
            HStack(spacing: 3) {
                nudge("−1", -1)
                nudge("−0.1", -0.1)
                nudge("−0.01", -0.01)
                nudge("+0.01", 0.01)
                nudge("+0.1", 0.1)
                nudge("+1", 1)
            }
            HStack(spacing: 10) {
                Text("Half or double")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.6))
                Spacer(minLength: 0)
                FlatTabGroup {
                    ForEach(DeckTempoFixChoice.allCases) { item in
                        FlatTab(title: item.shortTitle, isOn: item == choice) { viewModel.setTempoFix(item, on: deck) }
                            .help(item.explanation)
                    }
                }
            }
            HStack(spacing: 4) {
                key("Whole number", symbol: "number", enabled: hasTrack && !isWhole) { viewModel.roundBPMToWholeNumber(deck) }
                key("Undo changes", symbol: "arrow.uturn.backward", enabled: isYours) { viewModel.resetBPMToAnalysed(deck) }
            }
            key("Tap on each beat", symbol: "hand.tap", enabled: hasTrack) { viewModel.tapBPM(deck) }
            Text("Use this when the number is wrong. Match speed and the AI DJ go by it, and Lyra keeps it for this song. The song's speed stays the same.")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The deck shows the tempo you hear; the reading here is the song at its normal speed.
    private var heardNow: String {
        guard state.displayBPM > 0, abs(state.playbackRate - 1) > 0.0005 else { return "" }
        return String(format: ". At this speed you hear %.1f", state.heardBPM)
    }

    private func source(analysed: Double) -> String {
        if let tapped = state.manualBPM { return String(format: "You tapped %.2f", tapped) }
        if state.bpmOverride != nil {
            return analysed > 0 ? String(format: "Set by you. Lyra measured %.2f", analysed) : "Set by you"
        }
        return analysed > 0 ? "Measured by Lyra" : "Lyra has not measured this song yet"
    }

    // MARK: Parts

    private func heading(_ title: String, value: String, isChanged: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                .ledLegend(StudioPalette.ledAmber, isOn: isChanged, offColor: .white)
        }
    }

    private func nudge(_ title: String, _ delta: Double) -> some View {
        Button { viewModel.nudgeBPM(deck, by: delta) } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: false))
        .disabled(!hasTrack)
        .help(String(format: "Change the reading by %+g BPM", delta))
    }

    private func key(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: false))
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.05)))
        .disabled(!enabled)
    }
}
