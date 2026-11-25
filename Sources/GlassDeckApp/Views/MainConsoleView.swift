import SwiftUI
import GlassDeckCore
import GlassDeckDSP

/// Root DJ console: viewport-bounded top bar, compact waveform stage, decks + mixer, dynamic library drawer,
/// and dedicated full-height YouTube Music Sign-In overlay.
@MainActor
public struct MainConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var showRouting = false

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                AmbientGlassBackdrop(
                    crossfader: viewModel.masterParams.crossfader,
                    bassEnergyA: viewModel.deckA.meter.lowEnergy,
                    bassEnergyB: viewModel.deckB.meter.lowEnergy,
                    isPlayingA: viewModel.deckA.isPlaying,
                    isPlayingB: viewModel.deckB.isPlaying,
                    theme: theme
                )

                VStack(spacing: 8) {
                    topBar
                        .layoutPriority(2)

                    if !viewModel.isCompactMode {
                        WaveformStageView(
                            deckAName: viewModel.deckA.track?.title ?? "",
                            deckBName: viewModel.deckB.track?.title ?? "",
                            historyA: viewModel.deckA.waveformHistory,
                            historyB: viewModel.deckB.waveformHistory,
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
                            theme: theme
                        )
                        .layoutPriority(2)
                    }

                    HStack(alignment: .top, spacing: 10) {
                        DeckView(deck: .a, viewModel: viewModel)
                        MixerCenterView(viewModel: viewModel)
                            .frame(width: 344)
                        DeckView(deck: .b, viewModel: viewModel)
                    }
                    .layoutPriority(2)

                    LibraryDrawerView(viewModel: viewModel, isFullOverlay: false)
                        .frame(maxHeight: viewModel.isLibraryExpanded ? .infinity : nil)
                        .layoutPriority(0)
                }
                .padding(.top, 28)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)

                if viewModel.showFullLibrarySheet {
                    fullLibraryOverlay(in: proxy.size)
                }
            }
        }
        .frame(minWidth: 1240, minHeight: 780)
        .background(shortcutButtons)
    }

    // MARK: - Full-Height YT Music Sign-In & Crate Sheet

    private func fullLibraryOverlay(in size: CGSize) -> some View {
        let sheetWidth = max(920, size.width * 0.92)
        let sheetHeight = min(size.height - 24, max(640, size.height * 0.88))

        return ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                }

            LibraryDrawerView(viewModel: viewModel, isFullOverlay: true)
                .frame(width: sheetWidth, height: sheetHeight)
                .shadow(color: theme.deckA.opacity(0.28), radius: 28)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        }
        .zIndex(50)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "rainbow")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [theme.deckA, theme.deckB],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: theme.deckA.opacity(0.85), radius: 6)
                Text("GlassDeck")
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, theme.deckA.opacity(0.85)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }

            if let stunt = viewModel.activeStuntLabel {
                Text(stunt)
                    .font(.system(size: 10, weight: .black))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .liquidGlassPill(tint: theme.deckB.opacity(0.75), interactive: false)
                    .shadow(color: theme.deckB.opacity(0.8), radius: 7)
            } else {
                Text(viewModel.statusMessage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .liquidGlassPill(tint: .white.opacity(0.08), interactive: false)
            }

            Spacer(minLength: 8)

            themeSwitcherPill

            GlassVUMeter(
                leftLevel: viewModel.masterPeakLeft,
                rightLevel: viewModel.masterPeakRight,
                segmentCount: 16,
                accentColor: theme.deckA
            )
            .frame(width: 96, height: 18)

            Button {
                viewModel.selectedLibraryTab = .youtubeMusic
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.showFullLibrarySheet = true
                }
            } label: {
                Label("YT Music / Sign In", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 10.5, weight: .black))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassPill(tint: theme.deckB.opacity(0.50), interactive: true)
            }
            .buttonStyle(.plain)
            .shadow(color: theme.deckB.opacity(0.45), radius: 6)

            Button { showRouting.toggle() } label: {
                Label("Routing", systemImage: "slider.horizontal.3")
                    .font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .liquidGlassPill(tint: .white.opacity(0.10), interactive: true)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showRouting, arrowEdge: .top) {
                AudioRoutingPopover(viewModel: viewModel)
            }

            recordButton

            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.isCompactMode.toggle()
                }
            } label: {
                Label(
                    viewModel.isCompactMode ? "Full" : "Compact",
                    systemImage: viewModel.isCompactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical"
                )
                .font(.system(size: 10.5, weight: .bold))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .liquidGlassPill(
                    tint: (viewModel.isCompactMode ? theme.fxAccent : Color.white).opacity(viewModel.isCompactMode ? 0.40 : 0.10),
                    interactive: true
                )
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                    viewModel.isLibraryExpanded.toggle()
                }
            } label: {
                Label("Library", systemImage: "music.note.list")
                    .font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .liquidGlassPill(
                        tint: (viewModel.isLibraryExpanded ? theme.deckA : Color.white).opacity(viewModel.isLibraryExpanded ? 0.35 : 0.10),
                        interactive: true
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .liquidGlassCard(tint: theme.deckA.opacity(0.08), cornerRadius: 18, glowIntensity: 0.20)
    }

    private var themeSwitcherPill: some View {
        HStack(spacing: 4) {
            ForEach(StudioColorTheme.allCases) { option in
                let isSelected = viewModel.colorTheme == option
                Button {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        viewModel.colorTheme = option
                    }
                } label: {
                    HStack(spacing: 4) {
                        HStack(spacing: -3) {
                            Circle().fill(option.deckA).frame(width: 8, height: 8)
                            Circle().fill(option.deckB).frame(width: 8, height: 8)
                        }
                        if isSelected {
                            Text(option.rawValue)
                                .font(.system(size: 9.5, weight: .black))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, isSelected ? 8 : 6)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(isSelected ? option.deckA.opacity(0.24) : Color.clear)
                    )
                    .overlay(
                        Capsule().strokeBorder(isSelected ? option.deckA.opacity(0.7) : .white.opacity(0.12), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .help("Theme: \(option.rawValue)")
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .liquidGlassPill(tint: theme.fxAccent.opacity(0.14), interactive: true)
    }

    private var recordButton: some View {
        Button { viewModel.toggleRecording() } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .shadow(color: .red.opacity(viewModel.isRecording ? 0.9 : 0), radius: viewModel.isRecording ? 7 : 0)
                Text(viewModel.isRecording ? Self.format(viewModel.recordingDuration) : "Record")
                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(.red.opacity(viewModel.isRecording ? 0.55 : 0.16)).interactive(),
            in: Capsule()
        )
        .help(viewModel.isRecording ? "Stop Recording" : "Record Mix (Cmd+R)")
    }

    // MARK: - Keyboard shortcuts (hidden buttons; text fields / WebView keep their keys)

    private var shortcutButtons: some View {
        Group {
            Button("") { viewModel.togglePlayPause(.a) }
                .keyboardShortcut(" ", modifiers: [])
            Button("") { viewModel.togglePlayPause(.b) }
                .keyboardShortcut(" ", modifiers: [.shift])
            Button("") { viewModel.nudgeCrossfader(delta: -0.08) }
                .keyboardShortcut("[", modifiers: [])
            Button("") { viewModel.nudgeCrossfader(delta: 0.08) }
                .keyboardShortcut("]", modifiers: [])
            Button("") { viewModel.toggleRecording() }
                .keyboardShortcut("r", modifiers: [.command])
            Button("") {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                    viewModel.isLibraryExpanded.toggle()
                }
            }
            .keyboardShortcut("l", modifiers: [.command])
            Button("") { viewModel.triggerSmartAutoTransition() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("") {
                if viewModel.showFullLibrarySheet {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                }
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}
