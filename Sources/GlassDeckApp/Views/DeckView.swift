import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GlassDeckCore
import GlassDeckDSP

/// Monumental, proportional macOS 27 Liquid Glass DJ deck card with a 186pt
/// machined glass platter, crystal-clear center time HUD, big tactile buttons,
/// and a switchable FX / XY Touch Pad lower strip.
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
    @State private var isDropTargeted: Bool = false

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

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            platterRow
            transport
            lowerCreativeSection
        }
        .padding(16)
        .liquidGlassCard(tint: nil, cornerRadius: 26)
        .overlay {
            if isDropTargeted {
                dropTargetOverlay
            }
        }
        .clipped()
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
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

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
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

            VStack(alignment: .leading, spacing: 2) {
                Text(state.track?.title.isEmpty == false ? (state.track?.title ?? "") : "No Track Loaded")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(state.track?.artist.isEmpty == false ? (state.track?.artist ?? "") : "Drop an audio file or load from YouTube Music")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.60))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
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

    // MARK: - 186pt Platter Disk + Right-of-Platter Controls

    private var platterRow: some View {
        HStack(spacing: 16) {
            machinedGlassPlatter

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(state.displayBPM > 0 ? String(format: "%.1f", state.displayBPM) : "—")
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("BPM")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassPill(tint: nil, interactive: false)

                    Spacer(minLength: 2)

                    Button { viewModel.tapBPM(deck) } label: {
                        Text("TAP")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(minWidth: 56, minHeight: 40, maxHeight: 40)
                            .liquidGlassPill(tint: nil, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .help("Tap BPM")
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("TEMPO")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.60))
                        Spacer()
                        Text(String(format: "%.3f×", state.playbackRate))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(abs(state.playbackRate - 1.0) > 0.002 ? accent : Color.white.opacity(0.85))
                    }

                    Slider(
                        value: Binding(
                            get: { state.playbackRate },
                            set: { viewModel.setPlaybackRate(deck, rate: $0) }
                        ),
                        in: 0.85...1.15,
                        step: 0.001
                    )
                    .tint(accent)
                    .onTapGesture(count: 2) { viewModel.setPlaybackRate(deck, rate: 1.0) }
                    .help("Tempo (double-click resets to 1.000×)")
                }

                // Clean architectural progress bar
                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { barGeo in
                        let progress = state.duration > 0
                            ? min(1, max(0, (isScrubbing ? scrubTargetTime : state.currentTime) / state.duration))
                            : 0
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.10))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.9), accent.opacity(0.9)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(6, barGeo.size.width * progress))
                        }
                    }
                    .frame(height: 6)

                    HStack {
                        Text(state.isPlaying ? "PLAYING" : "PAUSED")
                            .foregroundStyle(state.isPlaying ? accent : Color.white.opacity(0.45))
                        Spacer()
                        Text(state.duration > 0 ? Self.format(state.duration) : "--:--")
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var machinedGlassPlatter: some View {
        let platterSize: CGFloat = 186
        let discSize: CGFloat = 166
        let artSize: CGFloat = 128
        let hubSize: CGFloat = 88
        let displayedTime = isScrubbing ? scrubTargetTime : state.currentTime
        let platterAccent = accent

        return ZStack {
            // 1. Subtle architectural outer glass bezel & audio-reactive ring (isolated telemetry observer)
            PlatterBezelTelemetryHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                platterSize: platterSize,
                isPlaying: state.isPlaying || isScrubbing,
                accent: platterAccent
            )

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !state.isPlaying && !isScrubbing)) { context in
                let spinAngle = state.isPlaying
                    ? (context.date.timeIntervalSinceReferenceDate * 42.0 * state.playbackRate).truncatingRemainder(dividingBy: 360.0)
                    : (state.currentTime * 42.0).truncatingRemainder(dividingBy: 360.0)
                let visualAngle = spinAngle + scrubAngleOffset

                // 2. Rotating machined frosted glass vinyl/CDJ platter + album art
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.10),
                                    Color.black.opacity(0.48),
                                    Color.black.opacity(0.68)
                                ],
                                center: .center,
                                startRadius: 20,
                                endRadius: discSize * 0.5
                            )
                        )

                    if let urlString = state.track?.artworkURL, let url = URL(string: urlString) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 38, weight: .light))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                        .frame(width: artSize, height: artSize)
                        .clipShape(Circle())
                        .opacity(0.82)
                    } else {
                        Image(systemName: "opticaldisc")
                            .font(.system(size: 42, weight: .ultraLight))
                            .foregroundStyle(Color.white.opacity(0.40))
                            .frame(width: artSize, height: artSize)
                    }

                    // Ultra-fine concentric silver-glass vinyl grooves
                    ForEach(0..<5, id: \.self) { ring in
                        Circle()
                            .strokeBorder(Color.white.opacity(ring == 0 ? 0.24 : 0.09), lineWidth: 0.7)
                            .padding(CGFloat(ring) * 10 + 3)
                    }

                    // Specular outer rim
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.42),
                                    platterAccent.opacity(0.32),
                                    Color.white.opacity(0.10)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: isScrubbing ? 1.5 : 0.9
                        )

                    // Clean rotating playhead position marker on outer rim
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 4, height: 14)
                        .overlay(Capsule().stroke(platterAccent.opacity(0.65), lineWidth: 0.75))
                        .offset(y: -(discSize * 0.5 - 9))
                }
                .frame(width: discSize, height: discSize)
                .rotationEffect(.degrees(visualAngle))
                .shadow(color: Color.black.opacity(0.38), radius: 10, y: 4)
            }

            // 3. Generous 88pt non-rotating dark frosted glass center HUD
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.76))
                Circle()
                    .glassEffect(.regular, in: Circle())
                    .opacity(0.35)
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.46),
                                platterAccent.opacity(0.30),
                                Color.white.opacity(0.12)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )

                VStack(spacing: 2) {
                    Text(Self.format(displayedTime))
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                    Text("-\(Self.format(max(0, state.duration - displayedTime)))")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.68))
                }
            }
            .frame(width: hubSize, height: hubSize)
            .shadow(color: Color.black.opacity(0.45), radius: 6)
        }
        .frame(width: platterSize, height: platterSize)
        .contentShape(Circle())
        .gesture(platterScrubGesture(platterSize: platterSize))
        .onHover { hovering in
            if hovering { NSCursor.openHand.set() } else if !isScrubbing { NSCursor.arrow.set() }
        }
        .help("Drag platter to scrub or nudge playback")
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
                if dist > 20, let prev = lastDragAngle {
                    var deltaRad = currentAngle - prev
                    if deltaRad > .pi { deltaRad -= 2 * .pi }
                    if deltaRad < -.pi { deltaRad += 2 * .pi }
                    deltaDegrees = deltaRad * 180.0 / .pi
                    deltaSeconds = (deltaRad / (2 * .pi)) * 12.0
                } else {
                    let deltaW = Double(gesture.translation.width - lastTranslationWidth)
                    deltaDegrees = deltaW * 1.1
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

    fileprivate nonisolated static func drawArchitecturalBezel(
        context: inout GraphicsContext,
        size: CGSize,
        energy: Double,
        isPlaying: Bool,
        accent: Color
    ) {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let tickInner: CGFloat = 86.0
        let tickOuter: CGFloat = 90.0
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
        let ringRadius = CGFloat(89.5 + (isPlaying ? energy * 2.0 : 0))
        let ringRect = CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
        context.stroke(
            Path(ellipseIn: ringRect),
            with: .color(accent.opacity(isPlaying ? 0.22 + energy * 0.35 : 0.10)),
            lineWidth: isPlaying ? 1.4 : 0.8
        )
    }

    // MARK: - Big Transport + 4 Hot Cue Pads (52pt tall)

    private var transport: some View {
        let playShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let cueShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return HStack(spacing: 10) {
            Button { viewModel.togglePlayPause(deck) } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(state.isPlaying ? Color.black : Color.white)
                    .frame(width: 68, height: 52)
                    .background(
                        state.isPlaying ? Color.white.opacity(0.94) : Color.clear,
                        in: playShape
                    )
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: playShape)
            .overlay {
                playShape
                    .strokeBorder(Color.white.opacity(state.isPlaying ? 0.75 : 0.28), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .help(state.isPlaying ? "Pause" : "Play")

            Button { viewModel.cueReturn(deck) } label: {
                Text("CUE")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 62, height: 52)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: cueShape)
            .overlay {
                cueShape
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .help("Return to Cue Point")

            ForEach(0..<4, id: \.self) { slot in
                hotCuePad(slot)
            }
        }
    }

    private func hotCuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let isAssigned = cue != nil
        let dotPalette: [Color] = [
            accent,
            Color(red: 0.42, green: 0.80, blue: 0.65),
            Color(red: 0.92, green: 0.74, blue: 0.44),
            secondary
        ]
        let dotColor = dotPalette[slot % dotPalette.count]
        let timeLabel = cue.map { Self.format($0.positionSeconds) } ?? "--:--"
        let numberColor: Color = isAssigned ? .white : .white.opacity(0.75)
        let timeColor: Color = isAssigned ? .white.opacity(0.82) : .white.opacity(0.45)
        let padShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let borderOpacity = isAssigned ? 0.42 : 0.20
        let helpText = isAssigned ? "Jump to Hot Cue \(slot + 1) (right-click to clear)" : "Set Hot Cue \(slot + 1)"

        return Button { viewModel.triggerHotCue(deck, slot: slot) } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(dotColor.opacity(isAssigned ? 1.0 : 0.35))
                        .frame(width: 6, height: 6)
                    Text("\(slot + 1)")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(numberColor)
                }
                Text(timeLabel)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(timeColor)
            }
            .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(isAssigned ? dotColor.opacity(0.10) : nil).interactive(),
            in: padShape
        )
        .overlay {
            padShape
                .strokeBorder(Color.white.opacity(borderOpacity), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .contextMenu {
            Button("Clear Hot Cue \(slot + 1)", role: .destructive) {
                viewModel.clearHotCue(deck, slot: slot)
            }
            .disabled(!isAssigned)
        }
        .help(helpText)
    }

    // MARK: - Lower FX / XY Touch Pad Section (~118pt)

    private var lowerCreativeSection: some View {
        VStack(spacing: 8) {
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
            .frame(height: 26)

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
            .frame(height: 84)
        }
    }

    private var fxRackStrip: some View {
        let trayShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let toggleShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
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
                .frame(width: 124)

                HStack(spacing: 6) {
                    ForEach([(0.5, "½"), (0.75, "¾"), (1.0, "1")], id: \.0) { fraction, label in
                        let isSelected = params.fxBeatFraction == fraction
                        Button {
                            viewModel.updateDeckParams(deck) { $0.fxBeatFraction = fraction }
                        } label: {
                            Text(label)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.68))
                                .frame(width: 36, height: 34)
                                .liquidGlassPill(
                                    tint: isSelected ? fxAccent.opacity(0.24) : nil,
                                    interactive: true
                                )
                        }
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
                size: 48
            )

            Spacer(minLength: 4)

            Button {
                viewModel.updateDeckParams(deck) { $0.fxEnabled.toggle() }
            } label: {
                Text(params.fxEnabled ? "FX ON" : "FX OFF")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(params.fxEnabled ? Color.black : Color.white)
                    .frame(width: 82, height: 44)
                    .background(
                        params.fxEnabled ? Color.white.opacity(0.92) : Color.clear,
                        in: toggleShape
                    )
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: toggleShape)
            .overlay {
                toggleShape
                    .strokeBorder(Color.white.opacity(params.fxEnabled ? 0.72 : 0.25), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.20), in: trayShape)
        .overlay {
            trayShape
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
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

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

// MARK: - Isolated 60Hz telemetry observers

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
