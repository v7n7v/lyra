import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U1 (wave 2). See docs/plans/overhaul-ownership.md.
// FROZEN (called by MainConsoleView, U5): `MixerCenterView(viewModel:)`.

/// Hardware-style two-channel mixer (`412pt` wide, fixed height)
/// with native 120Hz `CALayer` AppKit linear faders and haptic center detent crossfader.
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var selectedStuntDeck: DeckID? = nil

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var master: MasterMixerParams { viewModel.masterParams }
    private var theme: StudioColorTheme { viewModel.colorTheme }
    /// A separate headphone (cue) output is selected in Routing.
    private var hasHeadphoneOutput: Bool { viewModel.selectedCueDeviceID != nil }

    private var effectiveStuntDeck: DeckID {
        selectedStuntDeck ?? (master.crossfader <= 0 ? .a : .b)
    }

    public var body: some View {
        VStack(spacing: 14) {
            headerRow

            HStack(alignment: .top, spacing: 12) {
                channelStrip(.a)
                MixerVUSpineHost(telemetry: viewModel.telemetry, accentColor: theme.deckA)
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
                        viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.filter = newValue }
                    }
                )
                .tutorialAnchor(.mixerFilter(deck))
            }

            // Row 2: 3-Band Isolator EQ (HI Red, MID Blue, LOW Green) + Red Kill LEDs
            HStack(spacing: 8) {
                eqKnob(deck, title: "HI", get: { $0.eqHigh }, set: { $0.eqHigh = $1 },
                       killed: p.killHigh, accent: StudioPalette.ledRed) {
                    viewModel.updateDeckParams(deck) { $0.killHigh.toggle() }
                }
                eqKnob(deck, title: "MID", get: { $0.eqMid }, set: { $0.eqMid = $1 },
                       killed: p.killMid, accent: StudioPalette.ledBlue) {
                    viewModel.updateDeckParams(deck) { $0.killMid.toggle() }
                }
                eqKnob(deck, title: "LOW", get: { $0.eqLow }, set: { $0.eqLow = $1 },
                       killed: p.killLow, accent: StudioPalette.ledGreen) {
                    viewModel.updateDeckParams(deck) { $0.killLow.toggle() }
                }
            }
            .tutorialAnchor(.mixerEQ(deck))

            // Headphone CUE: only with a headphone output chosen in Routing. On a computer with one output
            // (most setups) it would do nothing, so the channel fader takes its room instead.
            if hasHeadphoneOutput {
                Button {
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
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.channelFader = newValue }
                }
            }
            .frame(width: 44, height: hasHeadphoneOutput ? 138 : 138 + 38 + 10)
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

    // MARK: - Crossfader & 3D Backlit Performance Bar

    /// Fixed footprint (158 pt): curve row 26 + crossfader 44 + autopilot row 24 + performance
    /// bar 40 + three 8 pt gaps. The autopilot controls live inside this budget, so the mixer
    /// card is exactly as tall as before they existed.
    private var crossfaderSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HardwareSegmented(
                    selection: Binding(
                        get: { viewModel.userCrossfaderCurve },
                        set: { curve in viewModel.setUserCrossfaderCurve(curve) }
                    ),
                    options: CrossfaderCurve.allCases.map { (value: $0, label: $0.rawValue) },
                    ledColor: StudioPalette.ledAmber,
                    height: 24
                )
                .frame(width: 186)
                .tutorialAnchor(.crossfaderCurve)
                .help("Crossfader curve")

                MixerStatusWindow(
                    autopilot: viewModel.autopilot,
                    autopilotEnabled: autopilotOn,
                    preview: viewModel.autopilotReadoutPreview,
                    idleTitle: idleReadoutTitle,
                    idleDetail: viewModel.mixNowAvailable
                        ? "Mix now is ready"
                        : "Play one deck and load the other"
                )
            }
            .frame(height: 26)

            crossfader

            autopilotRow
                .tutorialAnchor(.autopilotRow)

            performanceBar
                .tutorialAnchor(.performanceBar)
        }
    }

    /// Idle readout: the selected transition style and length (what Autopilot and Mix now will use).
    private var idleReadoutTitle: String {
        let a = viewModel.settings.autopilot
        switch a.style {
        case .crossfade, .cut:
            return Self.styleLegend(a.style)
        default:
            return "\(Self.styleLegend(a.style)) · \(DeckControlMath.blendLengthLegend(beats: a.preferredLengthBeats))"
        }
    }

    private var autopilotOn: Bool {
        viewModel.autopilotReadoutPreview?.enabled ?? viewModel.autopilotIsEnabled
    }

    // MARK: - Autopilot controls (24 pt row)

    private var autopilotRow: some View {
        let settings = viewModel.settings.autopilot
        let on = autopilotOn
        return HStack(spacing: 6) {
            Button {
                viewModel.toggleAutopilot()
            } label: {
                Text("AUTO")
                    .font(.system(size: 10.5, weight: .black, design: .rounded))
                    .ledLegend(StudioPalette.ledGreen, isOn: on)
                    .offset(y: -1.5)
                    .frame(width: 42, height: 24)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: on, cornerRadius: 7)
            .help("Autopilot: plays the queue unattended with beat-matched, phrase-aligned transitions (⇧⌘A)")

            // Five styles do not fit a segmented row in the fixed 412 pt mixer: a keycap menu (like the energy arc).
            Menu {
                Picker("Transition style", selection: Binding(
                    get: { settings.style },
                    set: { style in viewModel.updateAutopilotSettings { $0.style = style } }
                )) {
                    Text("Smart: by key, tempo and energy").tag(TransitionStyle.smart)
                    Text("Classic: smooth EQ blends").tag(TransitionStyle.classic)
                    Text("Variety: rotates techniques").tag(TransitionStyle.variety)
                    Text("Crossfade: plain fade, no beat-matching").tag(TransitionStyle.crossfade)
                    Text("Cut: hard cut on the one").tag(TransitionStyle.cut)
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Text("STYLE")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .foregroundStyle(Color.white.opacity(0.42))
                    Text(Self.styleLegend(settings.style))
                        .font(.system(size: 10.5, weight: .black, design: .rounded))
                        .tracking(0.4)
                        .ledLegend(StudioPalette.ledBlue, isOn: true)
                }
                .offset(y: -1.5)
                .frame(width: 118, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: true, cornerRadius: 7)
            .help("Transition style (Autopilot and Mix now): Smart = by key, tempo and energy · Classic = smooth EQ blends · Variety = rotates techniques · Crossfade = plain fade, no beat-matching · Cut = hard cut on the one. Smart and Classic fall back to a crossfade when the tempos are too far apart or a track has no confident beat.")

            // Transition length in bars (M7: 2 / 4 / 8 / 16). A keycap menu: four options do not fit the row.
            Menu {
                Picker("Transition length", selection: Binding(
                    get: { DeckControlMath.snappedBlendLength(settings.preferredLengthBeats) },
                    set: { beats in viewModel.updateAutopilotSettings { $0.preferredLengthBeats = beats } }
                )) {
                    Text("2 bars (8 beats)").tag(8.0)
                    Text("4 bars (16 beats)").tag(16.0)
                    Text("8 bars (32 beats)").tag(32.0)
                    Text("16 bars (64 beats)").tag(64.0)
                }
                .pickerStyle(.inline)
            } label: {
                Text(DeckControlMath.blendLengthLegend(beats: settings.preferredLengthBeats))
                    .font(.system(size: 9.5, weight: .black, design: .rounded))
                    .tracking(0.3)
                    .ledLegend(StudioPalette.ledBlue, isOn: true)
                    .offset(y: -1.5)
                    .frame(width: 56, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: true, cornerRadius: 7)
            .help("Transition length in bars: 2, 4, 8 or 16 (the planner may shorten it)")
            .tutorialAnchor(.transitionBars)

            // Tempo handling in a transition (M7, djay's tempo modes).
            Menu {
                Picker("Tempo mode", selection: Binding(
                    get: { settings.tempoMode },
                    set: { mode in viewModel.updateAutopilotSettings { $0.tempoMode = mode } }
                )) {
                    Text("Hold tempo: never change a track's tempo").tag(AutopilotTempoMode.holdNative)
                    Text("Sync: match the next track and stay there").tag(AutopilotTempoMode.sync)
                    Text("Sync, then glide back to its own tempo").tag(AutopilotTempoMode.syncThenGlide)
                }
                .pickerStyle(.inline)
            } label: {
                Text(Self.tempoModeLegend(settings.tempoMode))
                    .font(.system(size: 9.5, weight: .black, design: .rounded))
                    .tracking(0.3)
                    .ledLegend(StudioPalette.ledGreen, isOn: settings.tempoMode != .syncThenGlide, offColor: Color.white.opacity(0.88))
                    .offset(y: -1.5)
                    .frame(width: 52, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: settings.tempoMode != .syncThenGlide, cornerRadius: 7)
            .help("Tempo mode: Hold = never change a track's tempo (only tracks already at the same tempo are beat-matched) · Sync = match the next track and stay at that tempo · Glide = match, then glide the new track back to its own tempo after the transition")
            .tutorialAnchor(.tempoMode)

            Menu {
                Picker("Energy arc", selection: Binding(
                    get: { settings.arc },
                    set: { arc in viewModel.updateAutopilotSettings { $0.arc = arc } }
                )) {
                    Text("Steady").tag(EnergyArc.steady)
                    Text("Build").tag(EnergyArc.build)
                    Text("Peak, then cool").tag(EnergyArc.peakThenCool)
                }
                .pickerStyle(.inline)
            } label: {
                Text(Self.arcLegend(settings.arc))
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .tracking(0.4)
                    .ledLegend(StudioPalette.ledAmber, isOn: settings.arc != .steady)
                    .offset(y: -1.5)
                    .frame(width: 48, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: settings.arc != .steady, cornerRadius: 7)
            .help("Energy arc across the set: Steady, Build or Peak then cool")

            Button {
                viewModel.skipAutopilot()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(on ? 0.88 : 0.34))
                    .offset(y: -1.5)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: false, cornerRadius: 7)
            .disabled(!on)
            .help("Skip: start the next transition at the next phrase")
        }
        .frame(maxWidth: .infinity)
        .frame(height: 24)
    }

    private static func styleLegend(_ style: TransitionStyle) -> String {
        switch style {
        case .classic: return "CLASSIC"
        case .variety: return "VARIETY"
        case .smart: return "SMART"
        case .crossfade: return "FADE"
        case .cut: return "CUT"
        }
    }

    private static func tempoModeLegend(_ mode: AutopilotTempoMode) -> String {
        switch mode {
        case .holdNative: return "HOLD"
        case .sync: return "SYNC"
        case .syncThenGlide: return "GLIDE"
        }
    }

    private static func arcLegend(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "STEADY"
        case .build: return "BUILD"
        case .peakThenCool: return "PEAK"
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

            Text("B")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledAmber)
                .frame(width: 14)
        }
        .frame(height: 44)
        .help("Crossfader (double-click centers)")
        .tutorialAnchor(.crossfader)
    }

    private var performanceBar: some View {
        let activeStunt = viewModel.activeStuntLabel ?? ""
        let target = effectiveStuntDeck
        let targetColor = theme.accent(for: target)
        return HStack(spacing: 6) {
            Button {
                selectedStuntDeck = target == .a ? .b : .a
            } label: {
                Text(target.rawValue)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(targetColor)
                    .frame(width: 32, height: 40)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: targetColor, isActive: true, cornerRadius: 10)
            .help("Target Deck for Performance Moves (click to toggle A/B)")

            performanceButton(
                "Drop",
                systemImage: "arrow.down.to.line",
                target: target,
                activeStunt: activeStunt,
                marker: "DROP"
            ) {
                viewModel.triggerBassDrop(target)
            }

            performanceButton(
                "Echo",
                systemImage: "waveform.path",
                target: target,
                activeStunt: activeStunt,
                marker: "ECHO"
            ) {
                viewModel.triggerEchoFreeze(target)
            }

            performanceButton(
                "Brake",
                systemImage: "record.circle",
                target: target,
                activeStunt: activeStunt,
                marker: "BRAKE"
            ) {
                viewModel.triggerVinylBrake(target)
            }

            Button {
                viewModel.mixNow()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                    TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                        Text(visual.map { "Mixing \(Int(($0.progress * 100).rounded()))%" } ?? "Mix now")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .foregroundStyle(viewModel.isAutoTransitioning ? StudioPalette.ledGreen : .primary)
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(
                ledColor: StudioPalette.ledGreen,
                isActive: viewModel.isAutoTransitioning,
                cornerRadius: 11
            )
            .disabled(!viewModel.mixNowAvailable)
            .help(autopilotOn
                  ? "Mix now: start the next transition at the next phrase"
                  : "Mix now: blend from the playing deck into the track loaded on the other deck, using the selected style")
            .tutorialAnchor(.mixNow)
        }
        .frame(maxWidth: .infinity)
    }

    /// A stunt keycap: "Drop A" / "Echo B" ... The deck letter and the LED carry the target deck's accent colour,
    /// so the target is clear without looking at the A/B key. The legend, colour, accessibility text and help always
    /// name `target`, the deck a tap will hit. The keycap lights only while the running move is on that deck; a move
    /// still running on the other deck is shown in the top-bar stunt banner.
    private func performanceButton(
        _ title: String,
        systemImage: String,
        target: DeckID,
        activeStunt: String,
        marker: String,
        action: @escaping () -> Void
    ) -> some View {
        let runningDeck: DeckID? = activeStunt.hasSuffix("DECK B") ? .b : (activeStunt.hasSuffix("DECK A") ? .a : nil)
        let isActive = activeStunt.contains(marker) && runningDeck == target
        let deck = target
        let deckColor = theme.accent(for: deck)
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .ledLegend(deckColor, isOn: isActive)
                HStack(spacing: 3) {
                    Text(title)
                        .ledLegend(deckColor, isOn: isActive, offColor: .primary)
                    Text(deck.rawValue)
                        .foregroundStyle(deckColor)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: deckColor, isActive: isActive, cornerRadius: 11)
        .accessibilityLabel("\(title) on deck \(deck.rawValue)")
        .help("\(title) on Deck \(deck.rawValue)")
    }
}

/// Recessed readout window beside the crossfader-curve keys. One fixed footprint, three uses:
/// the autopilot readout (phase countdown plus the planned transition), the same readout for a running
/// "Mix now" (Autopilot off), or (idle) the selected transition style and what Mix now will do.
private struct MixerStatusWindow: View {
    @ObservedObject var autopilot: AutopilotController
    var autopilotEnabled: Bool
    var preview: AutopilotReadoutPreview?
    var idleTitle: String
    var idleDetail: String

    private struct Readout {
        var title: String
        var detail: String?
        var progress: Double?
        var warning: Bool = false
        /// Dim, unlit legend (nothing is happening).
        var idle: Bool = false
    }

    private var readout: Readout? {
        if autopilotEnabled {
            let phase = preview?.phase ?? autopilot.phase
            let summary = preview?.summary ?? autopilot.planSummary
            return Self.readout(for: phase, summary: summary)
        }
        if let phase = autopilot.mixNowPhase {
            return Self.readout(for: phase, summary: autopilot.planSummary)
        }
        return nil
    }

    private static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func readout(for phase: AutopilotPhase, summary: String?) -> Readout {
        switch phase {
        case .off:
            return Readout(title: "AUTOPILOT", detail: "Starting…", progress: nil)
        case .waitingForTracks:
            return Readout(title: "WAITING FOR TRACKS", detail: "Add tracks to the queue", progress: nil)
        case .playing(let secondsToMix):
            if let secondsToMix {
                return Readout(title: "MIX IN \(clock(secondsToMix))", detail: summary, progress: nil)
            }
            return Readout(title: "PLAYING", detail: summary ?? "Planning the next mix…", progress: nil)
        case .preparing(let nextTitle):
            return Readout(title: "PREPARING", detail: nextTitle, progress: nil)
        case .armed(let secondsToStart):
            return Readout(title: "ARMED · \(clock(secondsToStart))", detail: summary, progress: nil)
        case .transitioning(let beat, let lengthBeats):
            let length = max(1, lengthBeats)
            return Readout(
                title: "MIXING \(Int(max(0, beat).rounded(.down)))/\(Int(length))",
                detail: summary,
                progress: min(1, max(0, beat / length))
            )
        case .recovering(let reason):
            return Readout(title: "RECOVERING", detail: reason, progress: nil, warning: true)
        }
    }

    var body: some View {
        Group {
            window(readout ?? Readout(title: idleTitle, detail: idleDetail, progress: nil, idle: true))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 26)
    }

    private func window(_ readout: Readout) -> some View {
        let accent = readout.warning ? StudioPalette.ledAmber : StudioPalette.ledGreen
        // Light only comes from LEDs: an idle window shows a plain, unlit legend.
        let titleColor = readout.idle ? Color.white.opacity(0.55) : accent
        return VStack(alignment: .leading, spacing: 1) {
            Text(readout.title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.5)
                .foregroundStyle(titleColor)
                .lineLimit(1)
            Text(readout.detail ?? " ")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.62))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 26)
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .bottomLeading) {
                    Capsule().fill(HardwareSurface.recess)
                    if let progress = readout.progress {
                        // Progress is a soft light filling the window from the left (text stays on top).
                        Rectangle()
                            .fill(LinearGradient(colors: [accent.opacity(0.20), accent.opacity(0.07)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(0, proxy.size.width * progress))
                    }
                    Capsule().strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(0.75), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75
                    )
                }
                .clipShape(Capsule())
            }
            .allowsHitTesting(false)
        }
        .help([readout.title, readout.detail].compactMap { $0 }.joined(separator: " · "))
        .animation(.linear(duration: 0.1), value: readout.progress)
    }
}

@MainActor
private struct MixerVUSpineHost: View {
    let telemetry: TelemetryStore
    var accentColor: Color

    var body: some View {
        LevelMeter(
            leftLevel: 0,
            rightLevel: 0,
            segmentCount: 40,
            accentColor: accentColor,
            isHorizontal: false,
            telemetry: telemetry
        )
        .frame(width: 36, height: 294)
    }
}
