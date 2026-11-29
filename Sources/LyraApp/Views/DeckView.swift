import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import QuartzCore
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U3 (wave 2). See docs/plans/overhaul-ownership.md.
// FROZEN (called by MainConsoleView, U5): `DeckView(deck:viewModel:)`.

/// Proportional hardware-style DJ deck card with a 206pt
/// out-of-process WindowServer platter, gallery-grade Now Playing showcase,
/// 3D hardware buttons, and a switchable FX / XY Touch Pad lower strip.
@MainActor
public struct DeckView: View {
    public let deck: DeckID
    @ObservedObject public var viewModel: StudioViewModel

    @State private var isDropTargeted: Bool = false
    @State private var resolvedArtworkNSImage: NSImage? = nil
    @State private var resolvedAtmosphereNSImage: NSImage? = nil
    @State private var showEffectMenu: Bool = false
    @State private var effectMenuTab: DeckEffectMenu.Tab = .effects
    @State private var deckWidth: CGFloat = 640
    /// Bumped when the pad mode is switched, so the header switch and the pads redraw even where the model does not publish.
    @State private var padModeRefresh: Int = 0

    /// Narrow decks (small windows) switch to a compact layout so nothing overlaps.
    private var isCompact: Bool { deckWidth < 560 }
    private var platterSize: CGFloat { isCompact ? 160 : 206 }

    public init(deck: DeckID, viewModel: StudioViewModel) {
        self.deck = deck
        self.viewModel = viewModel
    }

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var params: DeckChannelParams { state.params }
    private var theme: StudioColorTheme { viewModel.colorTheme }
    private var accent: Color { theme.accent(for: deck) }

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
        VStack(alignment: .leading, spacing: isCompact ? 12 : 14) {
            header
            platterRow
            tempoRow
            progressRow
            transport
            effectsRow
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
        .onDrop(of: DeckDrop.types, isTargeted: $isDropTargeted) { providers in
            DeckDrop.handle(providers, on: deck, viewModel: viewModel)
        }
        .task(id: artworkTaskID) {
            await loadResolvedArtwork()
        }
        // Learn Lyra's "XY pad" lesson asks for the pad: it lives in the effect menu now.
        .onChange(of: viewModel.tutorialXYPadDecks.contains(deck)) { _, showPad in
            effectMenuTab = showPad ? .xyPad : .effects
            showEffectMenu = showPad
        }
    }

    /// Records that this deck was the last one touched (the moves row aims at it) without publishing on every tick
    /// of a drag.
    private func touch(_ kind: DeckTouchKind) {
        if viewModel.movesTarget.lastTouched != deck || viewModel.movesTarget.explicit != nil {
            viewModel.noteDeckTouched(deck, kind: kind)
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

    // MARK: - Header (deck name, on-air, source)

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .opacity(isLiveOnAir ? 1.0 : 0.78)
                Text(deck.displayName.uppercased())
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .hardwarePill(tint: nil, interactive: false)

            if isLiveOnAir {
                Text("ON AIR")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(accent)
                    .accessibilityLabel("On air")
            }

            Spacer(minLength: 4)

            // Cues | Sounds: what the four pads under the platter do (in the header's free space, 24 pt keys).
            DeckPadModeSwitch(deck: deck, viewModel: viewModel, refresh: $padModeRefresh)

            sourceLabel
        }
        .frame(height: 30)
    }

    /// The deck's source, as plain text on the right of the header.
    @ViewBuilder
    private var sourceLabel: some View {
        switch state.track?.source {
        case .youtubeMusic:
            sourceText(StreamingService.youtubeMusic.displayName)
        case .stream(let service, _, _):
            sourceText(service.displayName)
        case .localFile:
            sourceText("Local Audio")
        default:
            sourceText("Ready", dim: true)
        }
    }

    private func sourceText(_ text: String, dim: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.white.opacity(dim ? 0.42 : 0.62))
            .lineLimit(1)
    }

    // MARK: - 206pt Platter Disk + Now Playing Glass Showcase

    private var platterRow: some View {
        HStack(alignment: .center, spacing: isCompact ? 14 : 16) {
            machinedGlassPlatter

            nowPlayingShowcase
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
        // A silent pre-scan shows its progress in the chip (amber LED); the deck itself stays cued.
        let scanText = state.isPlaying ? nil : viewModel.preScanStatusText(deck)
        let statusCaption = scanText ?? (state.isPlaying ? "NOW PLAYING" : (hasTrack ? "CUED" : "READY TO MIX"))
        let statusLED = scanText != nil ? StudioPalette.ledAmber : StudioPalette.ledGreen
        let statusLit = state.isPlaying || scanText != nil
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
                        .fill(statusLit ? statusLED : Color.white.opacity(0.38))
                        .frame(width: 5.5, height: 5.5)

                    Text(statusCaption)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(1.0)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .ledLegend(statusLED, isOn: statusLit, offColor: Color.white.opacity(0.55))
                        .accessibilityLabel(scanText.map { "Scanning silently, \($0.dropFirst(9))" } ?? statusCaption)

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

    /// The key badge and the analysed tempo under the artist: "● 8A fits" and "124.0 BPM". The light and the word
    /// show how the idle deck's key sits against the playing song; the on-air deck stays neutral. Cached state only,
    /// never triggers analysis.
    @ViewBuilder
    private var analysisBadges: some View {
        if analysis?.key != nil || analysis?.grid != nil {
            HStack(spacing: 5) {
                if let key = analysis?.key {
                    let sure = key.confidence >= HarmonicBadge.minimumKeyConfidence
                    let verdict = viewModel.deckKeyVerdict(deck)
                    HStack(spacing: 5) {
                        HarmonicKeyLED(verdict: verdict)
                        Text(DeckKeyFitWord.badgeText(camelot: key.camelot, verdict: verdict))
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(sure ? 0.92 : 0.6))
                            .fixedSize()
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .hardwarePill(tint: nil, interactive: false)
                    .help(verdict.map { "\($0.text) (key \(key.camelot), \(key.displayName))" }
                          ?? "Key \(key.camelot) (\(key.displayName))" + (sure ? "" : " · low confidence"))
                }
                if let grid = analysis?.grid {
                    let sure = grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch
                    Text(isCompact ? String(format: "%.1f", grid.bpm) : String(format: "%.1f BPM", grid.bpm))
                        .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(sure ? 0.92 : 0.6))
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .hardwarePill(tint: nil, interactive: false)
                        .help(String(format: "Analyzed tempo %.1f BPM (grid confidence %.0f%%)", grid.bpm, grid.confidence * 100))
                }
            }
            .lineLimit(1)
        }
    }

    // MARK: - Tempo row (BPM, SYNC, fader, rate) and the seekable progress bar

    /// One row: the BPM readout (click: tempo popover; long-press: ÷2 / ×2), SYNC, the tempo fader with its slot
    /// ticks, and the rate. TAP tempo lives in the tempo popover; the platter drag nudges.
    private var tempoRow: some View {
        HStack(alignment: .center, spacing: isCompact ? 8 : 12) {
            DeckBPMControl(deck: deck, viewModel: viewModel, isCompact: isCompact)
                .fixedSize()

            Button {
                viewModel.syncTempo(deck)
                touch(.tempo)
            } label: {
                Text("SYNC")
                    .font(.system(size: isCompact ? 10 : 10.5, weight: .black, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .offset(y: -1.5)
                    .frame(width: isCompact ? 44 : 52, height: 32)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardwareKeycap(led: StudioPalette.ledBlue, pose: .rest, metrics: .small)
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

            // The native CALayer tempo fader (no NSSliderCell tracking loop) with its slot tick scale above it.
            ZStack(alignment: .bottom) {
                SlotTickScale(orientation: .horizontal, majorEvery: 5, count: 11, sides: .start, endInset: 7)
                    .frame(height: 30)
                HardwarePitchSlider(
                    value: state.playbackRate,
                    range: 0.85...1.15,
                    defaultValue: 1.0,
                    accentColor: NSColor(accent)
                ) { newRate, isFinal in
                    viewModel.setPlaybackRateLive(deck, rate: newRate, isFinal: isFinal)
                    if isFinal { touch(.tempo) }
                }
                .frame(height: 18)
            }
            .frame(minWidth: 44, maxWidth: .infinity)
            .frame(height: 30)
            .help("Tempo (double-click resets to 1.000×)")
            .tutorialAnchor(.deckPitch(deck))

            Text(String(format: "%.3f×", state.playbackRate))
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(abs(state.playbackRate - 1.0) > 0.002 ? accent : Color.white.opacity(0.88))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 52, alignment: .trailing)
                .onTapGesture(count: 2) { viewModel.setPlaybackRateLive(deck, rate: 1.0, isFinal: true) }
                .help("Double-click to reset tempo to 1.000×")
        }
        .frame(height: 36)
    }

    /// The progress bar reads TelemetryStore directly (no DeckView re-render). Click or drag to seek; right-click for
    /// the mix points menu (the MIX flag moved here).
    private var progressRow: some View {
        DeckProgressBarHost(
            telemetry: viewModel.telemetry,
            deck: deck,
            fallbackTime: state.currentTime,
            fallbackDuration: state.duration,
            isPlaying: state.isPlaying,
            accent: accent,
            songRange: state.songRange,
            onSeek: { [weak viewModel] seconds in
                viewModel?.seek(deck, to: seconds)
                viewModel?.noteDeckTouched(deck, kind: .transport)
            }
        )
        .frame(height: 14)
        .contentShape(Rectangle())
        .contextMenu { mixPointItems }
        .tutorialAnchor(.deckMixPoints(deck))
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
                touch(.transport)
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
            Button {
                viewModel.togglePlayPause(deck)
                touch(.transport)
            } label: {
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
                let showsSounds = viewModel.padMode(deck) == .sounds
                let _ = padModeRefresh
                ForEach(0..<4, id: \.self) { slot in
                    if showsSounds {
                        DeckSoundPad(deck: deck, index: slot, sound: viewModel.padSound(deck, index: slot),
                                     viewModel: viewModel, onOpenSounds: openSoundsPane)
                    } else {
                        hotCuePad(slot)
                    }
                }
            }
            .tutorialAnchor(.deckHotCues(deck))
        }
    }

    /// An empty sound pad was clicked: the crate opens on its Sounds pane (docked where it fits, else Browse).
    private func openSoundsPane() {
        viewModel.showCrateList(.sounds, canDock: viewModel.crateShell.dockFits)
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

        return Button {
            viewModel.triggerHotCue(deck, slot: slot)
            touch(.hotCue)
        } label: {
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

    // MARK: - Effects row: the effect key and WET

    /// One row. The effect key switches the effect on and off; its chevron opens the effect menu (beat length, the 4
    /// slots, all 20 effects, the XY pad). WET sets how much of it you hear.
    private var effectsRow: some View {
        let trayShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return HStack(spacing: isCompact ? 8 : 12) {
            DeckEffectKey(
                deck: deck,
                viewModel: viewModel,
                isMenuOpen: $showEffectMenu,
                isCompact: isCompact,
                menuTab: $effectMenuTab
            )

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
                size: 44,
                onLiveValueChange: { newValue, isFinal in
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.fxWet = newValue }
                    if isFinal { touch(.effect) }
                }
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.28), in: trayShape)
        .overlay {
            trayShape
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .tutorialAnchor(.deckFX(deck))
        // The XY pad has no deck of its own in the anchor list: Deck A's effects row stands for it (the pad is in
        // the effect menu).
        .tutorialAnchorIf(deck == .a, .xyPad)
    }

    // MARK: - Helpers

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
            .deckSeekable(duration: onSeek == nil ? 0 : duration, accent: accent, extraHelp: "Right-click for mix points") { onSeek?($0) }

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
