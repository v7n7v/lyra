import SwiftUI
import AppKit
import AVFoundation
import LyraCore
import LyraDSP

/// The Lite console (M2): "put on music and let Lyra DJ".
///
/// Same engine, same Autopilot and the same ambient backdrop and hardware theme as `MainConsoleView`;
/// only what is on screen changes. Two simple deck cards around a big Autopilot panel, the
/// crossfader, an Up next strip and the Library drawer. Platters, EQ, filter, trim, FX, XY pad,
/// stunts, hot cues, CUE, the headphone device, MIDI and the waveform stage are not shown.
///
/// Per-frame readouts (time left, progress) read `TelemetryStore` through small host views, so the
/// cards never re-render at 60 Hz.
@MainActor
public struct LiteConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    /// Height of the deck / autopilot row. Fixed while the Library is open; grows (to a cap) when it
    /// is collapsed so a tall window still looks composed.
    private static let rowHeight: CGFloat = 340
    private static let rowMaxHeight: CGFloat = 470
    private static let stripHeight: CGFloat = 92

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

                    // Centre the decks + Up next block in tall windows instead of leaving one empty band.
                    if !viewModel.isLibraryExpanded {
                        Spacer(minLength: 0)
                    }

                    HStack(alignment: .top, spacing: 14) {
                        LiteDeckCard(deck: .a, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                            .tutorialAnchor(.liteDeck(.a))
                        LiteCenterColumn(viewModel: viewModel)
                            .frame(width: 412)
                        LiteDeckCard(deck: .b, viewModel: viewModel)
                            .frame(maxWidth: .infinity)
                            .tutorialAnchor(.liteDeck(.b))
                    }
                    .frame(
                        minHeight: Self.rowHeight,
                        maxHeight: viewModel.isLibraryExpanded ? Self.rowHeight : Self.rowMaxHeight
                    )
                    .layoutPriority(1)

                    LiteUpNextSlot(viewModel: viewModel)
                        .frame(height: Self.stripHeight)
                        .layoutPriority(1)
                        .tutorialAnchor(.liteUpNext)

                    if !viewModel.isLibraryExpanded {
                        Spacer(minLength: 8)
                    }

                    LibraryDrawerView(viewModel: viewModel, isFullOverlay: false)
                        .frame(maxWidth: .infinity, maxHeight: viewModel.isLibraryExpanded ? .infinity : 54)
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

    // MARK: - Top bar (50 pt)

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

// MARK: - Shared clock formatting

private enum LiteClock {
    /// `m:ss` for a time in seconds; "--:--" when unknown.
    static func format(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Deck card

/// A simple deck: artwork, title and artist, a progress bar with time left, a BPM badge with
/// half/double-time keys, and play / pause.
@MainActor
private struct LiteDeckCard: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var accent: Color { viewModel.colorTheme.accent(for: deck) }

    private var isOnAir: Bool {
        let (gainA, gainB) = CrossfaderMath.gains(
            position: viewModel.masterParams.crossfader,
            curve: viewModel.masterParams.crossfaderCurve
        )
        let gain = deck == .a ? gainA : gainB
        return gain > 0.08 && state.params.channelFader > 0.05
    }

    private var isNextUp: Bool {
        if let preview = viewModel.autopilotReadoutPreview { return preview.nextDeck == deck }
        guard viewModel.autopilotIsEnabled,
              let nextID = viewModel.autopilotNextTrackID,
              let trackID = state.track?.id else { return false }
        return nextID == trackID && !isOnAir
    }

    private var statusCaption: String {
        if state.isPlaying { return "NOW PLAYING" }
        guard state.track != nil else { return "EMPTY" }
        return isNextUp ? "UP NEXT" : "CUED"
    }

    var body: some View {
        let hasTrack = state.track != nil && state.track?.title.isEmpty == false
        let title = hasTrack ? (state.track?.title ?? "Untitled Track") : "No Track Loaded"
        let artist: String = {
            if let status = viewModel.deckAdapterStatus[deck] { return status }
            guard let track = state.track else { return "Pick a song from the Library below" }
            return track.artist.isEmpty ? "Unknown Artist" : track.artist
        }()
        let adapterProblem = viewModel.deckAdapterStatus[deck] != nil

        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .opacity(state.isPlaying && isOnAir ? 1 : 0.7)
                Text(deck.displayName)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer(minLength: 6)
                if state.isPlaying && isOnAir {
                    HStack(spacing: 5) {
                        HardwareLED(color: StudioPalette.ledRed, isOn: true, width: 6, height: 6)
                            .frame(width: 6, height: 6)
                        Text("ON AIR")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(Color.white.opacity(0.9))
                    }
                }
                Text(statusCaption)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.0)
                    .foregroundStyle(state.isPlaying ? Color.white.opacity(0.92) : Color.white.opacity(0.5))
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .hardwarePill(tint: nil, interactive: false)
            }
            .frame(height: 24)

            Spacer(minLength: 10)

            // Artwork + title and artist
            HStack(alignment: .center, spacing: 16) {
                LiteArtworkView(track: state.track, size: 132, accent: accent)

                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(hasTrack ? Color.white : Color.white.opacity(0.62))
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(artist)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(adapterProblem ? StudioPalette.amber : Color.white.opacity(0.74))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .help(artist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 132)

            Spacer(minLength: 12)

            // Progress and time left (telemetry-driven, no card re-render)
            LiteProgressHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                fallbackTime: state.currentTime,
                fallbackDuration: state.duration,
                isPlaying: state.isPlaying,
                accent: accent,
                onSeek: { [weak viewModel] seconds in viewModel?.seek(deck, to: seconds) }
            )
            .frame(height: 28)

            Spacer(minLength: 12)

            // Play / pause and the BPM badge
            HStack(spacing: 10) {
                Button { viewModel.togglePlayPause(deck) } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .ledLegend(StudioPalette.ledGreen, isOn: state.isPlaying, offColor: Color.white.opacity(0.92))
                        .offset(y: -3)
                        .frame(width: 72, height: 50)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: state.isPlaying, cornerRadius: 13)
                .disabled(state.track == nil)
                .help(state.isPlaying ? "Pause" : "Play")
                .accessibilityLabel(state.isPlaying ? "Pause \(deck.displayName)" : "Play \(deck.displayName)")

                Spacer(minLength: 6)

                bpmBadge
            }
            .frame(height: 50)
        }
        .padding(18)
        .frame(maxHeight: .infinity)
        .background(alignment: .center) { atmosphere }
        .hardwarePanel(tint: nil, cornerRadius: 26)
    }

    /// Soft deck-coloured wash behind a playing card: light from the deck, not a fill on the cap.
    private var atmosphere: some View {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
            .fill(LinearGradient(
                colors: [accent.opacity(state.isPlaying ? 0.10 : 0.04), .clear],
                startPoint: .topLeading,
                endPoint: .center
            ))
            .allowsHitTesting(false)
    }

    // MARK: BPM badge with half/double keys

    private var bpmBadge: some View {
        let multiplier = viewModel.tempoMultiplier(for: deck)
        let bpm = viewModel.effectiveBPM(deck)
        let hasTrack = state.track != nil
        return HStack(spacing: 6) {
            tempoKey("/2", .half, current: multiplier)
                .disabled(!hasTrack)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(bpm.map { $0 > 0 ? String(format: "%.1f", $0) : "—" } ?? "—")
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                Text("BPM")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .hardwarePill(tint: nil, interactive: false)
            .help("Tempo of this song. If it reads half or double, tap /2 or ×2. Lyra remembers it for this song.")

            tempoKey("×2", .double, current: multiplier)
                .disabled(!hasTrack)
        }
        .tutorialAnchor(.liteTempoFix(deck))
    }

    private func tempoKey(_ label: String, _ key: TempoFixKey, current: Double) -> some View {
        let lit = key.isLit(for: current)
        return Button {
            viewModel.setTempoMultiplier(deck, key.multiplier(afterPressingFrom: viewModel.tempoMultiplier(for: deck)))
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .black, design: .rounded))
                .ledLegend(StudioPalette.ledAmber, isOn: lit, offColor: Color.white.opacity(0.82))
                .offset(y: -2)
                .frame(width: 42, height: 40)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: lit, cornerRadius: 10)
        .help(key == .half ? "Tempo reads double: halve it" : "Tempo reads half: double it")
        .accessibilityLabel(key == .half ? "Halve tempo" : "Double tempo")
    }
}

// MARK: - Telemetry host

/// Progress bar with elapsed and time-left labels. Reads `TelemetryStore` directly (like the main
/// console's progress host), redrawing at 4 Hz only while the deck plays.
@MainActor
private struct LiteProgressHost: View {
    let telemetry: TelemetryStore
    let deck: DeckID
    let fallbackTime: Double
    let fallbackDuration: Double
    let isPlaying: Bool
    let accent: Color
    /// Click or drag on the bar to jump to a point in the song.
    var onSeek: ((Double) -> Void)? = nil

    var body: some View {
        if isPlaying {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in row }
        } else {
            row
        }
    }

    @ViewBuilder
    private var row: some View {
        let live = telemetry.playhead(for: deck)
        let current = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : fallbackTime
        let duration = live.duration > 0 ? live.duration : fallbackDuration
        let progress = duration > 0 ? min(1, max(0, current / duration)) : 0

        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(LinearGradient(colors: [Color.white.opacity(0.88), accent.opacity(0.9)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: duration > 0 ? max(6, geo.size.width * progress) : 0)
                }
            }
            .frame(height: 5)
            .deckSeekable(duration: onSeek == nil ? 0 : duration, accent: accent) { onSeek?($0) }

            HStack {
                Text(duration > 0 ? LiteClock.format(current) : "--:--")
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer()
                Text("LEFT")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.4))
                Text(duration > 0 ? "−" + LiteClock.format(max(0, duration - current)) : "--:--")
                    .foregroundStyle(Color.white.opacity(0.88))
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
    }
}

// MARK: - Artwork

/// Square artwork: embedded art for local files, the https artwork URL otherwise, a note placeholder
/// when there is none. Loads off the main thread; nothing is written to disk.
@MainActor
private struct LiteArtworkView: View {
    let track: TrackMetadata?
    let size: CGFloat
    let accent: Color

    @State private var localImage: NSImage?

    private var taskID: String { "\(track?.id ?? "")|\(track?.artworkURL ?? "")" }

    private var remoteURL: URL? {
        guard let url = DeckView.highResArtworkURL(from: track?.artworkURL), url.scheme == "https" else { return nil }
        return url
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Color.clear
            .frame(width: size, height: size)
            .overlay {
                if let localImage {
                    Image(nsImage: localImage).resizable().scaledToFill()
                } else if let remoteURL {
                    AsyncImage(url: remoteURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(shape)
            .background(Color.white.opacity(0.05), in: shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.4), Color.white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.75
                )
            }
            .shadow(color: .black.opacity(0.45), radius: 12, y: 5)
            .task(id: taskID) { await loadLocalArtwork() }
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.09), accent.opacity(0.10), Color.black.opacity(0.28)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Color.white.opacity(0.48))
        }
    }

    private func loadLocalArtwork() async {
        localImage = nil
        guard let track, case .localFile(let path) = track.source else { return }
        let data: Data? = await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
            for item in metadata where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue) { return data }
            }
            return nil
        }.value
        if !Task.isCancelled, let data { localImage = NSImage(data: data) }
    }
}

// MARK: - Centre column: Autopilot panel + crossfader

@MainActor
private struct LiteCenterColumn: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: 10) {
            LiteAutopilotPanel(viewModel: viewModel)
                .frame(maxHeight: .infinity)
            LiteCrossfaderCard(viewModel: viewModel)
                .tutorialAnchor(.liteCrossfader)
        }
    }
}

@MainActor
private struct LiteCrossfaderCard: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: 10) {
            Text("A")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledBlue)
                .frame(width: 14)

            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                HardwareLinearFader(
                    orientation: .horizontal,
                    value: visual?.crossfader ?? viewModel.masterParams.crossfader,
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
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledAmber)
                .frame(width: 14)
        }
        .padding(.horizontal, 18)
        .frame(height: 64)
        .hardwarePanel(tint: nil, cornerRadius: 22)
        .help("Crossfader (double-click centers)")
    }
}

// MARK: - Autopilot panel

@MainActor
private struct LiteAutopilotPanel: View {
    @ObservedObject var viewModel: StudioViewModel

    private var settings: AutopilotSettings { viewModel.settings.autopilot }
    private var isOn: Bool { viewModel.autopilotReadoutPreview?.enabled ?? viewModel.autopilotIsEnabled }

    var body: some View {
        let word = LiteTransitionStyle(style: settings.style)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HardwareLED(color: StudioPalette.ledGreen, isOn: isOn, width: 14, height: 3)
                    .frame(width: 14, height: 3)
                Text("AUTOPILOT")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(isOn ? Color.white.opacity(0.95) : Color.white.opacity(0.6))
                Spacer(minLength: 0)
            }
            .frame(height: 16)

            Spacer(minLength: 6)

            LiteAutopilotReadoutView(
                autopilot: viewModel.autopilot,
                preview: viewModel.autopilotReadoutPreview,
                isEnabled: viewModel.autopilotIsEnabled
            )
            .frame(height: 46)

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                Button { viewModel.toggleAutopilot() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isOn ? "stop.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                        Text(isOn ? "Stop" : "Start")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                    }
                    .ledLegend(StudioPalette.ledGreen, isOn: isOn, offColor: Color.white.opacity(0.94))
                    .offset(y: -3)
                    .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: isOn, cornerRadius: 14)
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
                .tutorialAnchor(.liteAutopilot)
                .help(isOn ? "Stop Autopilot (the current song keeps playing)" : "Start Autopilot: Lyra plays and mixes your queue (⇧⌘A)")
                .accessibilityLabel(isOn ? "Stop Autopilot" : "Start Autopilot")

                let canMix = viewModel.mixNowAvailable
                Button { viewModel.mixNow() } label: {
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
                .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: viewModel.isAutoTransitioning, cornerRadius: 14)
                .disabled(!canMix)
                .frame(width: 148)
                .tutorialAnchor(.liteMixNow)
                .help("Start the next transition now (⇧⌘M)")
                .accessibilityLabel("Mix now")
            }
            .frame(height: 60)

            Spacer(minLength: 10)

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
        }
        .padding(18)
        .frame(maxHeight: .infinity)
        .hardwarePanel(tint: isOn ? StudioPalette.ledGreen : nil, cornerRadius: 26)
    }
}

/// Recessed status window for the Autopilot panel (phase countdown and the planned transition).
@MainActor
private struct LiteAutopilotReadoutView: View {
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

        VStack(alignment: .leading, spacing: 3) {
            Text(readout.title)
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .tracking(0.5)
                .foregroundStyle(accent)
                .shadow(color: enabled ? accent.opacity(0.5) : .clear, radius: 2.5)
                .lineLimit(1)
            Text(readout.detail ?? " ")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.62))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 46)
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HardwareSurface.recess)
                    if let progress = readout.progress {
                        Rectangle()
                            .fill(LinearGradient(colors: [accent.opacity(0.22), accent.opacity(0.07)], startPoint: .leading, endPoint: .trailing))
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
        .accessibilityLabel("Autopilot status")
        .accessibilityValue([readout.title, readout.detail].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - Up next strip

/// The Up Next slot below the decks: the AI DJ Live Strip while a set is active (the same 92 pt), otherwise the
/// queue strip. It observes the session itself, so only this slot re-renders when the set changes.
@MainActor
private struct LiteUpNextSlot: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var session: AIDJSessionController

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self._session = ObservedObject(wrappedValue: viewModel.aiDJSession)
    }

    var body: some View {
        if session.isActive {
            AIDJLiveStrip(session: session, style: .stacked)
                .frame(maxWidth: .infinity)
                .frame(height: 92)
                .hardwarePanel(tint: nil, cornerRadius: 22)
        } else {
            LiteUpNextStrip(viewModel: viewModel)
        }
    }
}

/// The queue as a horizontal strip of tiles. Reorder, pinning and Smart Order stay in the Library's
/// Queue tab ("Manage").
@MainActor
private struct LiteUpNextStrip: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var queue: QueueModel

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self._queue = ObservedObject(wrappedValue: viewModel.queue)
    }

    var body: some View {
        let upcoming = queue.upcoming
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("UP NEXT")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.85))
                Text(upcoming.isEmpty ? "Empty" : "\(upcoming.count) song\(upcoming.count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                Button {
                    viewModel.selectedLibraryTab = .queue
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        viewModel.isLibraryExpanded = true
                    }
                } label: {
                    Text("Manage")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
                .help("Reorder, pin or clear the queue in the Library")
            }
            .frame(width: 84, alignment: .leading)

            if upcoming.isEmpty {
                emptyState
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(upcoming.prefix(40).enumerated()), id: \.element.id) { index, item in
                            LiteQueueTile(index: index + 1, item: item) {
                                queue.remove(ids: [item.id])
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: 92)
        .hardwarePanel(tint: nil, cornerRadius: 22)
    }

    private var emptyState: some View {
        let keepsGoing = viewModel.settings.autopilot.continueWhenQueueEnds
        return HStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.4))
            Text(keepsGoing
                 ? "Nothing queued. Add songs from the Library and press Start; Lyra keeps playing when they run out."
                 : "Nothing queued. Add songs from the Library, then press Start.")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(HardwareSurface.recess.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.vertical, 10)
    }
}

@MainActor
private struct LiteQueueTile: View {
    let index: Int
    let item: QueueItem
    let onRemove: () -> Void

    private var artworkURL: URL? {
        guard let raw = item.artworkURL, let url = URL(string: raw), url.scheme == "https" else { return nil }
        return url
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(spacing: 10) {
            Group {
                if let artworkURL {
                    AsyncImage(url: artworkURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            art
                        }
                    }
                } else {
                    art
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(alignment: .topLeading) {
                Text("\(index)")
                    .font(.system(size: 9, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Color.black.opacity(0.7), in: Capsule())
                    .padding(2)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(item.artist.isEmpty ? "Unknown Artist" : item.artist)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
                if let seconds = item.durationSeconds {
                    Text(LiteClock.format(seconds))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.4))
                }
            }
            .frame(width: 150, alignment: .leading)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove from the queue")
            .accessibilityLabel("Remove \(item.title) from the queue")
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(width: 262, height: 62)
        .background(Color.black.opacity(0.26), in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75) }
    }

    private var art: some View {
        ZStack {
            Color.white.opacity(0.07)
            Image(systemName: "music.note")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}
