import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import QuartzCore
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

/// Proportional hardware-style DJ deck card with a 206pt
/// out-of-process WindowServer platter, gallery-grade Now Playing showcase,
/// 3D hardware buttons, and a switchable FX / XY Touch Pad lower strip.
@MainActor
public struct DeckView: View {
    public let deck: DeckID
    @ObservedObject public var viewModel: StudioViewModel

    @State private var lowerMode: LowerStripMode = .fxRack
    @State private var isDropTargeted: Bool = false
    @State private var resolvedArtworkNSImage: NSImage? = nil
    @State private var resolvedAtmosphereNSImage: NSImage? = nil
    @State private var showAllFXPopover: Bool = false
    @State private var deckWidth: CGFloat = 640

    /// Narrow decks (small windows) switch to a compact layout so nothing overlaps.
    private var isCompact: Bool { deckWidth < 560 }
    private var platterSize: CGFloat { isCompact ? 160 : 206 }
    @State private var popoverTargetSlot: Int = 0
    @State private var showBPMPopover: Bool = false

    private enum LowerStripMode: String, CaseIterable, Identifiable {
        case fxRack = "FX"
        case xyPrismPad = "XY Pad"
        var id: String { rawValue }
    }

    public init(deck: DeckID, viewModel: StudioViewModel) {
        self.deck = deck
        self.viewModel = viewModel
    }

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var params: DeckChannelParams { state.params }
    private var theme: StudioColorTheme { viewModel.colorTheme }
    private var accent: Color { theme.accent(for: deck) }
    private var secondary: Color { theme.secondary(for: deck) }
    private var fxAccent: Color { theme.fxAccent }

    private var isOnAir: Bool {
        let (gainA, gainB) = CrossfaderMath.gains(
            position: viewModel.masterParams.crossfader,
            curve: viewModel.masterParams.crossfaderCurve
        )
        let xfGain = deck == .a ? gainA : gainB
        return xfGain > 0.08 && params.channelFader > 0.05
    }

    private var isLiveOnAir: Bool {
        state.isPlaying && isOnAir
    }

    private var artworkTaskID: String {
        "\(state.track?.id ?? "")|\(state.track?.artworkURL ?? "")"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            platterRow
            transport
            lowerCreativeSection
        }
        .padding(isCompact ? 16 : 20)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - deckWidth) > 1 { deckWidth = width }
        }
        .background(deckWholeCardArtworkAtmosphere)
        .hardwarePanel(tint: nil, cornerRadius: 26)
        .tutorialAnchor(.deckCard(deck))
        .overlay {
            if isDropTargeted {
                dropTargetOverlay
            }
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .task(id: artworkTaskID) {
            await loadResolvedArtwork()
        }
    }

    @ViewBuilder
    private var deckWholeCardArtworkAtmosphere: some View {
        let cardShape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        Color.clear
            .overlay {
                if let blurredArt = resolvedAtmosphereNSImage {
                    Image(nsImage: blurredArt)
                        .resizable()
                        .scaledToFill()
                        .opacity(state.isPlaying ? 0.24 : 0.16)
                }
            }
            .overlay {
                LinearGradient(
                    colors: [Color.black.opacity(0.30), Color.black.opacity(0.40)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .overlay {
                RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.22)],
                    center: .center,
                    startRadius: 60,
                    endRadius: 340
                )
            }
            .clipShape(cardShape)
            .allowsHitTesting(false)
    }

    private var dropTargetOverlay: some View {
        let cardShape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return ZStack {
            cardShape
                .fill(Color.black.opacity(0.32))
            cardShape
                .strokeBorder(accent.opacity(0.75), lineWidth: 1.5)
            Label("Drop to Load \(deck.displayName)", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .hardwarePill(tint: accent.opacity(0.24), interactive: false)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Header (single streamlined status + action row)

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .opacity(isLiveOnAir ? 1.0 : 0.78)
                Text(deck.displayName)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .hardwarePill(tint: nil, interactive: false)

            sourcePill

            if isLiveOnAir {
                HStack(spacing: 5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                    Text("ON AIR")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .hardwarePill(tint: nil, interactive: false)
            }

            Spacer(minLength: 4)

            Button { openLocalPanel() } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .hardware3DKeycap(cornerRadius: 16)
            }
            .help("Load Local Audio File")
        }
        .buttonStyle(.plain)
        .frame(height: 38)
    }

    @ViewBuilder
    private var sourcePill: some View {
        switch state.track?.source {
        case .youtubeMusic:
            servicePill(.youtubeMusic)

        case .stream(let service, _, _):
            servicePill(service)

        case .localFile:
            HStack(spacing: 5) {
                Circle()
                    .fill(accent.opacity(0.85))
                    .frame(width: 6, height: 6)
                Text("Local Audio")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .hardwarePill(tint: nil, interactive: false)

        default:
            Text("Ready")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .hardwarePill(tint: nil, interactive: false)
        }
    }

    /// The deck's streaming service: its name, with the service symbol for services other than YouTube Music.
    private func servicePill(_ service: StreamingService) -> some View {
        HStack(spacing: 5) {
            if service == .youtubeMusic {
                Circle()
                    .fill(StudioPalette.emerald)
                    .frame(width: 6, height: 6)
            } else {
                Image(systemName: service.symbolName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(StudioPalette.emerald)
            }
            Text(service.displayName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.88))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .hardwarePill(tint: nil, interactive: false)
    }

    // MARK: - 206pt Platter Disk + Now Playing Glass Showcase

    private var platterRow: some View {
        HStack(alignment: .center, spacing: isCompact ? 14 : 16) {
            machinedGlassPlatter

            VStack(alignment: .leading, spacing: isCompact ? 6 : 10) {
                nowPlayingShowcase
                    .frame(maxWidth: .infinity)
                    .frame(height: isCompact ? 90 : 132)

                bpmAndTempoStrip
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
            }
            .frame(maxWidth: .infinity)
            .frame(height: platterSize)
        }
    }

    private var nowPlayingShowcase: some View {
        let hasTrack = state.track != nil && state.track?.title.isEmpty == false
        let titleText = hasTrack ? (state.track?.title ?? "Untitled Track") : "No Track Loaded"
        let artistText = state.track?.artist.isEmpty == false
            ? (state.track?.artist ?? "")
            : (hasTrack ? "Unknown Artist" : (viewModel.settings.enabledServices.count > 1
                ? "Drop audio or drag from your Library"
                : "Drop audio or drag from YouTube Music"))
        let statusCaption = state.isPlaying ? "NOW PLAYING" : (hasTrack ? "CUED" : "READY TO MIX")
        let artShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return HStack(alignment: .center, spacing: 14) {
            DeckArtworkView(
                artworkImage: resolvedArtworkNSImage,
                artworkURL: state.track?.artworkURL,
                size: isCompact ? 72 : 118,
                cornerRadius: isCompact ? 12 : 16,
                placeholderSize: isCompact ? 24 : 36,
                accent: accent
            )
            .background(Color.white.opacity(0.05), in: artShape)
            .overlay {
                artShape
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.40), Color.white.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: Color.black.opacity(0.45), radius: 12, y: 5)
            .overlay(alignment: .topLeading) {
                if isNextUp { nextBadge.padding(5) }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.isPlaying ? accent : Color.white.opacity(0.38))
                        .frame(width: 5.5, height: 5.5)

                    Text(statusCaption)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(1.0)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(state.isPlaying ? Color.white.opacity(0.92) : Color.white.opacity(0.55))

                    if state.isPlaying {
                        MiniEqualizerBars(isPlaying: true, accent: accent)
                    }

                    Spacer(minLength: 0)
                }

                Text(titleText)
                    .font(.system(size: isCompact ? 17 : 22, weight: .bold, design: .rounded))
                    .tracking(-0.35)
                    .foregroundStyle(hasTrack ? Color.white : Color.white.opacity(0.68))
                    .lineLimit(isCompact ? 1 : 2)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)

                if let adapterStatus = viewModel.deckAdapterStatus[deck] {
                    // A streaming adapter problem takes the artist line (same size: no layout jump).
                    Label(adapterStatus, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: isCompact ? 12.5 : 15, weight: .medium))
                        .foregroundStyle(StudioPalette.amber)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(adapterStatus)
                } else {
                    Text(artistText)
                        .font(.system(size: isCompact ? 12.5 : 15, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                // Under the artist at every width: inline with the caption it made the regular card wider than
                // its slot (≈1500–1700 pt windows), and the self-measured width then kept it there.
                analysisBadges

                if !isCompact, let album = state.track?.album, !album.isEmpty {
                    Text(album)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: - Autopilot badges (analysis key / BPM, NEXT)

    private var analysis: TrackAnalysis? { viewModel.deckAnalysis[deck] }

    /// This deck holds the track autopilot will play next and is not on air yet.
    private var isNextUp: Bool {
        if let preview = viewModel.autopilotReadoutPreview { return preview.nextDeck == deck }
        guard viewModel.autopilotIsEnabled,
              let nextID = viewModel.autopilotNextTrackID,
              let trackID = state.track?.id else { return false }
        return nextID == trackID && !isOnAir
    }

    private var nextBadge: some View {
        HStack(spacing: 4) {
            // The LED's bloom overflows its lens; pin the layout size so the badge stays compact.
            HardwareLED(color: StudioPalette.ledAmber, isOn: true, width: 6, height: 6)
                .frame(width: 6, height: 6)
            Text("NEXT")
                .font(.system(size: 8.5, weight: .black, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .padding(.horizontal, 6)
        .frame(height: 16)
        .hardwarePill(tint: nil, interactive: false)
        .help("Autopilot has this track ready for the next transition")
        .accessibilityLabel("Next up")
    }

    /// Key verdict against the playing song, for the idle deck only (nil on the on-air deck or when
    /// nothing is playing). Reads cached state, never triggers analysis.
    private func idleKeyVerdict(_ key: MusicalKey) -> HarmonicBadge? {
        guard let reference = viewModel.onAirDeckForKeys, reference != deck else { return nil }
        return HarmonicBadge.compatibility(onAir: viewModel.deckAnalysis[reference]?.key, candidate: key)
    }

    /// Camelot key and analyzed tempo from the cached analysis (hidden until a track is analyzed).
    @ViewBuilder
    private var analysisBadges: some View {
        if analysis?.key != nil || analysis?.grid != nil {
            HStack(spacing: 4) {
                if let key = analysis?.key {
                    let sure = key.confidence >= HarmonicBadge.minimumKeyConfidence
                    // Idle deck only: how this key sits against the song that is playing. The on-air deck
                    // (or nothing playing) stays neutral.
                    let verdict = idleKeyVerdict(key)
                    HStack(spacing: 4) {
                        HarmonicKeyLED(verdict: verdict)
                        Text(key.camelot)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(sure ? 0.92 : 0.6))
                            .fixedSize()
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .hardwarePill(tint: nil, interactive: false)
                    .help(verdict.map { "\($0.text) (key \(key.camelot), \(key.displayName))" }
                          ?? "Key \(key.camelot) (\(key.displayName))" + (sure ? "" : " · low confidence"))
                }
                if let grid = analysis?.grid {
                    let sure = grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch
                    HStack(spacing: 3) {
                        Image(systemName: "metronome")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.5))
                        Text(String(format: "%.1f", grid.bpm))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(sure ? 0.92 : 0.6))
                            .fixedSize()
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .hardwarePill(tint: nil, interactive: false)
                    .help(String(format: "Analyzed tempo %.1f BPM (grid confidence %.0f%%)", grid.bpm, grid.confidence * 100))
                }
            }
            .lineLimit(1)
        }
    }

    private var bpmAndTempoStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Row 1: BPM readout (opens the tempo popover, with Tap tempo) + /2 x2 + SYNC. Desktop
            // simplification: TAP moved into the popover, and the hold-to-bend arrows went (the platter
            // drag nudges; the app menu keeps Tap BPM).
            // Width budget (3-digit BPM "171.4"): compact column is 220 pt (426 pt deck at the 1320 pt
            // minimum window), regular is 298 pt. Compact ~210 pt: pill 52 (no "BPM" suffix) + fix 41 +
            // TAP 30 + SYNC 36 + nudges 36 + 5 x 3 gaps. Regular ~291 pt.
            HStack(alignment: .center, spacing: isCompact ? 3 : 4) {
                // M7: the readout opens the BPM nudge popover (no new key in this full row). Amber legend =
                // the tempo is an exact value the user set.
                Button { showBPMPopover.toggle() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(state.displayBPM > 0 ? String(format: "%.1f", state.displayBPM) : "—")
                            .font(.system(size: isCompact ? 14 : 16, weight: .bold, design: .monospaced))
                            .ledLegend(StudioPalette.ledAmber, isOn: state.bpmOverride != nil && state.manualBPM == nil, offColor: .white)
                            .lineLimit(1)
                            .fixedSize()
                        if !isCompact {
                            Text("BPM")
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, isCompact ? 5 : 7)
                    .padding(.vertical, 4)
                    .frame(height: 30)
                    .hardwarePill(tint: nil, interactive: false)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(state.track == nil)
                .popover(isPresented: $showBPMPopover, arrowEdge: .bottom) { bpmNudgePopover }
                .help("Click to nudge or round this track's tempo reading (\(bpmReadoutHelp))")
                .tutorialAnchor(.deckBPM(deck))

                tempoFixKeys

                Button { viewModel.syncTempo(deck) } label: {
                    Text("SYNC")
                        .font(.system(size: isCompact ? 10 : 10.5, weight: .black, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .frame(width: isCompact ? 36 : 46, height: 30)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: false, cornerRadius: 9)
                .contextMenu {
                    Picker("Sync mode", selection: Binding(
                        get: { viewModel.settings.syncMode },
                        set: { viewModel.setSyncMode($0) }
                    )) {
                        Text("Tempo only").tag(SyncMode.tempo)
                        Text("Tempo + beat").tag(SyncMode.tempoAndBeat)
                        Text("Auto (beat for files, tempo for streams)").tag(SyncMode.auto)
                    }
                    .pickerStyle(.inline)
                }
                .help("Match tempo to the opposite deck. Mode: \(StudioViewModel.syncModeSummary(viewModel.settings.syncMode)). Right-click to change the mode.")
                .tutorialAnchor(.deckSync(deck))

                Spacer(minLength: 0)
            }
            .frame(height: 30)

            // Row 2: Native CALayer HardwarePitchSlider (zero NSSliderCell modal loop) + 1.000× readout
            HStack(alignment: .center, spacing: 8) {
                HardwarePitchSlider(
                    value: state.playbackRate,
                    range: 0.85...1.15,
                    defaultValue: 1.0,
                    accentColor: NSColor(accent)
                ) { newRate, isFinal in
                    viewModel.setPlaybackRateLive(deck, rate: newRate, isFinal: isFinal)
                }
                .frame(minWidth: 44, maxWidth: .infinity)
                .frame(height: 18)
                .help("Tempo (double-click resets to 1.000×)")
                .tutorialAnchor(.deckPitch(deck))

                Text(String(format: "%.3f×", state.playbackRate))
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(abs(state.playbackRate - 1.0) > 0.002 ? accent : Color.white.opacity(0.88))
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 50, alignment: .trailing)
                    .onTapGesture(count: 2) { viewModel.setPlaybackRateLive(deck, rate: 1.0, isFinal: true) }
                    .help("Double-click to reset tempo to 1.000×")
            }
            .frame(height: 18)

            // Row 3: Isolated progress bar reading TelemetryStore directly (0 DeckView re-renders)
            DeckProgressBarHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                fallbackTime: state.currentTime,
                fallbackDuration: state.duration,
                isPlaying: state.isPlaying,
                accent: accent,
                songRange: state.songRange,
                onSeek: { [weak viewModel] seconds in viewModel?.seek(deck, to: seconds) }
            )
            .frame(height: 10)
            .contextMenu { mixPointItems }
        }
    }

    /// M1: half/double-time fix. A correction, so the lit key means "the detected tempo is being scaled";
    /// pressing it again (or the other key) returns to the detected tempo. Remembered per track.
    private var tempoFixKeys: some View {
        let keyWidth: CGFloat = isCompact ? 20 : 22
        let hasTrack = state.track != nil
        return HStack(spacing: isCompact ? 1 : 2) {
            tempoFixKey(title: "/2", doubling: false, isOn: state.tempoMultiplier == 0.5, width: keyWidth,
                        help: "Tempo detected at double speed: halve it (remembered for this track)")
            tempoFixKey(title: "×2", doubling: true, isOn: state.tempoMultiplier == 2, width: keyWidth,
                        help: "Tempo detected at half speed: double it (remembered for this track)")
        }
        .opacity(hasTrack ? 1 : 0.45)
        .disabled(!hasTrack)
        .tutorialAnchor(.deckTempoFix(deck))
    }

    private func tempoFixKey(title: String, doubling: Bool, isOn: Bool, width: CGFloat, help: String) -> some View {
        Button { viewModel.toggleTempoCorrection(deck, doubling: doubling) } label: {
            Text(title)
                .font(.system(size: isCompact ? 10 : 10.5, weight: .black, design: .rounded))
                .ledLegend(StudioPalette.ledAmber, isOn: isOn, offColor: Color.white.opacity(0.88))
                .lineLimit(1)
                .fixedSize()
                .frame(width: width, height: 30)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: isOn, cornerRadius: 8)
        .help(isOn ? "Back to the detected tempo" : help)
    }

    // MARK: - BPM nudge popover (M7)

    private var bpmReadoutHelp: String {
        if state.manualBPM != nil { return "tapped tempo" }
        if state.bpmOverride != nil {
            return state.analysedBPM > 0 ? String(format: "set by you, analysed %.2f", state.analysedBPM) : "set by you"
        }
        return "analysed"
    }

    private var bpmNudgePopover: some View {
        let analysed = state.analysedBPM
        let current = state.displayBPM
        let isWhole = abs(current - current.rounded()) < 0.005
        let hasOverride = state.bpmOverride != nil || state.manualBPM != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("TEMPO")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer(minLength: 8)
                Text(current > 0 ? String(format: "%.2f", current) : "—")
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .ledLegend(StudioPalette.ledAmber, isOn: hasOverride, offColor: .white)
                Text("BPM")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
            }

            HStack(spacing: 14) {
                bpmReadoutCell(title: "ANALYSED", value: analysed > 0 ? String(format: "%.2f", analysed) : "—", lit: false)
                if let tapped = state.manualBPM {
                    bpmReadoutCell(title: "TAPPED", value: String(format: "%.2f", tapped), lit: true)
                } else if let override = state.bpmOverride {
                    bpmReadoutCell(title: "YOURS", value: String(format: "%.2f", override), lit: true)
                } else {
                    bpmReadoutCell(title: "YOURS", value: "—", lit: false)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 5) {
                bpmNudgeKey("−1", delta: -1)
                bpmNudgeKey("−0.1", delta: -0.1)
                bpmNudgeKey("−0.01", delta: -0.01)
                bpmNudgeKey("+0.01", delta: 0.01)
                bpmNudgeKey("+0.1", delta: 0.1)
                bpmNudgeKey("+1", delta: 1)
            }

            HStack(spacing: 6) {
                bpmActionKey("Whole number", symbol: "number", enabled: !isWhole) {
                    viewModel.roundBPMToWholeNumber(deck)
                }
                bpmActionKey("Reset to analysed", symbol: "arrow.uturn.backward", enabled: hasOverride) {
                    viewModel.resetBPMToAnalysed(deck)
                }
            }

            bpmActionKey("Tap tempo (click on each beat)", symbol: "hand.tap", enabled: state.track != nil) {
                viewModel.tapBPM(deck)
            }

            Text("Corrects what Lyra reads as this track's tempo (kept for the track, used by SYNC and Autopilot). Playback speed is unchanged.")
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 292)
    }

    private func bpmReadoutCell(title: String, value: String, lit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .tracking(0.7)
                .foregroundStyle(Color.white.opacity(0.42))
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .ledLegend(StudioPalette.ledAmber, isOn: lit, offColor: Color.white.opacity(0.82))
        }
    }

    private func bpmNudgeKey(_ title: String, delta: Double) -> some View {
        Button { viewModel.nudgeBPM(deck, by: delta) } label: {
            Text(title)
                .font(.system(size: 11, weight: .black, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .offset(y: -1.5)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: false, cornerRadius: 8)
        .help(String(format: "Nudge the tempo by %+g BPM", delta))
    }

    private func bpmActionKey(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.white.opacity(enabled ? 0.9 : 0.35))
            .offset(y: -1.5)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: false, cornerRadius: 8)
        .disabled(!enabled)
    }

    // MARK: - Mix points menu (M7 song range)

    /// Items shared by the MIX keycap menu and the platter's context menu.
    @ViewBuilder
    private var mixPointItems: some View {
        let range = state.songRange
        let hasTrack = state.track != nil
        Button("Set mix-in here") { viewModel.setMixPointHere(deck, .mixIn) }
            .disabled(!hasTrack)
        Button("Set mix-out here") { viewModel.setMixPointHere(deck, .mixOut) }
            .disabled(!hasTrack)
        Divider()
        if let range, !range.isEmpty {
            if let mixIn = range.mixInSeconds {
                Text("Mix-in at \(StudioViewModel.formatMixPoint(mixIn))")
            }
            if let mixOut = range.mixOutSeconds {
                Text("Mix-out at \(StudioViewModel.formatMixPoint(mixOut))")
            }
        } else {
            Text("No mix points set")
        }
        Button("Clear mix points", role: .destructive) { viewModel.clearMixPoints(deck) }
            .disabled(range == nil)
    }

    /// A small keycap menu in the lower strip's header row (there is room there; the BPM row is full).
    private var mixPointsMenu: some View {
        let isSet = state.songRange != nil
        return Menu {
            mixPointItems
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "flag.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text("MIX")
                    .font(.system(size: 9.5, weight: .black, design: .rounded))
                    .tracking(0.5)
            }
            .ledLegend(StudioPalette.ledAmber, isOn: isSet, offColor: Color.white.opacity(0.86))
            .offset(y: -1)
            .frame(width: 52, height: 24)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: isSet, cornerRadius: 7)
        .disabled(state.track == nil)
        .help("Mix points: where this track should come in (mix-in) and where its mix out should start (mix-out). The Autopilot uses them. Hot cue keys can set them too (right-click).")
        .tutorialAnchor(.deckMixPoints(deck))
    }

    private var machinedGlassPlatter: some View {
        let platterAccent = accent

        return SmoothPlatterView(
            deck: deck,
            telemetry: viewModel.telemetry,
            fallbackCurrentTime: state.currentTime,
            fallbackDuration: state.duration,
            artworkImage: viewModel.settings.platterShowsAlbumArt ? resolvedArtworkNSImage : nil,
            isPlaying: state.isPlaying,
            playbackRate: state.playbackRate,
            accentColor: NSColor(platterAccent),
            diameter: platterSize,
            onScrubDeltaSeconds: { delta in
                let live = viewModel.telemetry.playhead(for: deck)
                let baseTime = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : state.currentTime
                let dur = live.duration > 0 ? live.duration : state.duration
                let maxDur = dur > 0 ? dur : .greatestFiniteMagnitude
                let next = min(maxDur, max(0, baseTime + delta))
                viewModel.seek(deck, to: next)
            }
        )
        .frame(width: platterSize, height: platterSize)
        .tutorialAnchor(.deckPlatter(deck))
        .contextMenu {
            Toggle("Show Album Art on Platter", isOn: Binding(
                get: { viewModel.settings.platterShowsAlbumArt },
                set: { show in viewModel.updateSettings { $0.platterShowsAlbumArt = show } }
            ))
            Divider()
            mixPointItems
        }
        .help("Drag platter to scrub or nudge playback · Right-click for platter style and mix points")
    }

    // MARK: - Big 3D Hardware Transport + 4 RGB LED Hot Cue Pads (58pt tall)

    private var transport: some View {
        HStack(spacing: isCompact ? 8 : 10) {
            Button { viewModel.togglePlayPause(deck) } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .ledLegend(StudioPalette.ledGreen, isOn: state.isPlaying, offColor: Color.white.opacity(0.92))
                    .offset(y: -3)
                    .frame(width: isCompact ? 56 : 68, height: 58)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: state.isPlaying, cornerRadius: 14)
            .help(state.isPlaying ? "Pause" : "Play")
            .tutorialAnchor(.deckPlay(deck))

            // One stack around the four pads so the tutorial can spotlight them together; the pads share the
            // width exactly as when they sat directly in the transport row.
            HStack(spacing: isCompact ? 8 : 10) {
                ForEach(0..<4, id: \.self) { slot in
                    hotCuePad(slot)
                }
            }
            .tutorialAnchor(.deckHotCues(deck))
        }
    }

    private func hotCuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let isAssigned = cue != nil
        let ledPalette: [Color] = [
            StudioPalette.ledBlue,
            StudioPalette.ledGreen,
            StudioPalette.ledAmber,
            StudioPalette.ledRed
        ]
        let padLED = ledPalette[slot % ledPalette.count]
        let timeLabel = cue.map { Self.format($0.positionSeconds) } ?? "--:--"
        let timeColor: Color = isAssigned ? .white.opacity(0.90) : .white.opacity(0.45)
        let helpText = isAssigned ? "Jump to Hot Cue \(slot + 1) (right-click to clear or use as a mix point)" : "Set Hot Cue \(slot + 1)"

        return Button { viewModel.triggerHotCue(deck, slot: slot) } label: {
            VStack(spacing: 2) {
                Text("\(slot + 1)")
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .ledLegend(padLED, isOn: isAssigned, offColor: Color.white.opacity(0.75))
                Text(timeLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(timeColor)
            }
            .offset(y: -3)
            .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: padLED, isActive: isAssigned, cornerRadius: 12)
        .contextMenu {
            Button("Use as mix-in point") {
                if let cue { viewModel.setMixPoint(deck, .mixIn, at: cue.positionSeconds) }
            }
            .disabled(!isAssigned)
            Button("Use as mix-out point") {
                if let cue { viewModel.setMixPoint(deck, .mixOut, at: cue.positionSeconds) }
            }
            .disabled(!isAssigned)
            Divider()
            Button("Clear Hot Cue \(slot + 1)", role: .destructive) {
                viewModel.clearHotCue(deck, slot: slot)
            }
            .disabled(!isAssigned)
        }
        .help(helpText)
    }

    // MARK: - Lower FX / XY Touch Pad Section (~150pt)

    private var lowerCreativeSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(LowerStripMode.allCases) { mode in
                        let selected = lowerMode == mode
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                lowerMode = mode
                            }
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.58))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .background(
                                    selected ? Color.white.opacity(0.18) : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.black.opacity(0.24), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))

                Spacer()

                mixPointsMenu

                if lowerMode == .xyPrismPad {
                    Picker("FX", selection: Binding(
                        get: { params.fxMode },
                        set: { newMode in viewModel.updateDeckParams(deck) { $0.fxMode = newMode } }
                    )) {
                        ForEach(DeckFXMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 114)
                } else {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(params.fxEnabled ? accent : Color.white.opacity(0.25))
                            .frame(width: 6, height: 6)
                        Text(params.fxEnabled ? "FX Active" : "FX Ready")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(params.fxEnabled ? Color.white : Color.white.opacity(0.52))
                    }
                }
            }
            .frame(height: 28)

            Group {
                switch lowerMode {
                case .fxRack:
                    fxRackStrip
                        .tutorialAnchor(.deckFX(deck))
                case .xyPrismPad:
                    PrismXYPadTelemetryHost(
                        telemetry: viewModel.telemetry,
                        deck: deck,
                        accentColor: accent,
                        secondaryColor: secondary,
                        filterValue: Binding(
                            get: { params.filter },
                            set: { newVal in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.filter = newVal } }
                        ),
                        fxWet: Binding(
                            get: { params.fxWet },
                            set: { newVal in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.fxWet = newVal } }
                        ),
                        fxEnabled: Binding(
                            get: { params.fxEnabled },
                            set: { newVal in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.fxEnabled = newVal } }
                        ),
                        onLivePadChange: { newFilter, newWet, enabled, isFinal in
                            viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { p in
                                p.filter = newFilter
                                p.fxWet = newWet
                                p.fxEnabled = enabled
                            }
                        }
                    )
                }
            }
            .frame(height: 112)
        }
        // The XY pad has no deck of its own in the anchor list: Deck A's whole lower section stands for it,
        // including the "FX | XY Pad" switch the learner presses to reveal the pad.
        .tutorialAnchorIf(deck == .a, .xyPad)
        .onChange(of: viewModel.tutorialXYPadDecks.contains(deck)) { _, showPad in
            withAnimation(.easeInOut(duration: 0.2)) { lowerMode = showPad ? .xyPrismPad : .fxRack }
        }
    }

    private var fxRackStrip: some View {
        let trayShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let rawSlots = viewModel.settings.favoriteFXSlots
        let slots = rawSlots.count >= 4 ? Array(rawSlots.prefix(4)) : DeckFXMode.defaultFavoriteSlots

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { idx in
                        fxSlotButton(idx: idx, mode: slots[idx])
                    }
                }

                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        ForEach([(0.5, "½"), (0.75, "¾"), (1.0, "1")], id: \.0) { fraction, label in
                            let isSelected = params.fxBeatFraction == fraction
                            Button {
                                viewModel.updateDeckParams(deck) { $0.fxBeatFraction = fraction }
                            } label: {
                                Text(label)
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.68))
                                    .frame(width: 34, height: 34)
                            }
                            .buttonStyle(Hardware3DButtonStyle())
                            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: isSelected, cornerRadius: 9)
                        }
                    }

                    Spacer(minLength: 2)

                    Button {
                        if let matchIdx = slots.firstIndex(of: params.fxMode) {
                            popoverTargetSlot = matchIdx
                        }
                        showAllFXPopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("20 FX")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                    }
                    .buttonStyle(Hardware3DButtonStyle())
                    .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: showAllFXPopover, cornerRadius: 10)
                    .popover(isPresented: $showAllFXPopover, arrowEdge: .top) {
                        AllStudioFXPopover(
                            deck: deck,
                            viewModel: viewModel,
                            targetSlot: $popoverTargetSlot,
                            fxAccent: fxAccent,
                            onDismiss: { showAllFXPopover = false }
                        )
                    }
                    .help("Browse all 20 Studio Effects and customize your 4 slots")
                }
            }
            .frame(maxWidth: .infinity)

            HardwareKnob(
                title: "WET",
                value: Binding(
                    get: { params.fxWet },
                    set: { newValue in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.fxWet = newValue } }
                ),
                range: 0...1,
                defaultValue: 0.35,
                isBipolar: false,
                accentColor: StudioPalette.ledBlue,
                size: 52,
                onLiveValueChange: { newValue, isFinal in
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.fxWet = newValue }
                }
            )

            Button {
                viewModel.updateDeckParams(deck) { $0.fxEnabled.toggle() }
            } label: {
                Text(params.fxEnabled ? "FX ON" : "FX OFF")
                    .font(.system(size: 12.5, weight: .black, design: .rounded))
                    .foregroundStyle(params.fxEnabled ? StudioPalette.ledRed : Color.white.opacity(0.88))
                    .frame(width: 76, height: 50)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledRed, isActive: params.fxEnabled, cornerRadius: 14)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.28), in: trayShape)
        .overlay {
            trayShape
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func fxSlotButton(idx: Int, mode: DeckFXMode) -> some View {
        let isSelected = params.fxMode == mode
        let slotLED: Color = params.fxEnabled ? StudioPalette.ledGreen : StudioPalette.ledBlue
        let labelColor: Color = isSelected ? .white : Color.white.opacity(0.76)

        return Button {
            if params.fxMode != mode {
                viewModel.selectFXSlot(deck: deck, slotIndex: idx)
            } else if !params.fxEnabled {
                viewModel.updateDeckParams(deck) { $0.fxEnabled = true }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isSelected ? slotLED : Color.white.opacity(0.75))
                Text(mode.shortName)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: slotLED, isActive: isSelected, cornerRadius: 11)
        .contextMenu {
            ForEach(DeckFXCategory.allCases, id: \.self) { category in
                Menu(category.rawValue) {
                    ForEach(DeckFXMode.allCases.filter { $0.category == category }, id: \.self) { fx in
                        Button {
                            viewModel.setFXSlot(index: idx, mode: fx)
                            viewModel.selectFXSlot(deck: deck, slotIndex: idx)
                        } label: {
                            Label(fx.rawValue, systemImage: fx.symbolName)
                        }
                    }
                }
            }
        }
        .help("\(mode.rawValue) (right-click to swap with any of 20 Studio FX)")
    }

    // MARK: - Helpers

    private func openLocalPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.loadLocalFile(deck: deck, url: url)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        if let fileProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            fileProvider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else if let str = item as? String { url = URL(string: str) }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in
                    if url.isFileURL {
                        viewModel.loadLocalFile(deck: deck, url: url)
                    } else {
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: url.absoluteString)
                    }
                }
            }
            return true
        }

        if let urlProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
            urlProvider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                let text: String?
                if let u = item as? URL {
                    text = u.absoluteString
                } else if let data = item as? Data {
                    text = URL(dataRepresentation: data, relativeTo: nil)?.absoluteString
                        ?? String(data: data, encoding: .utf8)
                } else if let str = item as? String {
                    text = str
                } else {
                    text = nil
                }
                guard let text else { return }
                Task { @MainActor in
                    if let url = URL(string: text), url.isFileURL {
                        viewModel.loadLocalFile(deck: deck, url: url)
                    } else {
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                    }
                }
            }
            return true
        }

        if let textProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }) {
            textProvider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let text: String?
                if let str = item as? String { text = str }
                else if let data = item as? Data { text = String(data: data, encoding: .utf8) }
                else { text = nil }
                guard let text else { return }
                Task { @MainActor in
                    _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                }
            }
            return true
        }

        return false
    }

    private func loadResolvedArtwork() async {
        guard let track = state.track else {
            resolvedArtworkNSImage = nil
            resolvedAtmosphereNSImage = nil
            return
        }

        if case .localFile(let path) = track.source {
            let url = URL(fileURLWithPath: path)
            let result: (Data?, CGImage?) = await Task.detached(priority: .utility) {
                let asset = AVURLAsset(url: url)
                guard let metadata = try? await asset.load(.commonMetadata) else { return (nil, nil) }
                for item in metadata where item.commonKey == .commonKeyArtwork {
                    if let data = try? await item.load(.dataValue) {
                        let blurred = Self.makePreblurredAtmosphereCGImage(from: data)
                        return (data, blurred)
                    }
                }
                return (nil, nil)
            }.value
            if !Task.isCancelled {
                resolvedArtworkNSImage = result.0.flatMap { NSImage(data: $0) }
                resolvedAtmosphereNSImage = result.1.map { NSImage(cgImage: $0, size: NSSize(width: 96, height: 96)) }
            }
            return
        }

        if let rawURL = track.artworkURL, !rawURL.isEmpty {
            let candidates = [Self.highResArtworkURL(from: rawURL), LibraryBridge.safeArtworkURL(rawURL).flatMap(URL.init(string:))]
                .compactMap { $0 }
                .filter { $0.scheme == "https" }
            for url in candidates {
                if Task.isCancelled { return }
                if let (data, response) = try? await URLSession.shared.data(from: url),
                   (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                   let img = NSImage(data: data) {
                    let blurredCG = await Task.detached(priority: .utility) {
                        Self.makePreblurredAtmosphereCGImage(from: data)
                    }.value
                    if !Task.isCancelled {
                        resolvedArtworkNSImage = img
                        resolvedAtmosphereNSImage = blurredCG.map { NSImage(cgImage: $0, size: NSSize(width: 96, height: 96)) }
                    }
                    return
                }
            }
        }

        if !Task.isCancelled {
            resolvedArtworkNSImage = nil
            resolvedAtmosphereNSImage = nil
        }
    }

    private nonisolated static func makePreblurredAtmosphereCGImage(from data: Data) -> CGImage? {
        guard let source = CIImage(data: data) else { return nil }
        let targetSide: CGFloat = 96.0
        let extent = source.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        let scale = max(targetSide / extent.width, targetSide / extent.height)
        let scaled = source
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let cropX = (scaled.extent.width - targetSide) * 0.5
        let cropY = (scaled.extent.height - targetSide) * 0.5
        let targetRect = CGRect(x: 0, y: 0, width: targetSide, height: targetSide)
        let cropped = scaled
            .cropped(to: CGRect(x: cropX, y: cropY, width: targetSide, height: targetSide))
            .transformed(by: CGAffineTransform(translationX: -cropX, y: -cropY))

        let saturated: CIImage
        if let colorFilter = CIFilter(name: "CIColorControls") {
            colorFilter.setValue(cropped, forKey: kCIInputImageKey)
            colorFilter.setValue(1.15, forKey: kCIInputSaturationKey)
            saturated = colorFilter.outputImage ?? cropped
        } else {
            saturated = cropped
        }

        let blurred: CIImage
        if let blurFilter = CIFilter(name: "CIGaussianBlur") {
            blurFilter.setValue(saturated.clampedToExtent(), forKey: kCIInputImageKey)
            blurFilter.setValue(9.0, forKey: kCIInputRadiusKey)
            blurred = (blurFilter.outputImage ?? saturated).cropped(to: targetRect)
        } else {
            blurred = saturated.cropped(to: targetRect)
        }

        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(blurred, from: targetRect)
    }

    /// The artwork URL to fetch, or nil. Only https URLs without credentials (`LibraryBridge.safeArtworkURL`)
    /// are ever fetched, so a crafted link can never make the deck send a plain-HTTP request (for example to
    /// a device on the local network).
    static func highResArtworkURL(from rawURL: String?) -> URL? {
        guard let urlString = LibraryBridge.safeArtworkURL(rawURL) else { return nil }
        if (urlString.contains("googleusercontent.com") || urlString.contains("yt3.ggpht.com")),
           let lastSlash = urlString.lastIndex(of: "/"),
           let eqIndex = urlString[lastSlash...].firstIndex(of: "=") {
            let suffix = urlString[urlString.index(after: eqIndex)...]
            if suffix.hasPrefix("w") || suffix.hasPrefix("s") {
                return URL(string: String(urlString[..<eqIndex]) + "=w544-h544-l90-rj")
            }
        }
        return URL(string: urlString)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

// MARK: - Gallery artwork & micro-equalizer subviews

@MainActor
private struct DeckArtworkView: View {
    let artworkImage: NSImage?
    let artworkURL: String?
    let size: CGFloat
    let cornerRadius: CGFloat
    let placeholderSize: CGFloat
    let accent: Color

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .overlay {
                if let artworkImage {
                    Image(nsImage: artworkImage)
                        .resizable()
                        .scaledToFill()
                } else if let highResURL = DeckView.highResArtworkURL(from: artworkURL) {
                    AsyncImage(url: highResURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.09), accent.opacity(0.10), Color.black.opacity(0.28)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: placeholderSize, weight: .light))
                .foregroundStyle(Color.white.opacity(0.48))
        }
    }
}

@MainActor
private struct MiniEqualizerBars: View {
    let isPlaying: Bool
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { idx in
                    let wave = 0.5 + 0.5 * sin(t * 7.5 + Double(idx) * 1.9)
                    let barHeight = isPlaying ? (4.0 + wave * 6.5) : 4.0
                    Capsule()
                        .fill(accent)
                        .frame(width: 2.5, height: barHeight)
                }
            }
            .frame(height: 11, alignment: .bottom)
        }
    }
}

// MARK: - Isolated 60Hz telemetry observers

@MainActor
private struct DeckProgressBarHost: View {
    let telemetry: TelemetryStore
    let deck: DeckID
    let fallbackTime: Double
    let fallbackDuration: Double
    let isPlaying: Bool
    let accent: Color
    /// The user's mix points (M7): thin IN / OUT ticks on the bar, static (they move only when edited).
    var songRange: SongRange? = nil
    /// Click or drag on the bar to jump to a point in the song (nil = display only).
    var onSeek: ((Double) -> Void)? = nil

    var body: some View {
        if isPlaying {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                progressRow
            }
        } else {
            progressRow
        }
    }

    @ViewBuilder
    private var progressRow: some View {
        let live = telemetry.playhead(for: deck)
        let currentTime = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : fallbackTime
        let duration = live.duration > 0 ? live.duration : fallbackDuration
        let progress = duration > 0 ? min(1, max(0, currentTime / duration)) : 0

        HStack(spacing: 8) {
            GeometryReader { barGeo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.88), accent.opacity(0.90)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, barGeo.size.width * progress))
                    if let mixIn = songRange?.mixInSeconds,
                       let f = DeckControlMath.fraction(ofSeconds: mixIn, duration: duration) {
                        mixTick(label: "IN", fraction: f, width: barGeo.size.width, labelOnRight: true)
                    }
                    if let mixOut = songRange?.mixOutSeconds,
                       let f = DeckControlMath.fraction(ofSeconds: mixOut, duration: duration) {
                        mixTick(label: "OUT", fraction: f, width: barGeo.size.width, labelOnRight: false)
                    }
                }
            }
            .frame(height: 4)
            .deckSeekable(duration: onSeek == nil ? 0 : duration, accent: accent) { onSeek?($0) }

            Text(duration > 0 ? DeckView.format(duration) : "--:--")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.48))
        }
    }

    /// A thin tick in the deck's accent colour with a tiny legend under the bar (IN reads to the right of
    /// its tick, OUT to the left, so the two never overlap when close together).
    private func mixTick(label: String, fraction: Double, width: CGFloat, labelOnRight: Bool) -> some View {
        let x = width * CGFloat(fraction)
        return ZStack {
            Capsule()
                .fill(accent)
                .frame(width: 1.75, height: 10)
                .shadow(color: accent.opacity(0.7), radius: 2)
                .position(x: x, y: 2)
            Text(label)
                .font(.system(size: 5.5, weight: .black, design: .rounded))
                .tracking(0.3)
                .foregroundStyle(accent)
                .fixedSize()
                .position(x: labelOnRight ? x + 6 : x - 8, y: 10.5)
        }
        .frame(width: width, height: 4)
        .allowsHitTesting(false)
    }
}

@MainActor
private struct AllStudioFXPopover: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @Binding var targetSlot: Int
    let fxAccent: Color
    let onDismiss: () -> Void

    private var slots: [DeckFXMode] {
        let raw = viewModel.settings.favoriteFXSlots
        return raw.count >= 4 ? Array(raw.prefix(4)) : DeckFXMode.defaultFavoriteSlots
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Studio FX Bank (20 Effects)", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                Spacer()
                Button("Done") { onDismiss() }
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .hardwarePill(tint: nil, interactive: true)
                    .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Text("Assign to:")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                ForEach(0..<4, id: \.self) { idx in
                    let active = targetSlot == idx
                    Button {
                        targetSlot = idx
                    } label: {
                        Text("Slot \(idx + 1) · \(slots[idx].shortName)")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(active ? Color.white : Color.white.opacity(0.70))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .hardwarePill(tint: active ? fxAccent.opacity(0.26) : nil, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(DeckFXCategory.allCases, id: \.self) { category in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(category.rawValue.uppercased())
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 122), spacing: 6)], spacing: 6) {
                                ForEach(DeckFXMode.allCases.filter { $0.category == category }, id: \.self) { fx in
                                    let isAssigned = slots[min(max(targetSlot, 0), 3)] == fx
                                    Button {
                                        viewModel.setFXSlot(index: targetSlot, mode: fx)
                                        viewModel.selectFXSlot(deck: deck, slotIndex: targetSlot)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: fx.symbolName)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(isAssigned ? fxAccent : Color.white.opacity(0.75))
                                            Text(fx.rawValue)
                                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 7)
                                        .hardwarePill(tint: isAssigned ? fxAccent.opacity(0.24) : nil, interactive: true)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .padding(14)
        .frame(width: 450)
        .hardwarePanel(tint: nil, cornerRadius: 20)
    }
}

@MainActor
private struct PrismXYPadTelemetryHost: View {
    let telemetry: TelemetryStore
    let deck: DeckID
    let accentColor: Color
    let secondaryColor: Color
    @Binding var filterValue: Float
    @Binding var fxWet: Float
    @Binding var fxEnabled: Bool
    let onLivePadChange: (Float, Float, Bool, Bool) -> Void

    var body: some View {
        let meter = telemetry.meter(for: deck)
        let energy = min(1, max(0, meter.lowEnergy * 0.5 + meter.midEnergy * 0.3 + meter.highEnergy * 0.2))
        PrismXYPadView(
            deck: deck,
            accentColor: accentColor,
            secondaryColor: secondaryColor,
            filterValue: $filterValue,
            fxWet: $fxWet,
            fxEnabled: $fxEnabled,
            audioEnergy: energy,
            onLivePadChange: onLivePadChange
        )
    }
}

// MARK: - Native 120Hz CALayer Pitch Slider (zero NSSliderCell modal tracking loop)

@MainActor
private struct HardwarePitchSlider: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double> = 0.85...1.15
    var defaultValue: Double = 1.0
    var accentColor: NSColor
    var onLiveChange: (Double, Bool) -> Void

    func makeNSView(context: Context) -> HardwarePitchSliderNSView {
        let view = HardwarePitchSliderNSView()
        view.configure(
            value: value,
            range: range,
            defaultValue: defaultValue,
            accentColor: accentColor,
            onLiveChange: onLiveChange
        )
        return view
    }

    func updateNSView(_ nsView: HardwarePitchSliderNSView, context: Context) {
        nsView.configure(
            value: value,
            range: range,
            defaultValue: defaultValue,
            accentColor: accentColor,
            onLiveChange: onLiveChange
        )
    }
}

@MainActor
private final class HardwarePitchSliderNSView: NSView {
    private let trackLayer = CALayer()
    private let centerTickLayer = CALayer()
    private let fillLayer = CALayer()
    private let thumbLayer = CAGradientLayer()
    private let thumbStripeLayer = CALayer()

    private var value: Double = 1.0
    private var range: ClosedRange<Double> = 0.85...1.15
    private var defaultValue: Double = 1.0
    private var accentColor: NSColor = .systemBlue
    private var onLiveChange: ((Double, Bool) -> Void)?

    private var isDragging: Bool = false
    private var lastSideOfCenter: Int = 0
    private var scrollEndTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        scrollEndTimer?.invalidate()
        scrollEndTimer = nil
    }

    override func layout() {
        super.layout()
        layoutSliderLayers()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
    }

    func configure(
        value: Double,
        range: ClosedRange<Double>,
        defaultValue: Double,
        accentColor: NSColor,
        onLiveChange: @escaping (Double, Bool) -> Void
    ) {
        self.range = range
        self.defaultValue = defaultValue
        self.accentColor = accentColor
        self.onLiveChange = onLiveChange
        if !isDragging {
            self.value = min(range.upperBound, max(range.lowerBound, value))
            self.lastSideOfCenter = sideOfCenter(for: self.value)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.backgroundColor = accentColor.withAlphaComponent(0.85).cgColor
        layoutSliderLayers()
        CATransaction.commit()
    }

    private func setupLayers() {
        guard let root = layer else { return }

        trackLayer.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
        trackLayer.borderWidth = 0.75
        trackLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        root.addSublayer(trackLayer)

        centerTickLayer.backgroundColor = NSColor.white.withAlphaComponent(0.45).cgColor
        root.addSublayer(centerTickLayer)

        fillLayer.backgroundColor = accentColor.withAlphaComponent(0.85).cgColor
        root.addSublayer(fillLayer)

        thumbLayer.colors = [
            NSColor(calibratedRed: 0.32, green: 0.34, blue: 0.40, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.20, alpha: 1.0).cgColor
        ]
        thumbLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        thumbLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        thumbLayer.cornerRadius = 4.0
        thumbLayer.borderWidth = 0.8
        thumbLayer.borderColor = NSColor.white.withAlphaComponent(0.42).cgColor
        thumbLayer.shadowColor = NSColor.black.cgColor
        thumbLayer.shadowOpacity = 0.55
        thumbLayer.shadowRadius = 3.0
        thumbLayer.shadowOffset = CGSize(width: 0, height: -1.5)
        root.addSublayer(thumbLayer)

        thumbStripeLayer.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.56, blue: 0.12, alpha: 1.0).cgColor
        thumbLayer.addSublayer(thumbStripeLayer)
    }

    private func layoutSliderLayers() {
        let w = max(24, bounds.width)
        let h = max(14, bounds.height)
        let thumbW: CGFloat = 14
        let thumbH: CGFloat = min(h - 2, 16)
        let trackH: CGFloat = 5
        let pad = thumbW * 0.5
        let usableW = max(1, w - thumbW)
        let cy = h * 0.5

        trackLayer.frame = CGRect(x: pad, y: cy - trackH * 0.5, width: usableW, height: trackH)
        trackLayer.cornerRadius = trackH * 0.5

        let span = max(0.0001, range.upperBound - range.lowerBound)
        let centerNorm = CGFloat((defaultValue - range.lowerBound) / span)
        let valNorm = CGFloat((value - range.lowerBound) / span)
        let centerX = pad + centerNorm * usableW
        let thumbX = pad + valNorm * usableW

        centerTickLayer.frame = CGRect(x: centerX - 0.75, y: cy - 6.5, width: 1.5, height: 13)

        let fillMinX = min(centerX, thumbX)
        let fillW = abs(thumbX - centerX)
        fillLayer.frame = CGRect(x: fillMinX, y: cy - 1.5, width: max(0, fillW), height: 3.0)
        fillLayer.cornerRadius = 1.5

        thumbLayer.bounds = CGRect(x: 0, y: 0, width: thumbW, height: thumbH)
        thumbLayer.position = CGPoint(x: thumbX, y: cy)
        thumbLayer.shadowPath = CGPath(roundedRect: thumbLayer.bounds, cornerWidth: 4, cornerHeight: 4, transform: nil)
        thumbStripeLayer.frame = CGRect(x: thumbW * 0.5 - 1.0, y: 3, width: 2.0, height: thumbH - 6)
        thumbStripeLayer.cornerRadius = 1.0
    }

    private func sideOfCenter(for v: Double) -> Int {
        if v < defaultValue - 0.002 { return -1 }
        if v > defaultValue + 0.002 { return 1 }
        return 0
    }

    private func applyValue(_ candidate: Double, isFinal: Bool) {
        var clamped = min(range.upperBound, max(range.lowerBound, candidate))
        // Subtle magnetic center snap within ±0.003 of 1.000×
        if abs(clamped - defaultValue) < 0.003 {
            clamped = defaultValue
        }
        let newSide = sideOfCenter(for: clamped)
        if newSide != lastSideOfCenter && (newSide == 0 || (lastSideOfCenter != 0 && newSide == -lastSideOfCenter)) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        lastSideOfCenter = newSide
        value = clamped

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSliderLayers()
        CATransaction.commit()

        onLiveChange?(clamped, isFinal)
    }

    private func valueFromPoint(_ point: NSPoint) -> Double {
        let thumbW: CGFloat = 14
        let pad = thumbW * 0.5
        let usableW = max(1, bounds.width - thumbW)
        let norm = min(1, max(0, Double((point.x - pad) / usableW)))
        return range.lowerBound + norm * (range.upperBound - range.lowerBound)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            applyValue(defaultValue, isFinal: true)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            return
        }
        isDragging = true
        window?.invalidateCursorRects(for: self)
        NSCursor.closedHand.set()
        let pt = convert(event.locationInWindow, from: nil)
        applyValue(valueFromPoint(pt), isFinal: false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        applyValue(valueFromPoint(pt), isFinal: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        window?.invalidateCursorRects(for: self)
        NSCursor.openHand.set()
        applyValue(value, isFinal: true)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            ? Double(event.scrollingDeltaX)
            : Double(event.scrollingDeltaY)
        guard abs(delta) > 0.0001 else { return }
        let step = (range.upperBound - range.lowerBound) * 0.0025
        applyValue(value + delta * step, isFinal: false)
        scrollEndTimer?.invalidate()
        scrollEndTimer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onLiveChange?(self.value, true)
            }
        }
    }
}

// MARK: - Learn Lyra anchors

private extension View {
    /// `.tutorialAnchor(_:)` for one of several identical views (e.g. only Deck A's): publishes nothing otherwise.
    func tutorialAnchorIf(_ condition: Bool, _ anchor: TutorialAnchor) -> some View {
        transformAnchorPreference(key: TutorialAnchorFramesKey.self, value: .bounds) { if condition { $0[anchor] = $1 } }
    }
}

// MARK: - Key compatibility LED (plain-language key badge)

extension StudioViewModel {
    /// The deck whose key the others are compared against: the one playing (the louder one mid-transition).
    var onAirDeckForKeys: DeckID? {
        let (gainA, gainB) = CrossfaderMath.gains(position: masterParams.crossfader, curve: masterParams.crossfaderCurve)
        let a = deckState(.a), b = deckState(.b)
        return HarmonicBadge.onAirDeck(
            playingA: a.isPlaying, playingB: b.isPlaying,
            gainA: gainA * a.params.channelFader, gainB: gainB * b.params.channelFader
        )
    }
}

/// A tiny console LED for a key verdict: green fits, amber energy lift, unlit dim lens for a key clash,
/// hollow ring when unknown or not compared. Only the LED emits; the badge face stays matte.
struct HarmonicKeyLED: View {
    /// Nil = not compared (on-air deck / nothing playing).
    let verdict: HarmonicBadge?
    var size: CGFloat = 6

    var body: some View {
        Group {
            switch verdict {
            case .match: HardwareLED(color: StudioPalette.ledGreen, isOn: true, width: size, height: size)
            case .boost: HardwareLED(color: StudioPalette.ledAmber, isOn: true, width: size, height: size)
            case .clash: HardwareLED(color: Color.white, isOn: false, width: size, height: size)
            case .unknown, .none:
                Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
            }
        }
        // The LED's bloom overflows its lens; pin the layout size so the badge keeps its width.
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
