import SwiftUI
import LyraCore
import LyraDSP

// The deck's "Pads and effects" drawer: everything that belongs to performing with a song rather than playing it. Four
// pads (cue points, or sounds), the three moves, the effect, the tempo and the gain. Each deck's drawer opens on its own.

/// The key under the transport that opens and closes the drawer. Closed, it says when an effect is on: nothing that
/// changes the sound is ever hidden.
@MainActor
struct DeckDrawerKey: View {
    let deck: DeckID
    let isOpen: Bool
    /// The effect that is on, by name.
    let activeEffect: String?
    let action: () -> Void

    static let height: CGFloat = 36

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.6))
                Text("Pads and effects")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                Spacer(minLength: 8)
                if !isOpen, let activeEffect {
                    HardwareLED(color: StudioPalette.ledBlue, isOn: true, width: 6, height: 6)
                        .frame(width: 6, height: 6)
                    Text("\(activeEffect) on")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(StudioPalette.ledBlue)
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
        .help(isOpen ? "Close the pads and effects" : "Cue points, sounds, moves, effects, tempo and gain")
        .accessibilityLabel("Pads and effects, deck \(deck.rawValue)")
        .accessibilityValue((isOpen ? "open" : "closed") + (activeEffect.map { ", \($0) on" } ?? ""))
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

    private static let keyHeight: CGFloat = 48
    private static let gap: CGFloat = 8
    private static let cueColors: [Color] = [StudioPalette.ledBlue, StudioPalette.ledGreen, StudioPalette.ledAmber, StudioPalette.ledRed]

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var params: DeckChannelParams { state.params }
    private var showsSounds: Bool { viewModel.padMode(deck) == .sounds }

    var body: some View {
        VStack(spacing: Self.gap) {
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
            .tutorialAnchor(.deckHotCues(deck))

            HStack(spacing: Self.gap) {
                HStack(spacing: Self.gap) {
                    ForEach(MixerMove.allCases) { move in moveKey(move) }
                }
                .tutorialAnchorIf(deck == .a, .performanceBar)
                soundsKey
            }

            HStack(spacing: Self.gap) {
                DeckEffectKey(deck: deck, viewModel: viewModel, isMenuOpen: $isEffectMenuOpen, height: Self.keyHeight, menuTab: $effectMenuTab)
                    .tutorialAnchor(.deckFX(deck))
                    // The XY pad lives in the effect menu: Deck A's effect key stands for it.
                    .tutorialAnchorIf(deck == .a, .xyPad)
                HStack(spacing: Self.gap) {
                    valueKey("Tempo", value: ConsoleWords.tempo(rate: state.playbackRate), isChanged: abs(state.playbackRate - 1) > 0.0005,
                             help: "The song's speed, and the tempo Lyra reads for it") { showTempo.toggle() }
                        .popover(isPresented: $showTempo, arrowEdge: .top) { DeckTempoPanel(deck: deck, viewModel: viewModel) }
                        .tutorialAnchor(.deckPitch(deck))
                    valueKey("Gain", value: ConsoleWords.gain(decibels: params.trimDB), isChanged: abs(params.trimDB) >= 0.5,
                             help: "Makes a quiet song louder, or a loud one quieter, before the mixer") { showGain.toggle() }
                        .popover(isPresented: $showGain, arrowEdge: .top) { gainPanel }
                        .tutorialAnchor(.mixerTrim(deck))
                }
            }
        }
    }

    // MARK: Cue points

    private func cuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let color = Self.cueColors[slot % Self.cueColors.count]
        return Button {
            viewModel.triggerHotCue(deck, slot: slot)
        } label: {
            VStack(spacing: 1) {
                Text("Cue \(slot + 1)")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .ledLegend(color, isOn: cue != nil, offColor: Color.white.opacity(0.88))
                Text(cue.map { DeckView.format($0.positionSeconds) } ?? "Set")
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
            Button("Use as mix-in point") {
                if let cue { viewModel.setMixPoint(deck, .mixIn, at: cue.positionSeconds) }
            }
            .disabled(cue == nil)
            Button("Use as mix-out point") {
                if let cue { viewModel.setMixPoint(deck, .mixOut, at: cue.positionSeconds) }
            }
            .disabled(cue == nil)
            Divider()
            Button("Clear cue \(slot + 1)", role: .destructive) { viewModel.clearHotCue(deck, slot: slot) }
                .disabled(cue == nil)
        }
        .help(cue == nil ? "Remember this place in the song as cue \(slot + 1)"
                         : "Jump to cue \(slot + 1). Right-click to clear it or use it as a mix point.")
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
            keyTitle(move.title)
                .ledLegend(color, isOn: lit, offColor: Color.white.opacity(0.92))
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: color, pose: lit ? .latched : .rest)
        .help(move.help(target: deck))
        .accessibilityLabel(move.label(target: deck))
    }

    private var soundsKey: some View {
        Button {
            viewModel.setPadMode(deck, showsSounds ? .cues : .sounds)
        } label: {
            keyTitle("Sounds")
                .ledLegend(StudioPalette.ledBlue, isOn: showsSounds, offColor: Color.white.opacity(0.92))
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledBlue, pose: showsSounds ? .latched : .rest)
        .help("Turns the four pads into sounds: horns, sirens, risers. The keys \(deck == .a ? "Z X C V" : "M , . /") play them.")
        .accessibilityValue(showsSounds ? "on" : "off")
    }

    private func keyTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: Self.keyHeight, maxHeight: Self.keyHeight)
    }

    // MARK: Tempo and gain

    private func valueKey(_ title: String, value: String, isChanged: Bool, help: String, action: @escaping () -> Void) -> some View {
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
        .help(help)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var gainPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Gain")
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
            .accessibilityLabel("Gain")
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
