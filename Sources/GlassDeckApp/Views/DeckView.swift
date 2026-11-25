import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GlassDeckCore
import GlassDeckDSP

/// Sleek, vertically compact Liquid Glass DJ deck card with Holographic Aurora
/// Spectrum Platter and switchable FX Rack / XY Prism Pad.
@MainActor
public struct DeckView: View {
    public let deck: DeckID
    @ObservedObject public var viewModel: StudioViewModel

    @State private var lowerMode: LowerStripMode = .fxRack
    @State private var isScrubbing: Bool = false
    @State private var scrubAngleOffset: Double = 0
    @State private var lastDragAngle: Double? = nil
    @State private var lastTranslationWidth: CGFloat = 0
    @State private var scrubTargetTime: Double = 0

    private enum LowerStripMode: String, CaseIterable, Identifiable {
        case fxRack = "FX RACK"
        case xyPrismPad = "XY PRISM PAD"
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

    private var combinedAudioEnergy: Float {
        let raw = state.meter.lowEnergy * 0.5 + state.meter.midEnergy * 0.3 + state.meter.highEnergy * 0.2
        return min(1, max(0, raw))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            platterRow
            transport
            lowerCreativeSection
        }
        .padding(11)
        .liquidGlassCard(
            tint: accent.opacity(isLiveOnAir ? 0.52 : (state.isPlaying ? 0.34 : 0.22)),
            cornerRadius: 22,
            glowIntensity: isLiveOnAir ? 0.72 : (state.isPlaying ? 0.44 : 0.22)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            accent.opacity(isLiveOnAir ? 0.78 : 0.38),
                            secondary.opacity(isLiveOnAir ? 0.50 : 0.18),
                            .white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isLiveOnAir ? 1.25 : 0.85
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: accent.opacity(isLiveOnAir ? 0.34 : (state.isPlaying ? 0.16 : 0.06)),
            radius: isLiveOnAir ? 18 : 8,
            y: 4
        )
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Header (~48pt)

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    if isLiveOnAir {
                        Circle()
                            .fill(.white)
                            .frame(width: 5, height: 5)
                            .shadow(color: accent, radius: 4)
                    }
                    Text(deck.displayName)
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    LinearGradient(
                        colors: [accent.opacity(0.85), secondary.opacity(0.75)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: Capsule()
                )
                .shadow(color: accent.opacity(isLiveOnAir ? 0.65 : 0.25), radius: 6)

                sourcePill

                if isLiveOnAir {
                    Text("ON AIR")
                        .font(.system(size: 8.5, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .liquidGlassPill(tint: accent.opacity(0.45), interactive: false)
                }

                Spacer()

                Button { openLocalPanel() } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(5)
                        .liquidGlassPill(tint: accent.opacity(0.18), interactive: true)
                }
                .help("Load Local Audio File")

                Button { viewModel.toggleAgentWindow(deck) } label: {
                    Image(systemName: "safari")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(secondary)
                        .padding(5)
                        .liquidGlassPill(tint: secondary.opacity(0.18), interactive: true)
                }
                .help("Show/Hide YT Agent Window")
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                Text(state.track?.title.isEmpty == false ? (state.track?.title ?? "") : "No Track Loaded")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(state.track?.artist.isEmpty == false ? (state.track?.artist ?? "") : "Drop audio file or load from YouTube Music")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    @ViewBuilder
    private var sourcePill: some View {
        switch state.track?.source {
        case .youtubeMusic:
            HStack(spacing: 4) {
                Circle()
                    .fill(GlassPalette.emerald)
                    .frame(width: 5.5, height: 5.5)
                    .shadow(color: GlassPalette.emerald, radius: 4)
                Text("YT LIVE")
                    .font(.system(size: 8.5, weight: .black))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .liquidGlassPill(tint: GlassPalette.emerald.opacity(0.28), interactive: false)
        case .localFile:
            Text("LOCAL HI-RES")
                .font(.system(size: 8.5, weight: .black))
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .liquidGlassPill(tint: secondary.opacity(0.32), interactive: false)
        default:
            Text("EMPTY")
                .font(.system(size: 8.5, weight: .black))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .liquidGlassPill(tint: .white.opacity(0.08), interactive: false)
        }
    }

    // MARK: - Holographic Aurora Spectrum Platter + Tempo (~106pt)

    private var platterRow: some View {
        HStack(spacing: 12) {
            holographicPlatter

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(state.displayBPM > 0 ? String(format: "%.1f BPM", state.displayBPM) : "— BPM")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .liquidGlassPill(tint: accent.opacity(0.32), interactive: false)

                    Button("TAP") { viewModel.tapBPM(deck) }
                        .font(.system(size: 9.5, weight: .black))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .liquidGlassPill(tint: secondary.opacity(0.26), interactive: true)
                        .buttonStyle(.plain)

                    Spacer(minLength: 0)

                    Text(String(format: "%+.1f%%", (state.playbackRate - 1.0) * 100.0))
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(abs(state.playbackRate - 1.0) > 0.002 ? accent : Color.white.opacity(0.55))
                }

                HStack(spacing: 6) {
                    Text("TEMPO \(String(format: "%.3fx", state.playbackRate))")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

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
                .onTapGesture(count: 2) { viewModel.setPlaybackRate(deck, rate: 1.0) }
                .help("Tempo (double-click resets to 1.0x)")

                // Glowing progress track bar
                GeometryReader { barGeo in
                    let progress = state.duration > 0
                        ? min(1, max(0, (isScrubbing ? scrubTargetTime : state.currentTime) / state.duration))
                        : 0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.10))
                        Capsule()
                            .fill(LinearGradient(colors: [accent, secondary], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, barGeo.size.width * progress))
                            .shadow(color: accent.opacity(0.6), radius: 4)
                    }
                }
                .frame(height: 5)
            }
        }
    }

    private var holographicPlatter: some View {
        let platterSize: CGFloat = 106
        let discSize: CGFloat = 78
        let displayedTime = isScrubbing ? scrubTargetTime : state.currentTime

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !state.isPlaying && !isScrubbing)) { context in
            let spinAngle = state.isPlaying
                ? (context.date.timeIntervalSinceReferenceDate * 44.0 * state.playbackRate).truncatingRemainder(dividingBy: 360.0)
                : (state.currentTime * 44.0).truncatingRemainder(dividingBy: 360.0)
            let visualAngle = spinAngle + scrubAngleOffset
            let haloAccent = accent
            let haloSecondary = secondary

            ZStack {
                // 1. Live 36-bar radial frequency spectrum halo
                Canvas { canvasCtx, canvasSize in
                    Self.drawRadialSpectrumHalo(
                        context: &canvasCtx,
                        size: canvasSize,
                        low: state.meter.lowEnergy,
                        mid: state.meter.midEnergy,
                        high: state.meter.highEnergy,
                        history: state.waveformHistory,
                        isPlaying: state.isPlaying || isScrubbing,
                        accent: haloAccent,
                        secondary: haloSecondary
                    )
                }
                .frame(width: platterSize, height: platterSize)

                // 2. Rotating glass platter + artwork + vinyl grooves
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [accent.opacity(0.22), secondary.opacity(0.14), .black.opacity(0.65)],
                                center: .center,
                                startRadius: 8,
                                endRadius: discSize * 0.52
                            )
                        )
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [accent, secondary, .white.opacity(0.75), accent],
                                center: .center
                            ),
                            lineWidth: isScrubbing ? 1.8 : 1.1
                        )

                    if let urlString = state.track?.artworkURL, let url = URL(string: urlString) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 24))
                                .foregroundStyle(accent.opacity(0.7))
                        }
                        .frame(width: discSize - 10, height: discSize - 10)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(
                                LinearGradient(colors: [accent, secondary], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                            .frame(width: discSize - 10, height: discSize - 10)
                    }

                    // Vinyl groove rings over artwork
                    ForEach(0..<3, id: \.self) { ring in
                        Circle()
                            .strokeBorder(.white.opacity(0.14), lineWidth: 0.7)
                            .padding(CGFloat(ring) * 8 + 4)
                    }

                    // Rotating strobe cue dot on platter rim
                    Circle()
                        .fill(.white)
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: accent, radius: 4)
                        .offset(y: -(discSize * 0.5 - 4))
                }
                .frame(width: discSize, height: discSize)
                .rotationEffect(.degrees(visualAngle))
                .shadow(color: accent.opacity(state.isPlaying ? 0.55 : 0.20), radius: state.isPlaying ? 12 : 5)

                // 3. Crisp non-rotating center glass HUD readout
                ZStack {
                    Circle()
                        .fill(.black.opacity(0.72))
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.5), accent.opacity(0.55), secondary.opacity(0.35)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.85
                        )
                    VStack(spacing: 0.5) {
                        Text(Self.format(displayedTime))
                            .foregroundStyle(.white)
                        Text("-\(Self.format(max(0, state.duration - displayedTime)))")
                            .foregroundStyle(accent.opacity(0.92))
                    }
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                }
                .frame(width: 42, height: 42)
            }
            .frame(width: platterSize, height: platterSize)
            .contentShape(Circle())
            .gesture(platterScrubGesture(platterSize: platterSize))
            .onHover { hovering in
                if hovering { NSCursor.openHand.set() } else if !isScrubbing { NSCursor.arrow.set() }
            }
            .help("Drag platter horizontally or circularly to scrub/nudge")
        }
    }

    private func platterScrubGesture(platterSize: CGFloat) -> some Gesture {
        let center = CGPoint(x: platterSize * 0.5, y: platterSize * 0.5)
        return DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                if !isScrubbing {
                    isScrubbing = true
                    scrubTargetTime = state.currentTime
                    lastDragAngle = atan2(gesture.startLocation.y - center.y, gesture.startLocation.x - center.x)
                    lastTranslationWidth = 0
                    NSCursor.closedHand.set()
                }

                let dx = gesture.location.x - center.x
                let dy = gesture.location.y - center.y
                let dist = hypot(dx, dy)
                let currentAngle = atan2(dy, dx)

                let deltaSeconds: Double
                let deltaDegrees: Double
                if dist > 14, let prev = lastDragAngle {
                    var deltaRad = currentAngle - prev
                    if deltaRad > .pi { deltaRad -= 2 * .pi }
                    if deltaRad < -.pi { deltaRad += 2 * .pi }
                    deltaDegrees = deltaRad * 180.0 / .pi
                    // ~12 seconds per full 360° platter revolution
                    deltaSeconds = (deltaRad / (2 * .pi)) * 12.0
                } else {
                    // Horizontal fallback near center
                    let deltaW = Double(gesture.translation.width - lastTranslationWidth)
                    deltaDegrees = deltaW * 1.2
                    deltaSeconds = deltaW * 0.05
                }

                lastDragAngle = currentAngle
                lastTranslationWidth = gesture.translation.width
                scrubAngleOffset += deltaDegrees

                let maxDur = state.duration > 0 ? state.duration : .greatestFiniteMagnitude
                let nextTime = min(maxDur, max(0, scrubTargetTime + deltaSeconds))
                scrubTargetTime = nextTime
                viewModel.seek(deck, to: nextTime)
            }
            .onEnded { _ in
                isScrubbing = false
                lastDragAngle = nil
                lastTranslationWidth = 0
                scrubAngleOffset = 0
                NSCursor.arrow.set()
            }
    }

    private nonisolated static func drawRadialSpectrumHalo(
        context: inout GraphicsContext,
        size: CGSize,
        low: Float,
        mid: Float,
        high: Float,
        history: [WaveformSlice],
        isPlaying: Bool,
        accent: Color,
        secondary: Color
    ) {
        let barCount = 36
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let innerR: CGFloat = 40.5
        let maxExtend: CGFloat = 12.5
        let sliceCount = history.count

        for idx in 0..<barCount {
            let fraction = Double(idx) / Double(barCount)
            let theta = fraction * 2.0 * .pi - .pi * 0.5

            let sliceVal: Float
            if sliceCount > 0 {
                let histIdx = min(sliceCount - 1, max(0, sliceCount - 1 - (idx * max(1, sliceCount / barCount))))
                let s = history[histIdx]
                switch idx % 3 {
                case 0: sliceVal = max(s.low, low * 0.85)
                case 1: sliceVal = max(s.mid, mid * 0.85)
                default: sliceVal = max(s.high, high * 0.85)
                }
            } else {
                switch idx % 3 {
                case 0: sliceVal = low
                case 1: sliceVal = mid
                default: sliceVal = high
                }
            }

            let clamped = CGFloat(min(1, max(0, sliceVal)))
            let barLength = (isPlaying ? 2.2 : 1.2) + clamped * maxExtend

            let cosT = CGFloat(cos(theta))
            let sinT = CGFloat(sin(theta))
            let p0 = CGPoint(x: cx + cosT * innerR, y: cy + sinT * innerR)
            let p1 = CGPoint(x: cx + cosT * (innerR + barLength), y: cy + sinT * (innerR + barLength))

            var barPath = Path()
            barPath.move(to: p0)
            barPath.addLine(to: p1)

            let barColor: Color
            switch idx % 3 {
            case 0: barColor = accent
            case 1: barColor = secondary
            default: barColor = Color.white.opacity(0.92)
            }

            let alpha = isPlaying ? (0.45 + Double(clamped) * 0.55) : 0.25
            context.stroke(
                barPath,
                with: .color(barColor.opacity(alpha)),
                style: StrokeStyle(lineWidth: 2.1, lineCap: .round)
            )
        }
    }

    // MARK: - Transport + Hot Cues (~36pt)

    private var transport: some View {
        HStack(spacing: 7) {
            Button { viewModel.togglePlayPause(deck) } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 36)
            }
            .buttonStyle(.plain)
            .glassEffect(
                .regular.tint(accent.opacity(state.isPlaying ? 0.72 : 0.36)).interactive(),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .shadow(color: accent.opacity(state.isPlaying ? 0.75 : 0.20), radius: state.isPlaying ? 10 : 3)
            .help(state.isPlaying ? "Pause" : "Play")

            Button("CUE") { viewModel.cueReturn(deck) }
                .font(.system(size: 10.5, weight: .black))
                .foregroundStyle(.white)
                .frame(width: 42, height: 36)
                .glassEffect(
                    .regular.tint(GlassPalette.amber.opacity(0.38)).interactive(),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .shadow(color: GlassPalette.amber.opacity(0.25), radius: 4)
                .buttonStyle(.plain)
                .help("Return to Cue Point")

            ForEach(0..<4, id: \.self) { slot in
                hotCuePad(slot)
            }
        }
    }

    private func hotCuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let isAssigned = cue != nil
        let colors: [Color] = [accent, GlassPalette.emerald, GlassPalette.amber, secondary]
        let padColor = colors[slot % colors.count]
        let labelText = cue.map { Self.format($0.positionSeconds) } ?? "--:--"
        let subColor: Color = isAssigned ? .white.opacity(0.92) : .white.opacity(0.55)
        let padShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let tintOpacity = isAssigned ? 0.56 : 0.16
        let borderOpacity = isAssigned ? 0.75 : 0.25
        let shadowRadius: CGFloat = isAssigned ? 7 : 0
        let helpText = isAssigned ? "Jump to Hot Cue \(slot + 1) (right-click to clear)" : "Set Hot Cue \(slot + 1)"

        return Button { viewModel.triggerHotCue(deck, slot: slot) } label: {
            VStack(spacing: 1) {
                Text("\(slot + 1)")
                    .font(.system(size: 10.5, weight: .black))
                Text(labelText)
                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                    .foregroundStyle(subColor)
            }
            .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(padColor.opacity(tintOpacity)).interactive(),
            in: padShape
        )
        .overlay {
            padShape
                .strokeBorder(padColor.opacity(borderOpacity), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: padColor.opacity(isAssigned ? 0.55 : 0), radius: shadowRadius)
        .contextMenu {
            Button("Clear Hot Cue \(slot + 1)", role: .destructive) {
                viewModel.clearHotCue(deck, slot: slot)
            }
            .disabled(!isAssigned)
        }
        .help(helpText)
    }

    // MARK: - Mode Toggle + Lower Strip (FX RACK vs XY PRISM PAD)

    private var lowerCreativeSection: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                // Crisp segmented mode pill
                HStack(spacing: 3) {
                    ForEach(LowerStripMode.allCases) { mode in
                        let selected = lowerMode == mode
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                lowerMode = mode
                            }
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 8.5, weight: .black, design: .rounded))
                                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.55))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    selected
                                        ? AnyShapeStyle(LinearGradient(colors: [accent.opacity(0.70), secondary.opacity(0.55)], startPoint: .leading, endPoint: .trailing))
                                        : AnyShapeStyle(Color.clear),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(.black.opacity(0.28), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.6))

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
                    .controlSize(.mini)
                    .frame(width: 96)
                } else {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(params.fxEnabled ? fxAccent : .white.opacity(0.25))
                            .frame(width: 5.5, height: 5.5)
                            .shadow(color: params.fxEnabled ? fxAccent : .clear, radius: 4)
                        Text(params.fxEnabled ? "FX ACTIVE" : "READY")
                            .font(.system(size: 8, weight: .black, design: .monospaced))
                            .foregroundStyle(params.fxEnabled ? Color.white : Color.white.opacity(0.55))
                    }
                }
            }
            .frame(height: 22)

            Group {
                switch lowerMode {
                case .fxRack:
                    fxRackStrip
                case .xyPrismPad:
                    PrismXYPadView(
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
                        ),
                        audioEnergy: combinedAudioEnergy
                    )
                }
            }
            .frame(height: 88)
        }
    }

    private var fxRackStrip: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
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
                .frame(width: 108)

                HStack(spacing: 4) {
                    ForEach([(0.5, "½"), (0.75, "¾"), (1.0, "1")], id: \.0) { fraction, label in
                        Button(label) {
                            viewModel.updateDeckParams(deck) { $0.fxBeatFraction = fraction }
                        }
                        .font(.system(size: 9.5, weight: .black))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .liquidGlassPill(
                            tint: params.fxBeatFraction == fraction ? fxAccent.opacity(0.55) : .white.opacity(0.08),
                            interactive: true
                        )
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 4)

            GlassKnob(
                title: "WET",
                value: Binding(
                    get: { params.fxWet },
                    set: { newValue in viewModel.updateDeckParams(deck) { $0.fxWet = newValue } }
                ),
                range: 0...1,
                defaultValue: 0.35,
                isBipolar: false,
                accentColor: fxAccent,
                size: 40
            )

            Spacer(minLength: 4)

            Button {
                viewModel.updateDeckParams(deck) { $0.fxEnabled.toggle() }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: params.fxEnabled ? "sparkles" : "wand.and.stars")
                        .font(.system(size: 12, weight: .bold))
                    Text(params.fxEnabled ? "FX ON" : "FX")
                        .font(.system(size: 9.5, weight: .black))
                }
                .foregroundStyle(.white)
                .frame(width: 58, height: 52)
            }
            .buttonStyle(.plain)
            .glassEffect(
                .regular.tint(fxAccent.opacity(params.fxEnabled ? 0.72 : 0.20)).interactive(),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .shadow(color: fxAccent.opacity(params.fxEnabled ? 0.72 : 0), radius: params.fxEnabled ? 10 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(fxAccent.opacity(params.fxEnabled ? 0.48 : 0.16), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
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
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            else if let u = item as? URL { url = u }
            else { url = nil }
            guard let url else { return }
            Task { @MainActor in viewModel.loadLocalFile(deck: deck, url: url) }
        }
        return true
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}
