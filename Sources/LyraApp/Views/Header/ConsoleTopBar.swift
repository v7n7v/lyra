import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2). The Advanced console header. See docs/plans/overhaul-ownership.md.
// FROZEN (called by MainConsoleView, U5): `ConsoleTopBar(viewModel:isNarrow:)`. Auto-Compact on short windows is
// measured by U2 itself (e.g. at the window root in LyraStudioApp.swift), not through a new initializer argument.

/// The Advanced console's top bar (50 pt): Lyra mark, AI DJ key, status, mode switch, master, cast, routing,
/// record, compact, settings and Learn Lyra. Moved out of `MainConsoleView` in the overhaul scaffold (C0).
@MainActor
struct ConsoleTopBar: View {
    @ObservedObject var viewModel: StudioViewModel
    var isNarrow: Bool
    @State private var showRouting = false

    private var theme: StudioColorTheme { viewModel.colorTheme }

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

            if let stunt = viewModel.activeStuntLabel {
                Text(stunt)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .hardwarePill(tint: theme.fxAccent.opacity(0.24), interactive: false)
                    .layoutPriority(-1)
            } else {
                Text(viewModel.statusMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .hardwarePill(tint: nil, interactive: false)
                    .layoutPriority(-1)
            }

            Spacer(minLength: 10)

            // Mode switch (M2). Switching never touches playback.
            InterfaceModeSwitch(viewModel: viewModel)
                .frame(width: isNarrow ? 132 : 150)
                .tutorialAnchor(.modeSwitch)

            MasterVolumeSection(viewModel: viewModel)


            TopBarCastButtonHost(viewModel: viewModel, castManager: viewModel.castManager)

            Button { showRouting.toggle() } label: {
                Group {
                    if isNarrow {
                        Image(systemName: "slider.horizontal.3")
                            .frame(width: 24)
                    } else {
                        Label("Routing", systemImage: "slider.horizontal.3")
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 36)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: showRouting, cornerRadius: 11)
            .help("Audio routing: master and headphone outputs")
            .tutorialAnchor(.routingButton)
            .popover(isPresented: $showRouting, arrowEdge: .top) {
                AudioRoutingPopover(viewModel: viewModel)
            }

            TopBarRecordButtonHost(
                telemetry: viewModel.telemetry,
                isRecording: viewModel.isRecording,
                action: { viewModel.toggleRecording() }
            )
            .tutorialAnchor(.recordButton)

            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.isCompactMode.toggle()
                }
            } label: {
                Group {
                    if isNarrow {
                        Image(systemName: viewModel.isCompactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                            .frame(width: 24)
                    } else {
                        Label(
                            viewModel.isCompactMode ? "Full" : "Compact",
                            systemImage: viewModel.isCompactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical"
                        )
                        .lineLimit(1)
                        .fixedSize()
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 36)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: viewModel.isCompactMode, cornerRadius: 11)
            .help(viewModel.isCompactMode ? "Full layout" : "Compact layout for small screens")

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

            // Learn Lyra: flat, icon-only, so it costs 26 pt and fits at every width.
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
