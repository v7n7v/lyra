import SwiftUI
import LyraCore

/// Lite | Advanced switch (M2): two mini keycaps, the chosen one lit. Used in both top bars and in
/// Settings. Switching only changes what is on screen; the music keeps playing.
@MainActor
struct InterfaceModeSwitch: View {
    @ObservedObject var viewModel: StudioViewModel
    var height: CGFloat = 30

    var body: some View {
        HardwareSegmented(
            selection: Binding(
                get: { viewModel.settings.interfaceMode },
                set: { viewModel.setInterfaceMode($0) }
            ),
            options: [
                (value: InterfaceMode.lite, label: "Lite"),
                (value: InterfaceMode.advanced, label: "Advanced")
            ],
            ledColor: StudioPalette.ledGreen,
            height: height
        )
        .help("Lite: put on music and Lyra mixes it. Advanced: the full console. The music keeps playing when you switch.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Interface mode")
    }
}

/// First-launch choice, shown once on a fresh install over the console. There is no dismiss
/// without choosing; Escape picks Advanced (the full console), and 1 / 2 pick Lite / Advanced.
@MainActor
struct InterfaceModeChoiceView: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        ZStack {
            // Opaque scrim, no backdrop blur.
            Color.black.opacity(0.78)
                .ignoresSafeArea()

            VStack(spacing: 26) {
                VStack(spacing: 8) {
                    LyraMark(size: 46)
                    Text("How do you want to play?")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                    Text("You can switch any time from the top bar or in Settings. The music never stops when you do.")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 22) {
                    ModeChoiceCard(
                        symbol: "wand.and.stars",
                        title: "Let Lyra DJ",
                        subtitle: "Put on music and Lyra mixes it",
                        detail: "Two decks, a crossfader and a big Autopilot panel. Pick songs, press Start.",
                        keyHint: "1",
                        ledColor: StudioPalette.ledGreen
                    ) {
                        viewModel.chooseInterfaceModeAtFirstLaunch(.lite)
                    }

                    ModeChoiceCard(
                        symbol: "slider.horizontal.3",
                        title: "I'll DJ",
                        subtitle: "The full console: decks, EQ, FX, cues",
                        detail: "Platters, EQ, filters, FX, hot cues and the waveform stage. Autopilot is there too.",
                        keyHint: "2",
                        ledColor: StudioPalette.ledBlue
                    ) {
                        viewModel.chooseInterfaceModeAtFirstLaunch(.advanced)
                    }
                }

                Text("Esc chooses the full console")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.42))

                // Escape picks Advanced: no way out of the choice without making one.
                Button("") { viewModel.chooseInterfaceModeAtFirstLaunch(.advanced) }
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 34)
            .frame(width: 880)
            .hardwarePanel(tint: nil, cornerRadius: 30, glowIntensity: 0.1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose your interface")
    }
}

/// One large keycap card of the first-launch choice. Hover lights its LED; the number key picks it.
@MainActor
private struct ModeChoiceCard: View {
    let symbol: String
    let title: String
    let subtitle: String
    let detail: String
    let keyHint: String
    let ledColor: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let lit = isHovered
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Image(systemName: symbol)
                        .font(.system(size: 30, weight: .semibold))
                        .ledLegend(ledColor, isOn: lit, offColor: Color.white.opacity(0.86))
                    Spacer(minLength: 0)
                    Text(keyHint)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .frame(width: 22, height: 22)
                        .hardwarePill(tint: nil, interactive: false)
                }
                Text(title)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .tracking(-0.3)
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 252)
            .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: ledColor, isActive: lit, cornerRadius: 22)
        .keyboardShortcut(KeyEquivalent(Character(keyHint)), modifiers: [])
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }
}
