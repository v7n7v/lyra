import SwiftUI
import GlassDeckCore
import GlassDeckDSP

/// Root DJ console: clean macOS 27 Liquid Glass top bar, waveform stage,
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

                    HStack(alignment: .center, spacing: 14) {
                        DeckView(deck: .a, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                        MixerCenterView(viewModel: viewModel)
                            .frame(width: 404)
                        DeckView(deck: .b, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxHeight: viewModel.isLibraryExpanded ? nil : .infinity, alignment: .center)
                    .layoutPriority(1)

                    LibraryDrawerView(viewModel: viewModel, isFullOverlay: false)
                        .frame(maxHeight: viewModel.isLibraryExpanded ? .infinity : 54)
                        .layoutPriority(viewModel.isLibraryExpanded ? 0 : 2)
                }
                .padding(.top, 26)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)

                if viewModel.showFullLibrarySheet {
                    fullLibraryOverlay(in: proxy.size)
                }
            }
        }
        .frame(minWidth: 1320, minHeight: 820)
        .background(shortcutButtons)
    }

    // MARK: - Full-Height YT Music Sign-In & Crate Sheet

    private func fullLibraryOverlay(in size: CGSize) -> some View {
        let sheetWidth = max(960, size.width * 0.92)
        let sheetHeight = min(size.height - 28, max(640, size.height * 0.88))

        return ZStack {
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

    // MARK: - Top Bar (Clean Apple macOS 27 Liquid Glass, 50pt tall)

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                Text("GlassDeck")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
            }

            if let stunt = viewModel.activeStuntLabel {
                Text(stunt)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .liquidGlassPill(tint: theme.fxAccent.opacity(0.24), interactive: false)
            } else {
                Text(viewModel.statusMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .liquidGlassPill(tint: nil, interactive: false)
            }

            Spacer(minLength: 10)

            GlassVUMeter(
                leftLevel: viewModel.masterPeakLeft,
                rightLevel: viewModel.masterPeakRight,
                segmentCount: 18,
                accentColor: theme.deckA,
                isHorizontal: true
            )
            .frame(width: 112, height: 14)

            Button {
                viewModel.selectedLibraryTab = .youtubeMusic
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.showFullLibrarySheet = true
                }
            } label: {
                Label("YouTube Music", systemImage: "music.note.tv")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 36)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: theme.deckA.opacity(0.16), interactive: true)

            Button { showRouting.toggle() } label: {
                Label("Routing", systemImage: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 36)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: nil, interactive: true)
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
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 36)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: viewModel.isCompactMode ? Color.white.opacity(0.14) : nil, interactive: true)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .liquidGlassCard(tint: nil, cornerRadius: 20, glowIntensity: 0.08)
    }

    private var recordButton: some View {
        Button { viewModel.toggleRecording() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(GlassPalette.crimson)
                    .frame(width: 8, height: 8)
                Text(viewModel.isRecording ? Self.format(viewModel.recordingDuration) : "Record")
                    .font(.system(size: 13, weight: .semibold, design: viewModel.isRecording ? .monospaced : .default))
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .buttonStyle(.plain)
        .liquidGlassPill(
            tint: viewModel.isRecording ? GlassPalette.crimson.opacity(0.32) : nil,
            interactive: true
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
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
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
