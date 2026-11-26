import SwiftUI
import AppKit
import GlassDeckCore
import GlassDeckDSP

/// Mixxx-inspired 3D hardware pro mixer in pure macOS 27 Liquid Glass (`412pt` wide, ~548pt tall).
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var selectedStuntDeck: DeckID? = nil
    @State private var lastCrossfaderSide: Int = 0

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var master: MasterMixerParams { viewModel.masterParams }
    private var theme: StudioColorTheme { viewModel.colorTheme }

    private var effectiveStuntDeck: DeckID {
        selectedStuntDeck ?? (master.crossfader <= 0 ? .a : .b)
    }

    public var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                headerRow

                HStack(alignment: .top, spacing: 12) {
                    channelStrip(.a)
                    MixerVUSpineHost(telemetry: viewModel.telemetry, accentColor: theme.deckA)
                    channelStrip(.b)
                }

                crossfaderSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .clipped()
            .liquidGlassCard(tint: nil, cornerRadius: 26, glowIntensity: 0.08)
        }
    }

    // MARK: - Top Channel Headers

    private var headerRow: some View {
        HStack(spacing: 12) {
            channelBadge(.a)
                .frame(maxWidth: .infinity)
            Text("LEVELS")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .frame(width: 48)
            channelBadge(.b)
                .frame(maxWidth: .infinity)
        }
    }

    private func channelBadge(_ deck: DeckID) -> some View {
        let ledColor = deck == .a ? GlassPalette.ledBlue : GlassPalette.ledAmber
        return HStack(spacing: 6) {
            Circle()
                .fill(ledColor)
                .frame(width: 6, height: 6)
                .shadow(color: ledColor.opacity(0.75), radius: 3)
            Text("CH \(deck.rawValue)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .liquidGlassPill(tint: ledColor.opacity(0.12), interactive: false)
    }

    // MARK: - Channel Strip

    private func channelStrip(_ deck: DeckID) -> some View {
        let state = viewModel.deckState(deck)
        let p = state.params

        return VStack(spacing: 10) {
            // Row 1: TRIM (Amber LED) + FILTER (Mixxx Emerald Green LED)
            HStack(spacing: 16) {
                GlassKnob(
                    title: "TRIM",
                    value: binding(deck, get: { $0.trimDB }, set: { $0.trimDB = $1 }),
                    range: -12...12, defaultValue: 0, isBipolar: true,
                    accentColor: GlassPalette.ledAmber, size: 46,
                    valueFormatter: { String(format: "%+.0f dB", $0) }
                )
                GlassKnob(
                    title: "FILTER",
                    value: binding(deck, get: { $0.filter }, set: { $0.filter = $1 }),
                    range: -1...1, defaultValue: 0, isBipolar: true,
                    accentColor: GlassPalette.ledGreen, size: 46
                )
            }

            // Row 2: 3-Band Isolator EQ (HI Red, MID Blue, LOW Green) + Red Kill LEDs
            HStack(spacing: 8) {
                eqKnob(deck, title: "HI", get: { $0.eqHigh }, set: { $0.eqHigh = $1 },
                       killed: p.killHigh, accent: GlassPalette.ledRed) {
                    viewModel.updateDeckParams(deck) { $0.killHigh.toggle() }
                }
                eqKnob(deck, title: "MID", get: { $0.eqMid }, set: { $0.eqMid = $1 },
                       killed: p.killMid, accent: GlassPalette.ledBlue) {
                    viewModel.updateDeckParams(deck) { $0.killMid.toggle() }
                }
                eqKnob(deck, title: "LOW", get: { $0.eqLow }, set: { $0.eqLow = $1 },
                       killed: p.killLow, accent: GlassPalette.ledGreen) {
                    viewModel.updateDeckParams(deck) { $0.killLow.toggle() }
                }
            }

            // 3D Headphone CUE Keycap
            Button {
                viewModel.updateDeckParams(deck) { $0.cueEnabled.toggle() }
            } label: {
                Label("CUE", systemImage: "headphones")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(p.cueEnabled ? GlassPalette.ledAmber : .primary)
                    .frame(width: 128, height: 38)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: GlassPalette.ledAmber, isActive: p.cueEnabled, cornerRadius: 10)

            // Mixxx-Inspired 3D Hardware Channel Fader (138pt tall, zero drag lag)
            channelFader(deck, value: p.channelFader)
        }
        .frame(maxWidth: .infinity)
    }

    private func eqKnob(
        _ deck: DeckID, title: String,
        get: @escaping (DeckChannelParams) -> Float,
        set: @escaping (inout DeckChannelParams, Float) -> Void,
        killed: Bool, accent: Color, onKill: @escaping () -> Void
    ) -> some View {
        GlassKnob(
            title: title,
            value: binding(deck, get: get, set: set),
            range: 0...2, defaultValue: 1.0, isBipolar: true,
            accentColor: accent, size: 44,
            isKilled: killed, onToggleKill: onKill
        )
    }

    private func binding(
        _ deck: DeckID,
        get: @escaping (DeckChannelParams) -> Float,
        set: @escaping (inout DeckChannelParams, Float) -> Void
    ) -> Binding<Float> {
        Binding(
            get: { get(viewModel.deckState(deck).params) },
            set: { newValue in viewModel.updateDeckParams(deck) { set(&$0, newValue) } }
        )
    }

    private func channelFader(_ deck: DeckID, value: Float) -> some View {
        GeometryReader { geo in
            channelFaderBody(deck: deck, value: value, height: max(1, geo.size.height))
        }
        .frame(width: 44, height: 138)
        .help("Channel Fader \(deck.rawValue)")
    }

    private func channelFaderBody(deck: DeckID, value: Float, height: CGFloat) -> some View {
        let capHeight: CGFloat = 20
        let travel = max(1, height - capHeight)
        let clamped = CGFloat(min(1, max(0, value)))

        return ZStack(alignment: .bottom) {
            channelFaderTicks(capHeight: capHeight)

            // Carved dark hardware slot
            Capsule()
                .fill(Color.black.opacity(0.68))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .frame(width: 8)

            // Vivid Electric Cyan-Blue LED level line inside carved slot
            Capsule()
                .fill(GlassPalette.ledBlue)
                .frame(width: 3.5, height: max(4, height * clamped))
                .shadow(color: GlassPalette.ledBlue.opacity(0.75), radius: 4)

            channelFaderCap(height: capHeight)
                .offset(y: -clamped * travel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .transaction { $0.animation = nil }
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { drag in
                let ratio = Float(1 - min(1, max(0, drag.location.y / height)))
                viewModel.updateDeckParams(deck) { $0.channelFader = ratio }
            }
        )
    }

    private func channelFaderTicks(capHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<11, id: \.self) { index in
                HStack {
                    Rectangle()
                        .fill(Color.white.opacity(index == 5 ? 0.48 : 0.22))
                        .frame(width: index == 5 ? 9 : 6, height: 1)
                    Spacer()
                    Rectangle()
                        .fill(Color.white.opacity(index == 5 ? 0.48 : 0.22))
                        .frame(width: index == 5 ? 9 : 6, height: 1)
                }
                if index < 10 { Spacer() }
            }
        }
        .padding(.vertical, capHeight / 2)
        .padding(.horizontal, 3)
    }

    private func channelFaderCap(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack {
            shape.fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.23, green: 0.25, blue: 0.30),
                        Color(red: 0.13, green: 0.14, blue: 0.18),
                        Color(red: 0.18, green: 0.20, blue: 0.25)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.42), .white.opacity(0.10), .black.opacity(0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.85
            )
            // Signature Mixxx luminous Orange-Amber center stripe
            Capsule()
                .fill(GlassPalette.ledAmber)
                .frame(width: 24, height: 2.5)
                .shadow(color: GlassPalette.ledAmber.opacity(0.85), radius: 3)
        }
        .frame(width: 34, height: height)
        .shadow(color: .black.opacity(0.60), radius: 4, y: 2)
    }

    // MARK: - Crossfader & 3D Backlit Performance Bar

    private var crossfaderSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("Crossfader Curve", selection: Binding(
                    get: { master.crossfaderCurve },
                    set: { curve in viewModel.updateMasterParams { $0.crossfaderCurve = curve } }
                )) {
                    ForEach(CrossfaderCurve.allCases, id: \.self) { curve in
                        Text(curve.rawValue).tag(curve)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 186)

                Spacer()

                Button {
                    viewModel.showSettings = true
                } label: {
                    let s = viewModel.settings
                    Text("\(Self.fmtDuration(s.autoMixFadeInSeconds)) · \(Self.fmtDuration(s.autoMixCenterHoldSeconds)) hold · \(Self.fmtDuration(s.autoMixFadeOutSeconds))")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                }
                .buttonStyle(.plain)
                .liquidGlassPill(tint: nil, interactive: true)
                .help("Configure 3-Phase Auto-Mix Curve in Studio Settings")
            }

            crossfader

            if viewModel.isAutoTransitioning {
                ProgressView(value: min(1, max(0, viewModel.autoTransitionProgress)))
                    .tint(GlassPalette.ledGreen)
            }

            performanceBar
        }
    }

    private var crossfader: some View {
        HStack(spacing: 10) {
            Text("A")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(GlassPalette.ledBlue)
                .frame(width: 14)

            GeometryReader { geo in
                crossfaderBody(width: max(1, geo.size.width))
            }
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)

            Text("B")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(GlassPalette.ledAmber)
                .frame(width: 14)
        }
        .frame(height: 48)
        .help("Crossfader (double-click centers)")
    }

    private func crossfaderBody(width: CGFloat) -> some View {
        let capWidth: CGFloat = 28
        let travel = max(1, width - capWidth)
        let norm = CGFloat((min(1, max(-1, master.crossfader)) + 1) / 2)

        return ZStack(alignment: .leading) {
            // Carved recessed track
            Capsule()
                .fill(Color.black.opacity(0.68))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .frame(height: 10)

            // Electric Blue (A) & Warm Amber (B) recessed guide strip
            HStack(spacing: 0) {
                Capsule().fill(GlassPalette.ledBlue.opacity(0.50))
                Capsule().fill(GlassPalette.ledAmber.opacity(0.50))
            }
            .frame(height: 4)
            .padding(.horizontal, 4)

            // Center zero detent notch
            Rectangle()
                .fill(Color.white.opacity(0.62))
                .frame(width: 1.5, height: 24)
                .offset(x: width / 2 - 0.75)

            crossfaderCap(width: capWidth)
                .offset(x: norm * travel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .transaction { $0.animation = nil }
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { drag in
                let rawPosition = Float(min(1, max(-1, (drag.location.x / width) * 2 - 1)))
                let position = abs(rawPosition) < 0.025 ? 0 : rawPosition
                let side: Int = position < -0.001 ? -1 : (position > 0.001 ? 1 : 0)
                if side != lastCrossfaderSide && (side == 0 || lastCrossfaderSide != 0) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                lastCrossfaderSide = side
                viewModel.updateMasterParams { $0.crossfader = position }
            }
        )
        .onTapGesture(count: 2) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            lastCrossfaderSide = 0
            viewModel.updateMasterParams { $0.crossfader = 0 }
        }
    }

    private func crossfaderCap(width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return ZStack {
            shape.fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.24, green: 0.26, blue: 0.31),
                        Color(red: 0.13, green: 0.14, blue: 0.18),
                        Color(red: 0.19, green: 0.21, blue: 0.26)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.45), .white.opacity(0.10), .black.opacity(0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.85
            )
            Capsule()
                .fill(GlassPalette.ledAmber)
                .frame(width: 2.5, height: 22)
                .shadow(color: GlassPalette.ledAmber.opacity(0.85), radius: 3)
        }
        .frame(width: width, height: 36)
        .shadow(color: .black.opacity(0.62), radius: 4, y: 2)
    }

    private var performanceBar: some View {
        let activeStunt = viewModel.activeStuntLabel ?? ""
        return HStack(spacing: 6) {
            Button {
                selectedStuntDeck = effectiveStuntDeck == .a ? .b : .a
            } label: {
                Text(effectiveStuntDeck.rawValue)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(effectiveStuntDeck == .a ? GlassPalette.ledBlue : GlassPalette.ledAmber)
                    .frame(width: 32, height: 40)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(
                ledColor: effectiveStuntDeck == .a ? GlassPalette.ledBlue : GlassPalette.ledAmber,
                isActive: true,
                cornerRadius: 10
            )
            .help("Target Deck for Performance Moves (click to toggle A/B)")

            performanceButton(
                "Drop",
                systemImage: "arrow.down.to.line",
                ledColor: GlassPalette.ledRed,
                isActive: activeStunt.contains("DROP")
            ) {
                viewModel.triggerBassDrop(effectiveStuntDeck)
            }

            performanceButton(
                "Echo",
                systemImage: "waveform.path",
                ledColor: GlassPalette.ledBlue,
                isActive: activeStunt.contains("ECHO")
            ) {
                viewModel.triggerEchoFreeze(effectiveStuntDeck)
            }

            performanceButton(
                "Brake",
                systemImage: "record.circle",
                ledColor: GlassPalette.ledAmber,
                isActive: activeStunt.contains("BRAKE")
            ) {
                viewModel.triggerVinylBrake(effectiveStuntDeck)
            }

            Button {
                viewModel.triggerSmartAutoTransition()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Auto-Mix")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(viewModel.isAutoTransitioning ? GlassPalette.ledGreen : .primary)
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(
                ledColor: GlassPalette.ledGreen,
                isActive: viewModel.isAutoTransitioning,
                cornerRadius: 11
            )
            .disabled(viewModel.isAutoTransitioning)
            .help("Smart Auto-Mix")
        }
        .frame(maxWidth: .infinity)
    }

    private func performanceButton(
        _ title: String,
        systemImage: String,
        ledColor: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isActive ? ledColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: ledColor, isActive: isActive, cornerRadius: 11)
    }

    private static func fmtDuration(_ seconds: Double) -> String {
        seconds.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(seconds))s"
            : String(format: "%.1fs", seconds)
    }
}

@MainActor
private struct MixerVUSpineHost: View {
    @ObservedObject var telemetry: TelemetryStore
    var accentColor: Color

    var body: some View {
        GlassVUMeter(
            leftLevel: telemetry.masterPeakLeft,
            rightLevel: telemetry.masterPeakRight,
            segmentCount: 40,
            accentColor: accentColor,
            isHorizontal: false
        )
        .frame(width: 36, height: 294)
    }
}
