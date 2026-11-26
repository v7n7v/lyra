import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import GlassDeckCore
import GlassDeckDSP

/// Monumental, proportional macOS 27 Liquid Glass DJ deck card with a 186pt
/// machined glass platter, gallery-grade Now Playing showcase, big tactile
/// buttons, and a switchable FX / XY Touch Pad lower strip.
@MainActor
public struct DeckView: View {
    public let deck: DeckID
    @ObservedObject public var viewModel: StudioViewModel

    @State private var lowerMode: LowerStripMode = .fxRack
    @State private var isDropTargeted: Bool = false
    @State private var resolvedArtworkNSImage: NSImage? = nil
    @State private var showAllFXPopover: Bool = false
    @State private var popoverTargetSlot: Int = 0
    @State private var pitchBendDirection: Int = 0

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
        .padding(20)
        .background(deckWholeCardArtworkAtmosphere)
        .liquidGlassCard(tint: nil, cornerRadius: 26)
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
                if let art = resolvedArtworkNSImage {
                    Image(nsImage: art)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(1.30)
                        .blur(radius: 44)
                        .saturation(1.15)
                        .opacity(state.isPlaying ? 0.22 : 0.15)
                }
            }
            .overlay {
                LinearGradient(
                    colors: [Color.black.opacity(0.32), Color.black.opacity(0.42)],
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
            .animation(.easeInOut(duration: 0.65), value: state.track?.id)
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
                .liquidGlassPill(tint: accent.opacity(0.24), interactive: false)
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
            .liquidGlassPill(tint: nil, interactive: false)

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
                .liquidGlassPill(tint: nil, interactive: false)
            }

            Spacer(minLength: 4)

            Button { openLocalPanel() } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .help("Load Local Audio File")

            Button { viewModel.toggleAgentWindow(deck) } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .help("Show/Hide YT Agent Window")
        }
        .buttonStyle(.plain)
        .frame(height: 38)
    }

    @ViewBuilder
    private var sourcePill: some View {
        switch state.track?.source {
        case .youtubeMusic:
            HStack(spacing: 5) {
                Circle()
                    .fill(GlassPalette.emerald)
                    .frame(width: 6, height: 6)
                Text("YouTube Music")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .liquidGlassPill(tint: nil, interactive: false)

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
            .liquidGlassPill(tint: nil, interactive: false)

        default:
            Text("Ready")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .liquidGlassPill(tint: nil, interactive: false)
        }
    }

    // MARK: - 206pt Platter Disk + Now Playing Glass Showcase

    private var platterRow: some View {
        HStack(alignment: .center, spacing: 16) {
            machinedGlassPlatter

            VStack(alignment: .leading, spacing: 10) {
                nowPlayingShowcase
                    .frame(maxWidth: .infinity)
                    .frame(height: 132)

                bpmAndTempoStrip
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 206)
        }
    }

    private var nowPlayingShowcase: some View {
        let hasTrack = state.track != nil && state.track?.title.isEmpty == false
        let titleText = hasTrack ? (state.track?.title ?? "Untitled Track") : "No Track Loaded"
        let artistText = state.track?.artist.isEmpty == false
            ? (state.track?.artist ?? "")
            : (hasTrack ? "Unknown Artist" : "Drop audio or drag from YouTube Music")
        let statusCaption = state.isPlaying ? "NOW PLAYING" : (hasTrack ? "CUED" : "READY TO MIX")
        let artShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return HStack(alignment: .center, spacing: 14) {
            DeckArtworkView(
                artworkImage: resolvedArtworkNSImage,
                artworkURL: state.track?.artworkURL,
                size: 118,
                cornerRadius: 16,
                placeholderSize: 36,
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

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.isPlaying ? accent : Color.white.opacity(0.38))
                        .frame(width: 5.5, height: 5.5)

                    Text(statusCaption)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(1.0)
                        .foregroundStyle(state.isPlaying ? Color.white.opacity(0.92) : Color.white.opacity(0.55))

                    if state.isPlaying {
                        MiniEqualizerBars(isPlaying: true, accent: accent)
                    }

                    Spacer(minLength: 0)
                }

                Text(titleText)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .tracking(-0.35)
                    .foregroundStyle(hasTrack ? Color.white : Color.white.opacity(0.68))
                    .lineLimit(2)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)

                Text(artistText)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let album = state.track?.album, !album.isEmpty {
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

    private var bpmAndTempoStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Row 1: Tightly grouped BPM + TAP + SYNC + momentary Pitch-Bend nudge buttons
            HStack(alignment: .center, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(state.displayBPM > 0 ? String(format: "%.1f", state.displayBPM) : "—")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("BPM")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(height: 30)
                .liquidGlassPill(tint: nil, interactive: false)

                Button { viewModel.tapBPM(deck) } label: {
                    Text("TAP")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 30)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: GlassPalette.ledAmber, isActive: false, cornerRadius: 9)
                .help("Tap BPM")

                Button { viewModel.syncTempo(deck) } label: {
                    Text("SYNC")
                        .font(.system(size: 10.5, weight: .black, design: .rounded))
                        .foregroundStyle(GlassPalette.ledBlue)
                        .frame(width: 46, height: 30)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: GlassPalette.ledBlue, isActive: true, cornerRadius: 9)
                .help("Match tempo to opposite deck")

                pitchBendButton(symbol: "chevron.left", direction: -1, deltaRate: -0.025, helpText: "Hold to pitch-bend slower")
                pitchBendButton(symbol: "chevron.right", direction: 1, deltaRate: 0.025, helpText: "Hold to pitch-bend faster")

                Spacer(minLength: 0)
            }
            .frame(height: 30)

            // Row 2: Full-width Tempo slider + non-truncating 1.000× readout
            HStack(alignment: .center, spacing: 8) {
                Slider(
                    value: Binding(
                        get: { state.playbackRate },
                        set: { viewModel.setPlaybackRate(deck, rate: $0) }
                    ),
                    in: 0.85...1.15,
                    step: 0.001
                )
                .controlSize(.small)
                .tint(accent)
                .frame(minWidth: 36, maxWidth: .infinity)
                .onTapGesture(count: 2) { viewModel.setPlaybackRate(deck, rate: 1.0) }
                .help("Tempo (double-click resets to 1.000×)")

                Text(String(format: "%.3f×", state.playbackRate))
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(abs(state.playbackRate - 1.0) > 0.002 ? accent : Color.white.opacity(0.88))
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 50, alignment: .trailing)
                    .onTapGesture(count: 2) { viewModel.setPlaybackRate(deck, rate: 1.0) }
                    .help("Double-click to reset tempo to 1.000×")
            }
            .frame(height: 16)

            // Row 3: Isolated progress bar reading TelemetryStore directly (0 DeckView re-renders)
            DeckProgressBarHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                fallbackTime: state.currentTime,
                fallbackDuration: state.duration,
                isPlaying: state.isPlaying,
                accent: accent
            )
            .frame(height: 10)
        }
    }

    private func pitchBendButton(symbol: String, direction: Int, deltaRate: Double, helpText: String) -> some View {
        let isHeld = pitchBendDirection == direction
        return Image(systemName: symbol)
            .font(.system(size: 10.5, weight: .black))
            .foregroundStyle(isHeld ? GlassPalette.ledAmber : Color.white.opacity(0.86))
            .frame(width: 26, height: 30)
            .hardware3DKeycap(ledColor: GlassPalette.ledAmber, isActive: isHeld, cornerRadius: 8)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if pitchBendDirection != direction {
                            pitchBendDirection = direction
                            viewModel.setPitchBend(deck, deltaRate: deltaRate)
                        }
                    }
                    .onEnded { _ in
                        if pitchBendDirection == direction {
                            pitchBendDirection = 0
                            viewModel.setPitchBend(deck, deltaRate: 0)
                        }
                    }
            )
            .help(helpText)
    }

    private var machinedGlassPlatter: some View {
        let platterSize: CGFloat = 206
        let platterAccent = accent

        return ZStack {
            // 1. Subtle architectural outer glass bezel & audio-reactive ring (isolated telemetry observer)
            PlatterBezelTelemetryHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                platterSize: platterSize,
                isPlaying: state.isPlaying,
                accent: platterAccent
            )

            // 2. Hardware-VSync 120Hz ProMotion GPU CALayer turntable disk + internal CATextLayer HUD
            //    (ZERO SwiftUI .glassEffect backdrop blur overlay over the spinning platter!)
            SmoothPlatterView(
                deck: deck,
                telemetry: viewModel.telemetry,
                fallbackCurrentTime: state.currentTime,
                fallbackDuration: state.duration,
                artworkImage: resolvedArtworkNSImage,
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
        }
        .frame(width: platterSize, height: platterSize)
        .help("Drag platter to scrub or nudge playback")
    }

    fileprivate nonisolated static func drawArchitecturalBezel(
        context: inout GraphicsContext,
        size: CGSize,
        energy: Double,
        isPlaying: Bool,
        accent: Color
    ) {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let tickInner: CGFloat = 95.5
        let tickOuter: CGFloat = 100.0
        let tickCount = 48

        for idx in 0..<tickCount {
            let theta = (Double(idx) / Double(tickCount)) * 2.0 * .pi - .pi * 0.5
            let isMajor = idx % 4 == 0
            let r0 = isMajor ? tickInner - 1.5 : tickInner
            let cosT = CGFloat(cos(theta))
            let sinT = CGFloat(sin(theta))
            var tick = Path()
            tick.move(to: CGPoint(x: cx + cosT * r0, y: cy + sinT * r0))
            tick.addLine(to: CGPoint(x: cx + cosT * tickOuter, y: cy + sinT * tickOuter))
            context.stroke(
                tick,
                with: .color(Color.white.opacity(isMajor ? 0.24 : 0.10)),
                lineWidth: isMajor ? 1.0 : 0.6
            )
        }

        // Subtle audio-reactive outer studio ring
        let ringRadius = CGFloat(99.5 + (isPlaying ? energy * 2.0 : 0))
        let ringRect = CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
        context.stroke(
            Path(ellipseIn: ringRect),
            with: .color(accent.opacity(isPlaying ? 0.22 + energy * 0.35 : 0.10)),
            lineWidth: isPlaying ? 1.4 : 0.8
        )
    }

    // MARK: - Big 3D Hardware Transport + 4 RGB LED Hot Cue Pads (58pt tall)

    private var transport: some View {
        HStack(spacing: 10) {
            Button { viewModel.togglePlayPause(deck) } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(state.isPlaying ? GlassPalette.ledGreen : Color.white.opacity(0.92))
                    .frame(width: 68, height: 58)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: GlassPalette.ledGreen, isActive: state.isPlaying, cornerRadius: 14)
            .help(state.isPlaying ? "Pause" : "Play")

            Button { viewModel.cueReturn(deck) } label: {
                Text("CUE")
                    .font(.system(size: 13.5, weight: .black, design: .rounded))
                    .foregroundStyle(state.hotCues[0] != nil ? GlassPalette.ledAmber : Color.white.opacity(0.88))
                    .frame(width: 62, height: 58)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: GlassPalette.ledAmber, isActive: state.hotCues[0] != nil, cornerRadius: 14)
            .help("Return to Cue Point")

            ForEach(0..<4, id: \.self) { slot in
                hotCuePad(slot)
            }
        }
    }

    private func hotCuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let isAssigned = cue != nil
        let ledPalette: [Color] = [
            GlassPalette.ledBlue,
            GlassPalette.ledGreen,
            GlassPalette.ledAmber,
            GlassPalette.ledRed
        ]
        let padLED = ledPalette[slot % ledPalette.count]
        let timeLabel = cue.map { Self.format($0.positionSeconds) } ?? "--:--"
        let numberColor: Color = isAssigned ? padLED : .white.opacity(0.75)
        let timeColor: Color = isAssigned ? .white.opacity(0.90) : .white.opacity(0.45)
        let helpText = isAssigned ? "Jump to Hot Cue \(slot + 1) (right-click to clear)" : "Set Hot Cue \(slot + 1)"

        return Button { viewModel.triggerHotCue(deck, slot: slot) } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(padLED.opacity(isAssigned ? 1.0 : 0.40))
                        .frame(width: 6, height: 6)
                    Text("\(slot + 1)")
                        .font(.system(size: 15, weight: .black, design: .rounded))
                        .foregroundStyle(numberColor)
                }
                Text(timeLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(timeColor)
            }
            .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: padLED, isActive: isAssigned, cornerRadius: 12)
        .contextMenu {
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
                case .xyPrismPad:
                    PrismXYPadTelemetryHost(
                        telemetry: viewModel.telemetry,
                        deck: deck,
                        accentColor: accent,
                        secondaryColor: secondary,
                        filterValue: Binding(
                            get: { params.filter },
                            set: { newVal in viewModel.updateDeckParams(deck) { $0.filter = newVal } }
                        ),
                        fxWet: Binding(
                            get: { params.fxWet },
                            set: { newVal in viewModel.updateDeckParams(deck) { $0.fxWet = newVal } }
                        ),
                        fxEnabled: Binding(
                            get: { params.fxEnabled },
                            set: { newVal in viewModel.updateDeckParams(deck) { $0.fxEnabled = newVal } }
                        )
                    )
                }
            }
            .frame(height: 112)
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
                            .hardware3DKeycap(ledColor: GlassPalette.ledBlue, isActive: isSelected, cornerRadius: 9)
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
                    .hardware3DKeycap(ledColor: GlassPalette.ledBlue, isActive: showAllFXPopover, cornerRadius: 10)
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

            GlassKnob(
                title: "WET",
                value: Binding(
                    get: { params.fxWet },
                    set: { newValue in viewModel.updateDeckParams(deck) { $0.fxWet = newValue } }
                ),
                range: 0...1,
                defaultValue: 0.35,
                isBipolar: false,
                accentColor: GlassPalette.ledBlue,
                size: 52
            )

            Button {
                viewModel.updateDeckParams(deck) { $0.fxEnabled.toggle() }
            } label: {
                Text(params.fxEnabled ? "FX ON" : "FX OFF")
                    .font(.system(size: 12.5, weight: .black, design: .rounded))
                    .foregroundStyle(params.fxEnabled ? GlassPalette.ledRed : Color.white.opacity(0.88))
                    .frame(width: 76, height: 50)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: GlassPalette.ledRed, isActive: params.fxEnabled, cornerRadius: 14)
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
        let slotLED: Color = params.fxEnabled ? GlassPalette.ledGreen : GlassPalette.ledBlue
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
            return
        }

        if case .localFile(let path) = track.source {
            let url = URL(fileURLWithPath: path)
            let artworkData: Data? = await Task.detached(priority: .utility) {
                let asset = AVURLAsset(url: url)
                guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
                for item in metadata where item.commonKey == .commonKeyArtwork {
                    if let data = try? await item.load(.dataValue) {
                        return data
                    }
                }
                return nil
            }.value
            if !Task.isCancelled {
                resolvedArtworkNSImage = artworkData.flatMap { NSImage(data: $0) }
            }
            return
        }

        if let rawURL = track.artworkURL, !rawURL.isEmpty {
            let candidates = [Self.highResArtworkURL(from: rawURL), URL(string: rawURL)].compactMap { $0 }
            for url in candidates {
                if Task.isCancelled { return }
                if let (data, response) = try? await URLSession.shared.data(from: url),
                   (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                   let img = NSImage(data: data) {
                    if !Task.isCancelled {
                        resolvedArtworkNSImage = img
                    }
                    return
                }
            }
        }

        if !Task.isCancelled {
            resolvedArtworkNSImage = nil
        }
    }

    static func highResArtworkURL(from urlString: String?) -> URL? {
        guard let urlString, !urlString.isEmpty else { return nil }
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
                }
            }
            .frame(height: 4)

            Text(duration > 0 ? DeckView.format(duration) : "--:--")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.48))
        }
    }
}

@MainActor
private struct PlatterBezelTelemetryHost: View {
    @ObservedObject var telemetry: TelemetryStore
    let deck: DeckID
    let platterSize: CGFloat
    let isPlaying: Bool
    let accent: Color

    var body: some View {
        let meter = deck == .a ? telemetry.meterA : telemetry.meterB
        let energy = Double(min(1, max(0, meter.lowEnergy * 0.5 + meter.midEnergy * 0.3 + meter.highEnergy * 0.2)))
        Canvas { canvasCtx, canvasSize in
            DeckView.drawArchitecturalBezel(
                context: &canvasCtx,
                size: canvasSize,
                energy: energy,
                isPlaying: isPlaying,
                accent: accent
            )
        }
        .frame(width: platterSize, height: platterSize)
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
                    .liquidGlassPill(tint: nil, interactive: true)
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
                            .liquidGlassPill(tint: active ? fxAccent.opacity(0.26) : nil, interactive: true)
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
                                        .liquidGlassPill(tint: isAssigned ? fxAccent.opacity(0.24) : nil, interactive: true)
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
        .liquidGlassCard(tint: nil, cornerRadius: 20)
    }
}

@MainActor
private struct PrismXYPadTelemetryHost: View {
    @ObservedObject var telemetry: TelemetryStore
    let deck: DeckID
    let accentColor: Color
    let secondaryColor: Color
    @Binding var filterValue: Float
    @Binding var fxWet: Float
    @Binding var fxEnabled: Bool

    var body: some View {
        let meter = deck == .a ? telemetry.meterA : telemetry.meterB
        let energy = min(1, max(0, meter.lowEnergy * 0.5 + meter.midEnergy * 0.3 + meter.highEnergy * 0.2))
        PrismXYPadView(
            deck: deck,
            accentColor: accentColor,
            secondaryColor: secondaryColor,
            filterValue: $filterValue,
            fxWet: $fxWet,
            fxEnabled: $fxEnabled,
            audioEnergy: energy
        )
    }
}
