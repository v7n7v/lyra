import SwiftUI
import GlassDeckCore
import GlassDeckDSP

/// Root DJ console: top bar, waveform stage, decks + mixer, library drawer.
@MainActor
public struct MainConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var showRouting = false

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    public var body: some View {
        ZStack {
            AmbientGlassBackdrop(
                crossfader: viewModel.masterParams.crossfader,
                bassEnergyA: viewModel.deckA.meter.lowEnergy,
                bassEnergyB: viewModel.deckB.meter.lowEnergy,
                isPlayingA: viewModel.deckA.isPlaying,
                isPlayingB: viewModel.deckB.isPlaying
            )

            VStack(spacing: 12) {
                topBar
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
                    onSeekB: { viewModel.seek(.b, to: $0) }
                )

                if !viewModel.isCompactMode {
                    HStack(alignment: .top, spacing: 12) {
                        DeckView(deck: .a, viewModel: viewModel)
                        MixerCenterView(viewModel: viewModel)
                            .frame(width: 300)
                        DeckView(deck: .b, viewModel: viewModel)
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        DeckView(deck: .a, viewModel: viewModel)
                        MixerCenterView(viewModel: viewModel)
                            .frame(width: 300)
                        DeckView(deck: .b, viewModel: viewModel)
                    }
                }

                LibraryDrawerView(viewModel: viewModel)
            }
            .padding(14)
        }
        .frame(minWidth: 1240, minHeight: 760)
        .background(shortcutButtons)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "rainbow")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.cyan)
                    .shadow(color: .cyan.opacity(0.8), radius: 6)
                Text("GlassDeck")
                    .font(.system(size: 17, weight: .black, design: .rounded))
            }

            Text(viewModel.statusMessage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .liquidGlassPill(tint: .white.opacity(0.08), interactive: false)

            Spacer()

            GlassVUMeter(
                leftLevel: viewModel.masterPeakLeft,
                rightLevel: viewModel.masterPeakRight,
                segmentCount: 16,
                accentColor: .green
            )
            .frame(width: 110, height: 18)

            Button { showRouting.toggle() } label: {
                Label("Routing", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .liquidGlassPill(tint: .white.opacity(0.10), interactive: true)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showRouting, arrowEdge: .top) {
                AudioRoutingPopover(viewModel: viewModel)
            }

            recordButton

            Button {
                viewModel.isCompactMode.toggle()
            } label: {
                Label(
                    viewModel.isCompactMode ? "Full" : "Compact",
                    systemImage: viewModel.isCompactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical"
                )
                .font(.system(size: 11, weight: .bold))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .liquidGlassPill(tint: .white.opacity(0.10), interactive: true)
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                    viewModel.isLibraryExpanded.toggle()
                }
            } label: {
                Label("Library", systemImage: "music.note.list")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .liquidGlassPill(
                        tint: (viewModel.isLibraryExpanded ? Color.cyan : Color.white).opacity(0.18),
                        interactive: true
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .liquidGlassCard(tint: .white.opacity(0.07), cornerRadius: 18)
    }

    private var recordButton: some View {
        Button { viewModel.toggleRecording() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                    .shadow(color: .red.opacity(viewModel.isRecording ? 0.9 : 0), radius: viewModel.isRecording ? 7 : 0)
                Text(viewModel.isRecording ? Self.format(viewModel.recordingDuration) : "Record")
                    .font(.system(size: 11, weight: .black, design: .monospaced))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(.red.opacity(viewModel.isRecording ? 0.55 : 0.15)).interactive(),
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
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                    viewModel.isLibraryExpanded.toggle()
                }
            }
            .keyboardShortcut("l", modifiers: [.command])
            Button("") { viewModel.triggerSmartAutoTransition() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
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
