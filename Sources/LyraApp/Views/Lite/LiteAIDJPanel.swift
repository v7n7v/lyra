import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: L1 (wave 3). The Lite console's AI DJ panel (plan C2, Lite): one AI DJ key (the same session as
// the header key and the Advanced mixer's key: `toggleAIDJ`), Mix now, and the four transition words. It replaces the
// Autopilot panel's Start / Stop. The setup (what to play, mixing, when the queue ends) is the header's AI DJ key.
// LIGHT RULE: keys are keycaps, so light stays in the LED lens and the lit legend; the panel carries no tint.

@MainActor
struct LiteAIDJPanel: View {
    @ObservedObject var viewModel: StudioViewModel

    private var settings: AutopilotSettings { viewModel.settings.autopilot }
    private var isOn: Bool { viewModel.autopilotReadoutPreview?.enabled ?? viewModel.isAIDJOn }

    var body: some View {
        let word = LiteTransitionStyle(style: settings.style)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HardwareLED(color: StudioPalette.ledGreen, isOn: isOn, width: 14, height: 3)
                    .frame(width: 14, height: 3)
                Text("AI DJ")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(isOn ? Color.white.opacity(0.95) : Color.white.opacity(0.6))
                Spacer(minLength: 0)
            }
            .frame(height: 16)

            // Below the header, the status window, the keys and the transitions sit as one tight group, centred in
            // whatever height the deck row gives the panel. The status window takes extra height first (up to a cap)
            // and then reads as a roomier display; the two spacers share the rest equally, so a tall window never
            // leaves the group scattered across the panel.
            Spacer(minLength: 10)

            LiteAIDJReadoutView(
                autopilot: viewModel.autopilot,
                preview: viewModel.autopilotReadoutPreview,
                isEnabled: viewModel.isAIDJOn
            )
            .frame(minHeight: 46, maxHeight: 150)
            .layoutPriority(1)

            HStack(spacing: 10) {
                aiDJKey
                mixNowKey
            }
            .frame(height: 60)
            .padding(.top, 14)
            .padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 6) {
                Text("TRANSITIONS")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Color.white.opacity(0.5))
                HardwareSegmented(
                    selection: Binding(
                        get: { LiteTransitionStyle(style: viewModel.settings.autopilot.style) },
                        set: { picked in
                            viewModel.updateAutopilotSettings {
                                $0.style = LiteTransitionStyle.style(selecting: picked, current: $0.style)
                            }
                        }
                    ),
                    options: LiteTransitionStyle.allCases.map { (value: $0, label: $0.label) },
                    ledColor: StudioPalette.ledBlue,
                    height: 36
                )
                Text(word.detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineLimit(1)
                    .padding(.leading, 3)
            }
            .tutorialAnchor(.liteStyle)

            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxHeight: .infinity)
        .hardwarePanel(tint: nil, cornerRadius: 26)
    }

    // MARK: Keys

    /// The AI DJ key: on / off for the one session (the song playing now keeps playing when it turns off).
    private var aiDJKey: some View {
        Button { viewModel.toggleAIDJ() } label: {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 15, weight: .bold))
                Text("AI DJ")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .ledLegend(StudioPalette.ledGreen, isOn: isOn, offColor: Color.white.opacity(0.94))
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledGreen, pose: isOn ? .latched : .rest)
        .frame(maxWidth: .infinity)
        .layoutPriority(1)
        .tutorialAnchor(.liteAutopilot)
        .help(isOn
              ? "Turn the AI DJ off (the current song keeps playing)"
              : "Turn the AI DJ on: Lyra plays and mixes your queue (⇧⌘A). The AI DJ key at the top holds its setup.")
        .accessibilityLabel("AI DJ")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var mixNowKey: some View {
        let canMix = viewModel.mixNowAvailable
        return Button { viewModel.mixNow() } label: {
            HStack(spacing: 7) {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 13, weight: .bold))
                TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                    Text(visual.map { "Mixing \(Int(($0.progress * 100).rounded()))%" } ?? "Mix now")
                        .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .ledLegend(StudioPalette.ledBlue, isOn: viewModel.isAutoTransitioning, offColor: Color.white.opacity(canMix ? 0.92 : 0.4))
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledBlue, pose: viewModel.isAutoTransitioning ? .latched : .rest)
        .disabled(!canMix)
        .frame(width: 148)
        .tutorialAnchor(.liteMixNow)
        .help("Start the next transition now (⇧⌘M)")
        .accessibilityLabel("Mix now")
    }
}

/// Recessed status window for the AI DJ panel (phase countdown and the planned transition).
@MainActor
private struct LiteAIDJReadoutView: View {
    @ObservedObject var autopilot: AutopilotController
    var preview: AutopilotReadoutPreview?
    var isEnabled: Bool

    var body: some View {
        let enabled = preview?.enabled ?? isEnabled
        let readout = LiteAutopilotReadout.make(
            enabled: enabled,
            phase: preview?.phase ?? autopilot.phase,
            summary: preview?.summary ?? autopilot.planSummary
        )
        let accent = readout.isWarning ? StudioPalette.ledAmber : (enabled ? StudioPalette.ledGreen : Color.white.opacity(0.55))

        // The panel sizes the window (46 pt on a short row, taller when there is room); a tall window is a roomier
        // display with larger type and up to three lines of detail. Layout-time only: nothing redraws per frame.
        GeometryReader { proxy in
            let roomy = proxy.size.height >= 90
            VStack(alignment: .leading, spacing: roomy ? 8 : 3) {
                Text(readout.title)
                    .font(.system(size: roomy ? 18 : 12.5, weight: .bold, design: .monospaced))
                    .tracking(roomy ? 0.8 : 0.5)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(readout.detail ?? " ")
                    .font(.system(size: roomy ? 13 : 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(roomy ? 3 : 1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, roomy ? 20 : 14)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: 46, maxHeight: .infinity)
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HardwareSurface.recess)
                    if let progress = readout.progress {
                        // A flat progress bar inside the window (no gradient wash, no glow).
                        Rectangle()
                            .fill(accent.opacity(0.16))
                            .frame(width: max(0, proxy.size.width * progress))
                    }
                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(0.75), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .allowsHitTesting(false)
        }
        .animation(.linear(duration: 0.1), value: readout.progress)
        .help([readout.title, readout.detail].compactMap { $0 }.joined(separator: " · "))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("AI DJ status")
        .accessibilityValue([readout.title, readout.detail].compactMap { $0 }.joined(separator: ", "))
    }
}
