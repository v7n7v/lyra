import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// The mixer: how loud each deck is, the crossfader between them, and Mix now. The tone knobs (bass, voices, treble, filter)
/// wait in a drawer like the decks' own. Its rows line up with the decks beside it: the faders with the songs, the
/// crossfader with the Play keys, the drawer's key with theirs. The crossfader's curve is in its right-click menu and in
/// Settings.
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @ObservedObject private var console: ConsoleModel

    private static let knobSize: CGFloat = 38
    private static let padding: CGFloat = 14
    private static let rowHeight: CGFloat = 46
    /// The height of a deck's song row.
    private static let volumeHeight: CGFloat = 76

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        console = viewModel.console
    }

    private var theme: StudioColorTheme { viewModel.colorTheme }
    /// A separate headphone output is chosen (`SoundPanel`).
    private var hasHeadphoneOutput: Bool { viewModel.selectedCueDeviceID != nil }

    public var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 24) {
                volume(.a)
                volume(.b)
            }
            .frame(height: Self.volumeHeight)
            HStack(spacing: 10) {
                crossfader
                mixNowKey
            }
            toneKey
            if console.isToneOpen {
                HStack(spacing: 24) {
                    tone(.a)
                    tone(.b)
                }
            }
        }
        .padding(Self.padding)
        .hardwarePanel(tint: nil, cornerRadius: 18)
    }

    // MARK: - How loud a deck is

    private func volume(_ deck: DeckID) -> some View {
        let p = viewModel.deckState(deck).params
        return VStack(spacing: 10) {
            HStack(spacing: 7) {
                HardwareLED(color: theme.accent(for: deck), isOn: viewModel.deckState(deck).isPlaying && viewModel.isDeckOnAir(deck), width: 7, height: 7)
                    .frame(width: 7, height: 7)
                deckName(deck, "volume")
                Spacer(minLength: 0)
                if hasHeadphoneOutput { headphoneKey(deck, isOn: p.cueEnabled) }
            }
            .frame(height: 22)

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
            .frame(height: 32)
            .hint(ConsoleHints.deckVolume(deck))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Volume, deck \(deck.rawValue)")
            .accessibilityValue("\(Int((p.channelFader * 100).rounded())) percent")
            .tutorialAnchor(.channelFader(deck))
        }
        .frame(maxWidth: .infinity)
    }

    /// "Deck A volume": the deck in its colour.
    private func deckName(_ deck: DeckID, _ what: String? = nil) -> some View {
        HStack(spacing: 4) {
            Text("Deck \(deck.rawValue)")
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(theme.accent(for: deck))
            if let what {
                Text(what)
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
        }
        .lineLimit(1)
        .fixedSize()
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
        .hint(ConsoleHints.headphones(deck))
        .accessibilityLabel("Headphones, deck \(deck.rawValue)")
        .accessibilityValue(isOn ? "on" : "off")
        .tutorialAnchor(.headphoneCue(deck))
    }

    // MARK: - Bass and treble

    private var toneKey: some View {
        DrawerKey(title: ConsoleWords.bassAndTreble, isOpen: console.isToneOpen,
                  note: ConsoleWords.toneChanged(on: viewModel.decksWithChangedTone), noteColor: StudioPalette.ledAmber,
                  hint: ConsoleHints.toneDrawer(isOpen: console.isToneOpen)) {
            viewModel.setToneDrawer(open: !console.isToneOpen)
        }
    }

    private func tone(_ deck: DeckID) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                deckName(deck)
                Spacer(minLength: 0)
                if viewModel.decksWithChangedTone.contains(deck) {
                    FlatTextButton(title: "Reset") { viewModel.resetTone(deck) }
                        .hint(ConsoleHints.toneReset(deck))
                }
            }
            .frame(height: 24)

            HStack(alignment: .top, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    toneControl(deck, .bass, value: \.eqLow, cut: \.killLow, color: StudioPalette.ledGreen)
                    Spacer(minLength: 0)
                    toneControl(deck, .mid, value: \.eqMid, cut: \.killMid, color: StudioPalette.ledBlue)
                    Spacer(minLength: 0)
                    toneControl(deck, .treble, value: \.eqHigh, cut: \.killHigh, color: StudioPalette.ledAmber)
                }
                .tutorialAnchor(.mixerEQ(deck))
                Spacer(minLength: 0)
                HardwareKnob(
                    title: ConsoleHints.toneName(.filter),
                    value: binding(deck, \.filter),
                    range: -1...1, defaultValue: 0, isBipolar: true,
                    accentColor: StudioPalette.ledGreen, size: Self.knobSize,
                    valueFormatter: ConsoleWords.filter,
                    onLiveValueChange: { value, isFinal in
                        viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.filter = value }
                    }
                )
                .hint(ConsoleHints.tone(.filter), tooltip: false)
                .tutorialAnchor(.mixerFilter(deck))
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// A tone knob and, under it, the key that takes its sounds out completely.
    private func toneControl(_ deck: DeckID, _ tone: ConsoleHints.Tone, value: WritableKeyPath<DeckChannelParams, Float> & Sendable,
                             cut: WritableKeyPath<DeckChannelParams, Bool> & Sendable, color: Color) -> some View {
        let name = ConsoleHints.toneName(tone)
        let isCut = viewModel.deckState(deck).params[keyPath: cut]
        return VStack(spacing: 6) {
            HardwareKnob(
                title: name,
                value: binding(deck, value),
                range: 0...2, defaultValue: 1, isBipolar: true,
                accentColor: color, size: Self.knobSize,
                isKilled: isCut,
                valueFormatter: ConsoleWords.tone,
                onLiveValueChange: { new, isFinal in
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0[keyPath: value] = new }
                }
            )
            .hint(ConsoleHints.tone(tone), tooltip: false)
            Button { viewModel.updateDeckParams(deck) { $0[keyPath: cut].toggle() } } label: {
                Text("Cut")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .ledLegend(StudioPalette.ledRed, isOn: isCut, offColor: Color.white.opacity(0.8))
                    .offset(y: -1.5)
                    .frame(width: 42, height: 24)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardwareKeycap(led: nil, pose: isCut ? .latched : .rest, metrics: .small)
            .hint(ConsoleHints.cut(tone, isCut: isCut))
            .accessibilityLabel("Cut the \(name.lowercased()), deck \(deck.rawValue)")
            .accessibilityValue(isCut ? "on" : "off")
        }
    }

    private func binding(_ deck: DeckID, _ value: WritableKeyPath<DeckChannelParams, Float> & Sendable) -> Binding<Float> {
        Binding(get: { viewModel.deckState(deck).params[keyPath: value] },
                set: { new in viewModel.updateDeckParams(deck) { $0[keyPath: value] = new } })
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
        .hint(ConsoleHints.crossfader)
        .tutorialAnchor(.crossfader)
        .tutorialAnchor(.crossfaderCurve)
    }

    private func letter(_ deck: DeckID) -> some View {
        Text(deck.rawValue)
            .font(.system(size: 13, weight: .heavy, design: .rounded))
            .foregroundStyle(theme.accent(for: deck))
            .frame(width: 12)
    }

    /// The deck a press blends into: the one that is not playing.
    private var mixTarget: DeckID? {
        guard viewModel.mixNowAvailable, viewModel.deckA.isPlaying != viewModel.deckB.isPlaying else { return nil }
        return viewModel.deckA.isPlaying ? .b : .a
    }

    private var mixNowKey: some View {
        Button { viewModel.mixNow() } label: {
            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                VStack(spacing: 1) {
                    Text(visual.map { "Mixing \(Int(($0.progress * 100).rounded()))%" } ?? ConsoleWords.mixNow)
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        .ledLegend(StudioPalette.ledGreen, isOn: viewModel.isAutoTransitioning, offColor: Color.white.opacity(0.92))
                        .minimumScaleFactor(0.8)
                    if visual == nil, let mixTarget {
                        Text(ConsoleWords.mixTarget(mixTarget))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.6))
                    }
                }
                .lineLimit(1)
            }
            .offset(y: -3)
            .frame(width: 104, height: Self.rowHeight)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledGreen, pose: viewModel.isAutoTransitioning ? .latched : .rest)
        .disabled(!viewModel.mixNowAvailable)
        .hint(ConsoleHints.mixNow(isReady: viewModel.mixNowAvailable, isAIDJOn: viewModel.isAIDJOn))
        .tutorialAnchor(.mixNow)
    }
}
