import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// Root DJ console: top bar, waveform stage,
/// proportional decks + 404pt mixer, slim bottom crate dock, and full-height YT Music Sign-In sheet.
@MainActor
public struct MainConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var showRouting = false

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                AmbientBackdropHost(
                    telemetry: viewModel.telemetry,
                    crossfader: viewModel.masterParams.crossfader,
                    isPlayingA: viewModel.deckA.isPlaying,
                    isPlayingB: viewModel.deckB.isPlaying,
                    theme: theme
                )

                VStack(spacing: 10) {
                    topBar(isNarrow: proxy.size.width < 1480)
                        .layoutPriority(2)

                    // Short windows drop the waveform strip (like Compact mode) so the
                    // decks, mixer and library dock always fit without overlapping.
                    if !viewModel.isCompactMode && proxy.size.height >= 920 {
                        WaveformStageHost(
                            telemetry: viewModel.telemetry,
                            viewModel: viewModel,
                            expandedMode: !viewModel.isLibraryExpanded && proxy.size.height >= 1060
                        )
                        .layoutPriority(2)
                    }

                    HStack(alignment: .top, spacing: 14) {
                        DeckView(deck: .a, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                        MixerCenterView(viewModel: viewModel)
                            .frame(width: 412)
                            .fixedSize(horizontal: false, vertical: true)
                        DeckView(deck: .b, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                    }
                    .layoutPriority(1)

                    // The AI DJ Live Strip (only while a set is active) takes its height from the crate's flexible
                    // space: collapsed, from the gap above the dock; open, from the crate itself (AIDJStripDock).
                    if !viewModel.isLibraryExpanded {
                        AIDJCollapsedStripSlot(session: viewModel.aiDJSession)
                    }

                    AIDJStripDock(session: viewModel.aiDJSession, isCrateExpanded: viewModel.isLibraryExpanded) {
                        LibraryDrawerView(viewModel: viewModel, isFullOverlay: false)
                    }
                    .layoutPriority(viewModel.isLibraryExpanded ? 0 : 2)
                }
                .padding(.top, 26)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)

                if viewModel.showFullLibrarySheet {
                    FullLibraryOverlay(viewModel: viewModel, size: proxy.size)
                }
            }
        }
        .frame(minWidth: 1320, minHeight: 840)
        .background(ConsoleShortcutButtons(viewModel: viewModel))
        .sheet(isPresented: $viewModel.showSettings) {
            StudioSettingsView(viewModel: viewModel)
        }
        .tutorialOverlay(viewModel: viewModel)
    }

    // MARK: - Top Bar (50pt tall)

    private func topBar(isNarrow: Bool) -> some View {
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

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

@MainActor
struct AmbientBackdropHost: View {
    let telemetry: TelemetryStore
    var crossfader: Float
    var isPlayingA: Bool
    var isPlayingB: Bool
    var theme: StudioColorTheme

    var body: some View {
        StudioBackdrop(
            crossfader: crossfader,
            bassEnergyA: 0,
            bassEnergyB: 0,
            isPlayingA: isPlayingA,
            isPlayingB: isPlayingB,
            theme: theme
        )
    }
}

@MainActor
struct TopBarVUMeterHost: View {
    let telemetry: TelemetryStore
    var accentColor: Color

    var body: some View {
        LevelMeter(
            leftLevel: 0,
            rightLevel: 0,
            segmentCount: 18,
            accentColor: accentColor,
            isHorizontal: true,
            telemetry: telemetry
        )
        .frame(width: 112, height: 14)
    }
}

@MainActor
struct TopBarCastButtonHost: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var castManager: GoogleCastManager
    @State private var showCast = false

    var body: some View {
        let isCasting = castManager.activeDevice != nil
        Button { showCast.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "tv.and.hifispeaker.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Cast")
                    .lineLimit(1)
                    .fixedSize()
                    .font(.system(size: 13, weight: .semibold))
                Circle()
                    .fill(isCasting ? StudioPalette.ledGreen : Color.white.opacity(0.22))
                    .frame(width: 7, height: 7)
                    .shadow(color: isCasting ? StudioPalette.ledGreen.opacity(0.9) : .clear, radius: 4)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: isCasting, cornerRadius: 11)
        .popover(isPresented: $showCast, arrowEdge: .top) {
            GoogleCastPopover(viewModel: viewModel)
        }
        .help("Cast Live Mix to Google Home / Chromecast")
    }
}

@MainActor
private struct TopBarRecordButtonHost: View {
    @ObservedObject var telemetry: TelemetryStore
    var isRecording: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(StudioPalette.ledRed)
                    .frame(width: 8, height: 8)
                    .shadow(color: isRecording ? StudioPalette.ledRed.opacity(0.95) : .clear, radius: 5)
                Text(isRecording ? MainConsoleView.format(telemetry.recordingDuration) : "Record")
                    .font(.system(size: 13, weight: .semibold, design: isRecording ? .monospaced : .default))
                    .foregroundStyle(isRecording ? StudioPalette.ledRed : .primary)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledRed, isActive: isRecording, cornerRadius: 11)
        .help(isRecording ? "Stop Recording" : "Record Mix (Cmd+R)")
    }
}

@MainActor
private struct WaveformStageHost: View {
    let telemetry: TelemetryStore
    @ObservedObject var viewModel: StudioViewModel
    var expandedMode: Bool = false

    var body: some View {
        WaveformStageView(
            deckAName: viewModel.deckA.track?.title ?? "",
            deckBName: viewModel.deckB.track?.title ?? "",
            historyA: telemetry.waveformHistoryA,
            historyB: telemetry.waveformHistoryB,
            localOverviewA: viewModel.deckA.localOverview,
            localOverviewB: viewModel.deckB.localOverview,
            currentTimeA: viewModel.deckA.currentTime,
            durationA: viewModel.deckA.duration,
            isPlayingA: viewModel.deckA.isPlaying,
            hotCuesA: viewModel.deckA.hotCues,
            isTapActiveA: viewModel.deckA.isTapActive,
            currentTimeB: viewModel.deckB.currentTime,
            durationB: viewModel.deckB.duration,
            isPlayingB: viewModel.deckB.isPlaying,
            hotCuesB: viewModel.deckB.hotCues,
            isTapActiveB: viewModel.deckB.isTapActive,
            crossfader: viewModel.masterParams.crossfader,
            onSeekA: { viewModel.seek(.a, to: $0) },
            onSeekB: { viewModel.seek(.b, to: $0) },
            theme: viewModel.colorTheme,
            expandedMode: expandedMode,
            telemetry: telemetry,
            learnedOverviewA: viewModel.deckA.learnedWaveform,
            learnedOverviewB: viewModel.deckB.learnedWaveform,
            songRangeA: viewModel.deckA.songRange,
            songRangeB: viewModel.deckB.songRange
        )
    }
}

// MARK: - Shared console pieces (used by the Advanced and Lite consoles)

/// Master meter + master volume pill for the top bar.
@MainActor
struct MasterVolumeSection: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        let volume = viewModel.masterParams.masterVolume
        HStack(spacing: 10) {
            TopBarVUMeterHost(telemetry: viewModel.telemetry, accentColor: viewModel.colorTheme.deckA)
            Text("MASTER")
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .fixedSize()
            HardwareLinearFader(
                orientation: .horizontal,
                value: volume,
                range: 0...1.25,
                defaultValue: 0.9,
                enableCenterDetent: false
            ) { newValue, isFinal in
                viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.masterVolume = newValue }
            }
            .frame(width: 132, height: 30)
            .help("Master volume (double-click resets to 90%)")
            Text("\(Int((volume * 100).rounded()))%")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(volume > 1.0 ? StudioPalette.ledAmber : Color.white.opacity(0.85))
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: 38)
        .hardwarePill(tint: nil, interactive: false)
        .tutorialAnchor(.masterVolume)
    }
}

/// The full-height library crate sheet (dimmed scrim + the drawer), shared by both consoles.
@MainActor
struct FullLibraryOverlay: View {
    @ObservedObject var viewModel: StudioViewModel
    var size: CGSize

    var body: some View {
        let sheetWidth = max(960, size.width * 0.92)
        let sheetHeight = min(size.height - 28, max(640, size.height * 0.88))

        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                }

            LibraryDrawerView(viewModel: viewModel, isFullOverlay: true)
                .frame(width: sheetWidth, height: sheetHeight)
                .shadow(color: .black.opacity(0.45), radius: 28, y: 8)
                .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
        .zIndex(50)
    }
}

/// Hidden keyboard-shortcut buttons shared by both consoles (text fields / web views keep their keys).
/// Every action goes through `isActionAllowed`, so in Lite an action with no visible control stays disabled.
@MainActor
struct ConsoleShortcutButtons: View {
    @ObservedObject var viewModel: StudioViewModel

    static var isTypingInTextInput: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if responder is NSTextView { return true }
        let className = NSStringFromClass(type(of: responder))
        return className.contains("WKWebView") || className.contains("WKContentView")
    }

    var body: some View {
        // The first-launch choice owns the keyboard until the user picks a mode.
        let locked = viewModel.needsInterfaceModeChoice
        Group {
            if !viewModel.showFullLibrarySheet && !locked {
                Button("") {
                    guard !Self.isTypingInTextInput, viewModel.isActionAllowed(.playPause) else { return }
                    viewModel.togglePlayPause(.a)
                }
                .keyboardShortcut(" ", modifiers: [])
                Button("") {
                    guard !Self.isTypingInTextInput, viewModel.isActionAllowed(.playPause) else { return }
                    viewModel.togglePlayPause(.b)
                }
                .keyboardShortcut(" ", modifiers: [.shift])
                Button("") {
                    guard !Self.isTypingInTextInput, viewModel.isActionAllowed(.crossfaderNudge) else { return }
                    viewModel.nudgeCrossfader(delta: -0.08)
                }
                .keyboardShortcut("[", modifiers: [])
                Button("") {
                    guard !Self.isTypingInTextInput, viewModel.isActionAllowed(.crossfaderNudge) else { return }
                    viewModel.nudgeCrossfader(delta: 0.08)
                }
                .keyboardShortcut("]", modifiers: [])
            }
            if !locked {
                Button("") {
                    guard viewModel.isActionAllowed(.recording) else { return }
                    viewModel.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("") {
                    guard viewModel.isActionAllowed(.library) else { return }
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        viewModel.isLibraryExpanded.toggle()
                    }
                }
                .keyboardShortcut("l", modifiers: [.command])
                Button("") {
                    guard viewModel.isActionAllowed(.mixNow) else { return }
                    viewModel.mixNow()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("") {
                    // Esc always gets the learner out of Learn Lyra first (stopping a demo on the way).
                    if TutorialTourOffer.shared.isVisible {
                        TutorialTourOffer.shared.decline()
                        return
                    }
                    switch viewModel.tutorial.state {
                    case .running, .finished:
                        viewModel.tutorial.stopDemo()
                        viewModel.tutorial.exit()
                        return
                    case .idle, .picker:
                        break
                    }
                    if viewModel.showFullLibrarySheet {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                            viewModel.showFullLibrarySheet = false
                        }
                    }
                }
                .keyboardShortcut(.escape, modifiers: [])
                Button("") {
                    viewModel.showSettings.toggle()
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
