import SwiftUI
import LyraCore
import LyraDSP

// Overhaul U3 (plan C4). The deck's BPM readout and everything that moved behind it:
//   click        -> the tempo popover (nudge, whole number, reset, tap tempo, half / double time)
//   long-press   -> the small ÷2 / ×2 menu (it replaces the two tempo-fix keys)
//   right-click  -> the same ÷2 / ×2 menu
// An active ÷2 / ×2 correction stays visible as a small lit tag beside the number.

@MainActor
struct DeckBPMControl: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    var isCompact: Bool

    @State private var showNudge = false
    @State private var showTempoFix = false
    @State private var isPressing = false
    /// A long-press that just opened the menu must not also count as a click when the button comes up.
    @State private var longPressFired = false

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var hasTrack: Bool { state.track != nil }
    private var choice: DeckTempoFixChoice { DeckTempoFixChoice(multiplier: state.tempoMultiplier) }
    private var isExact: Bool { state.bpmOverride != nil && state.manualBPM == nil }

    var body: some View {
        readout
            .contentShape(Rectangle())
            .opacity(hasTrack ? (isPressing ? 0.72 : 1) : 0.45)
            .onTapGesture {
                guard hasTrack, !longPressFired else { return }
                showNudge.toggle()
            }
            .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 8) {
                guard hasTrack else { return }
                longPressFired = true
                showNudge = false
                showTempoFix = true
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
                if hasTrack { tempoFixItems }
            }
            .popover(isPresented: $showNudge, arrowEdge: .bottom) { nudgePopover }
            .popover(isPresented: $showTempoFix, arrowEdge: .bottom) { tempoFixMenu }
            .help("Click to nudge or round this track's tempo reading (\(readoutHelp)). Long-press for ÷2 / ×2.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tempo")
            .accessibilityValue(state.displayBPM > 0 ? String(format: "%.1f BPM", state.displayBPM) : "unknown")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Half or double time") { if hasTrack { showTempoFix = true } }
            .tutorialAnchor(.deckBPM(deck))
            .tutorialAnchor(.deckTempoFix(deck))
    }

    // MARK: Readout

    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(state.displayBPM > 0 ? String(format: "%.1f", state.displayBPM) : "—")
                .font(.system(size: isCompact ? 21 : 25, weight: .bold, design: .rounded).monospacedDigit())
                // Amber legend = the tempo is an exact value you set.
                .ledLegend(StudioPalette.ledAmber, isOn: isExact, offColor: .white)
                .lineLimit(1)
                .fixedSize()
            if choice != .normal {
                Text(choice.shortTitle)
                    .font(.system(size: 10.5, weight: .black, design: .rounded))
                    .ledLegend(StudioPalette.ledAmber, isOn: true)
                    .fixedSize()
            } else if !isCompact {
                Text("BPM")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .fixedSize()
            }
        }
        .frame(minHeight: 32)
    }

    private var readoutHelp: String {
        if state.manualBPM != nil { return "tapped tempo" }
        if state.bpmOverride != nil {
            return state.analysedBPM > 0 ? String(format: "set by you, analysed %.2f", state.analysedBPM) : "set by you"
        }
        return "analysed"
    }

    // MARK: Long-press menu (÷2 / ×2)

    @ViewBuilder
    private var tempoFixItems: some View {
        ForEach(DeckTempoFixChoice.allCases) { item in
            Button {
                viewModel.setTempoFix(item, on: deck)
            } label: {
                if item == choice { Label(item.menuTitle, systemImage: "checkmark") } else { Text(item.menuTitle) }
            }
        }
    }

    private var tempoFixMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("TEMPO READING")
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(Color.white.opacity(0.42))
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ForEach(DeckTempoFixChoice.allCases) { item in
                Button {
                    viewModel.setTempoFix(item, on: deck)
                    showTempoFix = false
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

    // MARK: Tempo popover (click)

    private var nudgePopover: some View {
        let analysed = state.analysedBPM
        let current = state.displayBPM
        let isWhole = abs(current - current.rounded()) < 0.005
        let hasOverride = state.bpmOverride != nil || state.manualBPM != nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("TEMPO")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer(minLength: 8)
                Text(current > 0 ? String(format: "%.2f", current) : "—")
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .ledLegend(StudioPalette.ledAmber, isOn: hasOverride, offColor: .white)
                Text("BPM")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
            }

            HStack(spacing: 14) {
                readoutCell(title: "ANALYSED", value: analysed > 0 ? String(format: "%.2f", analysed) : "—", lit: false)
                if let tapped = state.manualBPM {
                    readoutCell(title: "TAPPED", value: String(format: "%.2f", tapped), lit: true)
                } else if let override = state.bpmOverride {
                    readoutCell(title: "YOURS", value: String(format: "%.2f", override), lit: true)
                } else {
                    readoutCell(title: "YOURS", value: "—", lit: false)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 3) {
                nudgeKey("−1", delta: -1)
                nudgeKey("−0.1", delta: -0.1)
                nudgeKey("−0.01", delta: -0.01)
                nudgeKey("+0.01", delta: 0.01)
                nudgeKey("+0.1", delta: 0.1)
                nudgeKey("+1", delta: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("HALF OR DOUBLE TIME")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.7)
                    .foregroundStyle(Color.white.opacity(0.42))
                FlatTabGroup {
                    ForEach(DeckTempoFixChoice.allCases) { item in
                        FlatTab(title: item.shortTitle, isOn: item == choice) { viewModel.setTempoFix(item, on: deck) }
                            .help(item.explanation)
                    }
                }
            }

            HStack(spacing: 4) {
                actionKey("Whole number", symbol: "number", enabled: !isWhole) { viewModel.roundBPMToWholeNumber(deck) }
                actionKey("Reset to analysed", symbol: "arrow.uturn.backward", enabled: hasOverride) { viewModel.resetBPMToAnalysed(deck) }
            }
            actionKey("Tap tempo (click on each beat)", symbol: "hand.tap", enabled: hasTrack) { viewModel.tapBPM(deck) }

            Text("Corrects what Lyra reads as this track's tempo (kept for the track, used by SYNC and AI DJ). Playback speed is unchanged.")
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func readoutCell(title: String, value: String, lit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .tracking(0.7)
                .foregroundStyle(Color.white.opacity(0.42))
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .ledLegend(StudioPalette.ledAmber, isOn: lit, offColor: Color.white.opacity(0.82))
        }
    }

    private func nudgeKey(_ title: String, delta: Double) -> some View {
        Button { viewModel.nudgeBPM(deck, by: delta) } label: {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: false))
        .help(String(format: "Nudge the tempo by %+g BPM", delta))
    }

    private func actionKey(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: false))
        .disabled(!enabled)
    }
}
