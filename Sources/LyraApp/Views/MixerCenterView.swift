import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U1 (wave 2). See docs/plans/overhaul-ownership.md.
// FROZEN (called by MainConsoleView, U5): `MixerCenterView(viewModel:)`.
//
// The clean mixer (plan §4, clean-mixer image): per channel TRIM / FILTER, HI / MID / LOW and a fader; the level meter
// between the faders; the crossfader (right-click for its curve); ONE AI DJ key with Skip; ONE moves row aimed at the
// deck you last touched. The AUTO / Style / Bars / Glide / Steady row, the readout window, the curve keys and the
// separate A/B key are gone: their options live in the AI DJ setup, the key's status line and the crossfader's menu.

/// Hardware-style two-channel mixer (`412pt` wide, fixed height)
/// with native 120Hz `CALayer` AppKit linear faders and haptic center detent crossfader.
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var master: MasterMixerParams { viewModel.masterParams }
    private var theme: StudioColorTheme { viewModel.colorTheme }
    /// A separate headphone (cue) output is selected in Routing.
    private var hasHeadphoneOutput: Bool { viewModel.selectedCueDeviceID != nil }

    /// Channel fader travel. With a headphone output the CUE key takes 48 pt of it, so the strip never grows.
    private static let faderRegionHeight: CGFloat = 172
    private var faderHeight: CGFloat { hasHeadphoneOutput ? Self.faderRegionHeight - 48 : Self.faderRegionHeight }

    /// Using any control of a channel aims the moves row at that deck.
    private func touched(_ deck: DeckID) { viewModel.noteDeckTouched(deck, kind: .mixerChannel) }

    public var body: some View {
        VStack(spacing: 14) {
            headerRow

            // The meter sits beside the faders only (the space above it, between the knob columns, stays empty).
            HStack(alignment: .bottom, spacing: 12) {
                channelStrip(.a)
                MixerVUSpineHost(telemetry: viewModel.telemetry, accentColor: theme.deckA, height: Self.faderRegionHeight)
                channelStrip(.b)
            }

            crossfaderSection
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .clipped()
        .hardwarePanel(tint: nil, cornerRadius: 26)
    }

    // MARK: - Top Channel Headers

    private var headerRow: some View {
        HStack(spacing: 12) {
            channelBadge(.a)
                .frame(maxWidth: .infinity)
            Text("LEVELS")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .frame(width: 48)
            channelBadge(.b)
                .frame(maxWidth: .infinity)
        }
    }

    private func channelBadge(_ deck: DeckID) -> some View {
        let ledColor = deck == .a ? StudioPalette.ledBlue : StudioPalette.ledAmber
        return HStack(spacing: 6) {
            Circle()
                .fill(ledColor)
                .frame(width: 6, height: 6)
            Text("CH \(deck.rawValue)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .hardwarePill(tint: ledColor.opacity(0.12), interactive: false)
    }

    // MARK: - Channel Strip

    private func channelStrip(_ deck: DeckID) -> some View {
        let state = viewModel.deckState(deck)
        let p = state.params

        return VStack(spacing: 10) {
            // Row 1: TRIM (Amber LED) + FILTER (Mixxx Emerald Green LED)
            HStack(spacing: 16) {
                HardwareKnob(
                    title: "TRIM",
                    value: binding(deck, get: { $0.trimDB }, set: { $0.trimDB = $1 }),
                    range: -12...12, defaultValue: 0, isBipolar: true,
                    accentColor: StudioPalette.ledAmber, size: 46,
                    valueFormatter: { String(format: "%+.0f dB", $0) },
                    onLiveValueChange: { newValue, isFinal in
                        touched(deck)
                        viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.trimDB = newValue }
                    }
                )
                .tutorialAnchor(.mixerTrim(deck))
                HardwareKnob(
                    title: "FILTER",
                    value: binding(deck, get: { $0.filter }, set: { $0.filter = $1 }),
                    range: -1...1, defaultValue: 0, isBipolar: true,
                    accentColor: StudioPalette.ledGreen, size: 46,
                    onLiveValueChange: { newValue, isFinal in
                        touched(deck)
                        viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.filter = newValue }
                    }
                )
                .tutorialAnchor(.mixerFilter(deck))
            }

            // Row 2: 3-Band Isolator EQ (HI Red, MID Blue, LOW Green) + Red Kill LEDs
            HStack(spacing: 8) {
                eqKnob(deck, title: "HI", get: { $0.eqHigh }, set: { $0.eqHigh = $1 },
                       killed: p.killHigh, accent: StudioPalette.ledRed) {
                    touched(deck)
                    viewModel.updateDeckParams(deck) { $0.killHigh.toggle() }
                }
                eqKnob(deck, title: "MID", get: { $0.eqMid }, set: { $0.eqMid = $1 },
                       killed: p.killMid, accent: StudioPalette.ledBlue) {
                    touched(deck)
                    viewModel.updateDeckParams(deck) { $0.killMid.toggle() }
                }
                eqKnob(deck, title: "LOW", get: { $0.eqLow }, set: { $0.eqLow = $1 },
                       killed: p.killLow, accent: StudioPalette.ledGreen) {
                    touched(deck)
                    viewModel.updateDeckParams(deck) { $0.killLow.toggle() }
                }
            }
            .tutorialAnchor(.mixerEQ(deck))

            // Headphone CUE: only with a headphone output chosen in Routing. On a computer with one output
            // (most setups) it would do nothing, so the channel fader takes its room instead.
            if hasHeadphoneOutput {
                Button {
                    touched(deck)
                    viewModel.updateDeckParams(deck) { $0.cueEnabled.toggle() }
                } label: {
                    Label("CUE", systemImage: "headphones")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(p.cueEnabled ? StudioPalette.ledAmber : .primary)
                        .frame(width: 128, height: 38)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: p.cueEnabled, cornerRadius: 10)
                .tutorialAnchor(.headphoneCue(deck))
            }

            // Native 120Hz CALayer Hardware Channel Fader (138pt tall, 0.0 ms drag latency)
            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                HardwareLinearFader(
                    orientation: .vertical,
                    value: visual?.fader(deck) ?? p.channelFader,
                    range: 0...1,
                    defaultValue: 0.85,
                    enableCenterDetent: false,
                    glideSeconds: visual == nil ? 0 : StudioViewModel.transitionVisualInterval
                ) { newValue, isFinal in
                    touched(deck)
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.channelFader = newValue }
                }
            }
            .frame(width: 44, height: faderHeight)
            // The slot's tick scale (Mixxx-style); the fader draws none of its own.
            .background { SlotTickScale(orientation: .vertical, majorEvery: 5, count: 11) }
            .tutorialAnchor(.channelFader(deck))
            .help("Channel Fader \(deck.rawValue) (double-click resets)")
        }
        .frame(maxWidth: .infinity)
    }

    private func eqKnob(
        _ deck: DeckID, title: String,
        get: @escaping (DeckChannelParams) -> Float,
        set: @escaping (inout DeckChannelParams, Float) -> Void,
        killed: Bool, accent: Color, onKill: @escaping () -> Void
    ) -> some View {
        HardwareKnob(
            title: title,
            value: binding(deck, get: get, set: set),
            range: 0...2, defaultValue: 1.0, isBipolar: true,
            accentColor: accent, size: 44,
            isKilled: killed, onToggleKill: onKill,
            onLiveValueChange: { newValue, isFinal in
                touched(deck)
                viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { set(&$0, newValue) }
            }
        )
    }

    private func binding(
        _ deck: DeckID,
        get: @escaping (DeckChannelParams) -> Float,
        set: @escaping (inout DeckChannelParams, Float) -> Void
    ) -> Binding<Float> {
        Binding(
            get: { get(viewModel.deckState(deck).params) },
            set: { newValue in viewModel.updateDeckParams(deck) { set(&$0, newValue) } }
        )
    }
    // MARK: - Crossfader, AI DJ and moves

    /// Fixed footprint: crossfader 44 + AI DJ row 48 + moves row 42 + hint 12 + three 10 pt gaps = 176 pt. The curve row,
    /// the Autopilot row and the readout window are gone, but the channel strips are 14 pt shorter and this section is
    /// 18 pt taller than before, so the whole mixer card is about 4 pt taller than it was (the crate dock absorbs it).
    private var crossfaderSection: some View {
        VStack(spacing: 10) {
            crossfader

            MixerAIDJRow(viewModel: viewModel, merge: viewModel.aiDJMerge)

            MixerMovesRow(viewModel: viewModel, movesTarget: viewModel.movesTarget)

            Text("Right-click the crossfader for curve · AI DJ setup holds style, length, tempo")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.38))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(height: 12)
        }
    }

    private var crossfader: some View {
        HStack(spacing: 10) {
            Text("A")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledBlue)
                .frame(width: 14)

            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                HardwareLinearFader(
                    orientation: .horizontal,
                    value: visual?.crossfader ?? master.crossfader,
                    range: -1...1,
                    defaultValue: 0,
                    enableCenterDetent: true,
                    glideSeconds: visual == nil ? 0 : StudioViewModel.transitionVisualInterval
                ) { newPosition, isFinal in
                    viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.crossfader = newPosition }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            // The slot's tick scale (Mixxx-style); the fader draws none of its own.
            .background { SlotTickScale(orientation: .horizontal, majorEvery: 5, count: 11) }
            // Right-click: the curve (Blend / Power / Cut). The curve is also in Settings.
            .crossfaderCurveMenu(current: viewModel.userCrossfaderCurve) { curve in
                viewModel.setUserCrossfaderCurve(curve)
            }

            Text("B")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledAmber)
                .frame(width: 14)
        }
        .frame(height: 44)
        .help(CrossfaderCurveEntry.crossfaderHelp(current: viewModel.userCrossfaderCurve))
        .tutorialAnchor(.crossfader)
        .tutorialAnchor(.crossfaderCurve)
    }
}

@MainActor
private struct MixerVUSpineHost: View {
    let telemetry: TelemetryStore
    var accentColor: Color
    var height: CGFloat

    var body: some View {
        LevelMeter(
            leftLevel: 0,
            rightLevel: 0,
            segmentCount: 24,
            accentColor: accentColor,
            isHorizontal: false,
            telemetry: telemetry
        )
        .frame(width: 40, height: height)
    }
}
