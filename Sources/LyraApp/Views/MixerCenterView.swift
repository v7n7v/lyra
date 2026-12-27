import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// The mixer: for each deck three tone knobs, a filter and a volume fader; between the decks the crossfader and Mix now.
/// Click a tone knob's name to cut that range. The crossfader's curve is in its right-click menu and in Settings.
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel

    private static let knobSize: CGFloat = 38
    private static let padding: CGFloat = 14
    private static let rowHeight: CGFloat = 44

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }
    /// A separate headphone output is chosen in the audio outputs.
    private var hasHeadphoneOutput: Bool { viewModel.selectedCueDeviceID != nil }

    public var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 18) {
                channel(.a)
                channel(.b)
            }
            HStack(spacing: 10) {
                crossfader
                mixNowKey
            }
        }
        .padding(Self.padding)
        .hardwarePanel(tint: nil, cornerRadius: 18)
    }

    // MARK: - A deck's channel

    private func channel(_ deck: DeckID) -> some View {
        let p = viewModel.deckState(deck).params
        return VStack(spacing: 6) {
            HStack(spacing: 7) {
                HardwareLED(color: theme.accent(for: deck), isOn: viewModel.deckState(deck).isPlaying && viewModel.isDeckOnAir(deck), width: 7, height: 7)
                    .frame(width: 7, height: 7)
                Text("Deck \(deck.rawValue)")
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.accent(for: deck))
                Spacer(minLength: 0)
                if hasHeadphoneOutput { headphoneKey(deck, isOn: p.cueEnabled) }
            }
            .frame(height: 20)

            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    toneKnob(deck, "High", value: \.eqHigh, kill: \.killHigh, color: StudioPalette.ledRed)
                    Spacer(minLength: 0)
                    toneKnob(deck, "Mid", value: \.eqMid, kill: \.killMid, color: StudioPalette.ledBlue)
                    Spacer(minLength: 0)
                    toneKnob(deck, "Low", value: \.eqLow, kill: \.killLow, color: StudioPalette.ledGreen)
                }
                .tutorialAnchor(.mixerEQ(deck))
                Spacer(minLength: 0)
                HardwareKnob(
                    title: "Filter",
                    value: binding(deck, \.filter),
                    range: -1...1, defaultValue: 0, isBipolar: true,
                    accentColor: StudioPalette.ledGreen, size: Self.knobSize,
                    onLiveValueChange: { value, isFinal in
                        viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.filter = value }
                    }
                )
                .help("Filter: left lets only the low sounds through, right only the high ones. Double-click for the middle.")
                .tutorialAnchor(.mixerFilter(deck))
            }

            HStack(spacing: 8) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 16)
                TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                    HardwareLinearFader(
                        orientation: .horizontal,
                        value: visual?.fader(deck) ?? p.channelFader,
                        range: 0...1,
                        defaultValue: 0.85,
                        enableCenterDetent: false,
                        glideSeconds: visual == nil ? 0 : StudioViewModel.transitionVisualInterval
                    ) { value, isFinal in
                        viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.channelFader = value }
                    }
                }
                .frame(height: 28)
            }
            .help("Volume of deck \(deck.rawValue). Double-click for the usual level.")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Volume, deck \(deck.rawValue)")
            .accessibilityValue("\(Int((p.channelFader * 100).rounded())) percent")
            .tutorialAnchor(.channelFader(deck))
        }
        .frame(maxWidth: .infinity)
    }

    private func toneKnob(_ deck: DeckID, _ title: String, value: WritableKeyPath<DeckChannelParams, Float> & Sendable,
                          kill: WritableKeyPath<DeckChannelParams, Bool> & Sendable, color: Color) -> some View {
        HardwareKnob(
            title: title,
            value: binding(deck, value),
            range: 0...2, defaultValue: 1, isBipolar: true,
            accentColor: color, size: Self.knobSize,
            isKilled: viewModel.deckState(deck).params[keyPath: kill],
            onToggleKill: { viewModel.updateDeckParams(deck) { $0[keyPath: kill].toggle() } },
            onLiveValueChange: { new, isFinal in
                viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0[keyPath: value] = new }
            }
        )
    }

    private func binding(_ deck: DeckID, _ value: WritableKeyPath<DeckChannelParams, Float> & Sendable) -> Binding<Float> {
        Binding(get: { viewModel.deckState(deck).params[keyPath: value] },
                set: { new in viewModel.updateDeckParams(deck) { $0[keyPath: value] = new } })
    }

    /// Hear this deck in the headphones. Only with a headphone output chosen: with one output it would do nothing.
    private func headphoneKey(_ deck: DeckID, isOn: Bool) -> some View {
        Button { viewModel.updateDeckParams(deck) { $0.cueEnabled.toggle() } } label: {
            Image(systemName: "headphones")
                .font(.system(size: 11, weight: .bold))
                .ledLegend(StudioPalette.ledAmber, isOn: isOn, offColor: Color.white.opacity(0.8))
                .offset(y: -1.5)
                .frame(width: 34, height: 22)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: isOn ? .latched : .rest, metrics: .small)
        .help("Hear deck \(deck.rawValue) in the headphones")
        .accessibilityLabel("Headphones, deck \(deck.rawValue)")
        .accessibilityValue(isOn ? "on" : "off")
        .tutorialAnchor(.headphoneCue(deck))
    }

    // MARK: - Crossfader and Mix now

    private var crossfader: some View {
        HStack(spacing: 8) {
            letter(.a)
            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                HardwareLinearFader(
                    orientation: .horizontal,
                    value: visual?.crossfader ?? viewModel.masterParams.crossfader,
                    range: -1...1,
                    defaultValue: 0,
                    enableCenterDetent: true,
                    glideSeconds: visual == nil ? 0 : StudioViewModel.transitionVisualInterval
                ) { position, isFinal in
                    viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.crossfader = position }
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight)
            .background { SlotTickScale(orientation: .horizontal, majorEvery: 5, count: 11) }
            .crossfaderCurveMenu(current: viewModel.userCrossfaderCurve) { viewModel.setUserCrossfaderCurve($0) }
            letter(.b)
        }
        .help(CrossfaderCurveEntry.crossfaderHelp(current: viewModel.userCrossfaderCurve))
        .tutorialAnchor(.crossfader)
        .tutorialAnchor(.crossfaderCurve)
    }

    private func letter(_ deck: DeckID) -> some View {
        Text(deck.rawValue)
            .font(.system(size: 13, weight: .heavy, design: .rounded))
            .foregroundStyle(theme.accent(for: deck))
            .frame(width: 12)
    }

    private var mixNowKey: some View {
        Button { viewModel.mixNow() } label: {
            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                Text(visual.map { "Mixing \(Int(($0.progress * 100).rounded()))%" } ?? "Mix now")
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .ledLegend(StudioPalette.ledGreen, isOn: viewModel.isAutoTransitioning, offColor: Color.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .offset(y: -3)
            .frame(width: 104, height: Self.rowHeight)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledGreen, pose: viewModel.isAutoTransitioning ? .latched : .rest)
        .disabled(!viewModel.mixNowAvailable)
        .help(viewModel.isAIDJOn
              ? "Start the next transition at the next phrase"
              : "Blend from the playing deck into the song on the other deck, in the AI DJ's mixing style")
        .tutorialAnchor(.mixNow)
    }
}
