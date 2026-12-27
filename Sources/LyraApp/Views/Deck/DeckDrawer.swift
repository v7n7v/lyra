import SwiftUI
import LyraCore
import LyraDSP

// The deck's "Effects and sounds" drawer: everything that belongs to performing with a song rather than playing it. Four
// pads (saved spots, or sounds), the three moves, the effect, the speed and the loudness. Each deck's drawer opens on its
// own. Every key has its name and, under it, what it does or where it stands.

/// The key that opens and closes a drawer. Closed, it says when something in the drawer is on or changed: nothing that
/// changes the sound is ever hidden.
@MainActor
struct DrawerKey: View {
    let title: String
    let isOpen: Bool
    /// What is on or changed in the closed drawer, and its light.
    var note: String?
    var noteColor = StudioPalette.ledBlue
    let hint: String
    let action: () -> Void

    static let height: CGFloat = 36

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.6))
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                Spacer(minLength: 8)
                if !isOpen, let note {
                    HardwareLED(color: noteColor, isOn: true, width: 6, height: 6)
                        .frame(width: 6, height: 6)
                    Text(note)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(noteColor)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .offset(y: -1.5)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: .rest, metrics: .small)
        .hint(hint)
        .accessibilityValue((isOpen ? "open" : "closed") + (note.map { ", \($0)" } ?? ""))
    }
}

@MainActor
struct DeckDrawer: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @Binding var isEffectMenuOpen: Bool
    @Binding var effectMenuTab: DeckEffectMenu.Tab

    @State private var showTempo = false
    @State private var showGain = false

    private static let keyHeight: CGFloat = 46
    private static let gap: CGFloat = 8
    private static let cueColors: [Color] = [StudioPalette.ledBlue, StudioPalette.ledGreen, StudioPalette.ledAmber, StudioPalette.ledRed]

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var params: DeckChannelParams { state.params }
    private var showsSounds: Bool { viewModel.padMode(deck) == .sounds }

    var body: some View {
        VStack(spacing: Self.gap) {
            VStack(spacing: 6) {
                padChoice
                pads
            }
            .tutorialAnchor(.deckHotCues(deck))

            HStack(spacing: Self.gap) {
                ForEach(MixerMove.allCases) { move in moveKey(move) }
            }
            .tutorialAnchorIf(deck == .a, .performanceBar)

            HStack(spacing: Self.gap) {
                DeckEffectKey(deck: deck, viewModel: viewModel, isMenuOpen: $isEffectMenuOpen, height: Self.keyHeight, menuTab: $effectMenuTab)
                    .tutorialAnchor(.deckFX(deck))
                    // The XY pad lives in the effect menu: Deck A's effect key stands for it.
                    .tutorialAnchorIf(deck == .a, .xyPad)
                HStack(spacing: Self.gap) {
                    valueKey("Speed", value: ConsoleWords.tempo(rate: state.playbackRate), isChanged: abs(state.playbackRate - 1) > 0.0005,
                             hint: ConsoleHints.speed) { showTempo.toggle() }
                        .popover(isPresented: $showTempo, arrowEdge: .top) { DeckTempoPanel(deck: deck, viewModel: viewModel) }
                        .tutorialAnchor(.deckPitch(deck))
                    valueKey("Loudness", value: ConsoleWords.gain(decibels: params.trimDB), isChanged: abs(params.trimDB) >= 0.5,
                             hint: ConsoleHints.loudness) { showGain.toggle() }
                        .popover(isPresented: $showGain, arrowEdge: .top) { gainPanel }
                        .tutorialAnchor(.mixerTrim(deck))
                }
            }
        }
    }

    // MARK: The four pads

    /// What the four keys below are now: saved spots, or sounds.
    private var padChoice: some View {
        HStack(spacing: 2) {
            FlatTab(title: "Saved spots", isOn: !showsSounds) { viewModel.setPadMode(deck, .cues) }
                .hint(ConsoleHints.savedSpots)
            FlatTab(title: "Sounds", isOn: showsSounds) { viewModel.setPadMode(deck, .sounds) }
                .hint(ConsoleHints.sounds(keys: deck == .a ? "Z X C V" : "M , . /"))
            Spacer(minLength: 0)
        }
    }

    private var pads: some View {
        HStack(spacing: Self.gap) {
            ForEach(0..<4, id: \.self) { slot in
                if showsSounds {
                    DeckSoundPad(deck: deck, index: slot, sound: viewModel.padSound(deck, index: slot),
                                 viewModel: viewModel, height: Self.keyHeight, onOpenSounds: { viewModel.selectCrateSource(.sounds) })
                } else {
                    cuePad(slot)
                }
            }
        }
    }

    // MARK: Saved spots

    private func cuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let time = cue.map { DeckView.format($0.positionSeconds) }
        let color = Self.cueColors[slot % Self.cueColors.count]
        return Button {
            viewModel.triggerHotCue(deck, slot: slot)
        } label: {
            VStack(spacing: 1) {
                Text("Spot \(slot + 1)")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .ledLegend(color, isOn: cue != nil, offColor: Color.white.opacity(0.88))
                Text(ConsoleWords.spot(at: time))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(cue == nil ? 0.45 : 0.85))
            }
            .lineLimit(1)
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: Self.keyHeight, maxHeight: Self.keyHeight)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: color, pose: cue == nil ? .rest : .latched)
        .contextMenu {
            Button("Start Mixing In Here") {
                if let cue { viewModel.setMixPoint(deck, .mixIn, at: cue.positionSeconds) }
            }
            .disabled(cue == nil)
            Button("Start Mixing Out Here") {
                if let cue { viewModel.setMixPoint(deck, .mixOut, at: cue.positionSeconds) }
            }
            .disabled(cue == nil)
            Divider()
            Button("Clear Spot \(slot + 1)", role: .destructive) { viewModel.clearHotCue(deck, slot: slot) }
                .disabled(cue == nil)
        }
        .hint(ConsoleHints.spot(at: time))
    }

    // MARK: Moves

    private func moveKey(_ move: MixerMove) -> some View {
        let color = viewModel.colorTheme.accent(for: deck)
        let lit = move.isLit(activeStunt: viewModel.activeStuntLabel, target: deck)
        return Button {
            switch move {
            case .drop: viewModel.triggerBassDrop(deck)
            case .echo: viewModel.triggerEchoFreeze(deck)
            case .brake: viewModel.triggerVinylBrake(deck)
            }
        } label: {
            VStack(spacing: 1) {
                Text(move.title)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .ledLegend(color, isOn: lit, offColor: Color.white.opacity(0.92))
                Text(ConsoleWords.moveDetail(move))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .lineLimit(1)
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: Self.keyHeight, maxHeight: Self.keyHeight)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: color, pose: lit ? .latched : .rest)
        .hint(ConsoleHints.move(move))
        .accessibilityLabel(move.label(target: deck))
    }

    // MARK: Speed and loudness

    private func valueKey(_ title: String, value: String, isChanged: Bool, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.92))
                Text(value)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .ledLegend(StudioPalette.ledAmber, isOn: isChanged, offColor: Color.white.opacity(0.55))
            }
            .lineLimit(1)
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: Self.keyHeight, maxHeight: Self.keyHeight)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: .rest)
        .hint(hint)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var gainPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Loudness")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                Spacer()
                Text(ConsoleWords.gain(decibels: params.trimDB))
                    .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                    .ledLegend(StudioPalette.ledAmber, isOn: abs(params.trimDB) >= 0.5, offColor: .white)
            }
            HardwareLinearFader(orientation: .horizontal, value: params.trimDB, range: -12...12, defaultValue: 0, enableCenterDetent: true) { gain, isFinal in
                viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.trimDB = gain }
            }
            .frame(height: 24)
            .accessibilityLabel("Loudness")
            .accessibilityValue(ConsoleWords.gain(decibels: params.trimDB))
            Text("Makes a quiet song as loud as the other one. Double-click the slider for 0. The AI DJ sets this by itself.")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 280)
    }
}
