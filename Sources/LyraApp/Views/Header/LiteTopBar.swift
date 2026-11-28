import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2), then L1 (wave 3). The Lite console header. See docs/plans/overhaul-ownership.md.

/// The Lite console's top bar (50 pt). Moved out of `LiteConsoleView` in the overhaul scaffold (C0).
@MainActor
struct LiteTopBar: View {
    @ObservedObject var viewModel: StudioViewModel
    var isNarrow: Bool


    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                LyraMark(size: 26)
                Text("Lyra")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .tracking(0.4)
                    .foregroundStyle(.white.opacity(0.95))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Lyra")

            // AI DJ (M8), the headline feature: a lit keycap right beside the Lyra name, with a status LED.
            AIDJTopBarButton(viewModel: viewModel, compact: isNarrow)

            Text(viewModel.statusMessage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .hardwarePill(tint: nil, interactive: false)
                .layoutPriority(-1)

            Spacer(minLength: 10)

            InterfaceModeSwitch(viewModel: viewModel)
                .frame(width: isNarrow ? 132 : 150)
                .tutorialAnchor(.modeSwitch)

            MasterVolumeSection(viewModel: viewModel)


            TopBarCastButtonHost(viewModel: viewModel, castManager: viewModel.castManager)

            Button {
                viewModel.showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: viewModel.showSettings, cornerRadius: 11)
            .help("Studio Settings (Cmd+,)")
            .tutorialAnchor(.settingsButton)

            FlatIconButton(symbol: "graduationcap", help: "Learn Lyra: lessons and a guided tour") {
                TutorialEntry.openPicker(viewModel)
            }
            .tutorialAnchor(.learnButton)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .hardwarePanel(tint: nil, cornerRadius: 20, glowIntensity: 0.08)
    }
}
