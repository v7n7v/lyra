import SwiftUI
import GlassDeckCore
import GlassDeckDSP

/// Spacious, zero-protrusion macOS 27 Liquid Glass center mixer (`404pt` wide).
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @State private var selectedStuntDeck: DeckID? = nil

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
        let accent = theme.accent(for: deck)
        return HStack(spacing: 6) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
            Text("CH \(deck.rawValue)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .liquidGlassPill(tint: accent.opacity(0.12), interactive: false)
    }

    // MARK: - Channel Strip

    private func channelStrip(_ deck: DeckID) -> some View {
        let state = viewModel.deckState(deck)
        let p = state.params
        let accent = theme.accent(for: deck)

        return VStack(spacing: 10) {
            // Row 1: TRIM + FILTER
            HStack(spacing: 16) {
                GlassKnob(
                    title: "TRIM",
                    value: binding(deck, get: { $0.trimDB }, set: { $0.trimDB = $1 }),
                    range: -12...12, defaultValue: 0, isBipolar: true,
                    accentColor: accent, size: 46,
                    valueFormatter: { String(format: "%+.0f dB", $0) }
                )
                GlassKnob(
                    title: "FILTER",
                    value: binding(deck, get: { $0.filter }, set: { $0.filter = $1 }),
                    range: -1...1, defaultValue: 0, isBipolar: true,
                    accentColor: theme.fxAccent, size: 46
                )
            }

            // Row 2: 3-Band Isolator EQ (3 × 44pt + 2 × 8pt = 148pt inside ~160pt)
            HStack(spacing: 8) {
                eqKnob(deck, title: "HI", get: { $0.eqHigh }, set: { $0.eqHigh = $1 },
                       killed: p.killHigh, accent: Color.white.opacity(0.9)) {
                    viewModel.updateDeckParams(deck) { $0.killHigh.toggle() }
                }
                eqKnob(deck, title: "MID", get: { $0.eqMid }, set: { $0.eqMid = $1 },
                       killed: p.killMid, accent: Color.white.opacity(0.9)) {
                    viewModel.updateDeckParams(deck) { $0.killMid.toggle() }
                }
                eqKnob(deck, title: "LOW", get: { $0.eqLow }, set: { $0.eqLow = $1 },
                       killed: p.killLow, accent: accent) {
                    viewModel.updateDeckParams(deck) { $0.killLow.toggle() }
                }
            }

            // Big Headphone Cue Button
            Button {
                viewModel.updateDeckParams(deck) { $0.cueEnabled.toggle() }
            } label: {
                Label("CUE", systemImage: "headphones")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(p.cueEnabled ? .black : .primary)
                    .frame(width: 128, height: 38)
            }
            .buttonStyle(.plain)
            .background(
                Capsule().fill(p.cueEnabled ? GlassPalette.amber.opacity(0.9) : Color.clear)
            )
            .liquidGlassPill(tint: p.cueEnabled ? GlassPalette.amber.opacity(0.45) : nil, interactive: true)

            // Tall Silky Channel Fader
            channelFader(deck, value: p.channelFader, accent: accent)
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

    private func channelFader(_ deck: DeckID, value: Float, accent: Color) -> some View {
        GeometryReader { geo in
            channelFaderBody(deck: deck, value: value, accent: accent, height: max(1, geo.size.height))
        }
        .frame(width: 44, height: 138)
        .help("Channel Fader \(deck.rawValue)")
    }

    private func channelFaderBody(deck: DeckID, value: Float, accent: Color, height: CGFloat) -> some View {
        let capHeight: CGFloat = 18
        let travel = max(1, height - capHeight)
        let clamped = CGFloat(min(1, max(0, value)))

        return ZStack(alignment: .bottom) {
            channelFaderTicks(capHeight: capHeight)

            Capsule()
                .fill(Color.black.opacity(0.42))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .frame(width: 8)

            Capsule()
                .fill(accent.opacity(0.55))
                .frame(width: 6, height: max(4, height * clamped))

            channelFaderCap(height: capHeight)
                .offset(y: -clamped * travel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { drag in
                let ratio = Float(1 - min(1, max(0, drag.location.y / height)))
                viewModel.updateDeckParams(deck) { $0.channelFader = ratio }
            }
        )
    }

    private func channelFaderTicks(capHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<9, id: \.self) { index in
                HStack {
                    Rectangle()
                        .fill(Color.white.opacity(index == 4 ? 0.35 : 0.16))
                        .frame(width: index == 4 ? 8 : 5, height: 1)
                    Spacer()
                    Rectangle()
                        .fill(Color.white.opacity(index == 4 ? 0.35 : 0.16))
                        .frame(width: index == 4 ? 8 : 5, height: 1)
                }
                if index < 8 { Spacer() }
            }
        }
        .padding(.vertical, capHeight / 2)
        .padding(.horizontal, 4)
    }

    private func channelFaderCap(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.white.opacity(0.78))
            shape.strokeBorder(Color.white.opacity(0.9), lineWidth: 0.75)
            Capsule()
                .fill(Color.black.opacity(0.45))
                .frame(width: 18, height: 1.5)
        }
        .frame(width: 30, height: height)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }

    // MARK: - Crossfader & Performance Bar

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
                    .tint(theme.fxAccent)
            }

            performanceBar
        }
    }

    private var crossfader: some View {
        HStack(spacing: 10) {
            Text("A")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(theme.deckA)
                .frame(width: 14)

            GeometryReader { geo in
                crossfaderBody(width: max(1, geo.size.width))
            }
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)

            Text("B")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(theme.deckB)
                .frame(width: 14)
        }
        .frame(height: 48)
        .help("Crossfader (double-click centers)")
    }

    private func crossfaderBody(width: CGFloat) -> some View {
        let capWidth: CGFloat = 32
        let travel = max(1, width - capWidth)
        let norm = CGFloat((min(1, max(-1, master.crossfader)) + 1) / 2)

        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.black.opacity(0.42))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .frame(height: 10)

            HStack(spacing: 0) {
                Capsule().fill(theme.deckA.opacity(0.32))
                Capsule().fill(theme.deckB.opacity(0.32))
            }
            .frame(height: 6)
            .padding(.horizontal, 3)

            Rectangle()
                .fill(Color.white.opacity(0.45))
                .frame(width: 1.5, height: 22)
                .offset(x: width / 2 - 0.75)

            crossfaderCap(width: capWidth)
                .offset(x: norm * travel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { drag in
                let position = Float(min(1, max(-1, (drag.location.x / width) * 2 - 1)))
                viewModel.updateMasterParams { $0.crossfader = position }
            }
        )
        .onTapGesture(count: 2) {
            viewModel.updateMasterParams { $0.crossfader = 0 }
        }
    }

    private func crossfaderCap(width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.white.opacity(0.84))
            shape.strokeBorder(Color.white.opacity(0.92), lineWidth: 0.75)
            Capsule()
                .fill(Color.black.opacity(0.48))
                .frame(width: 2, height: 18)
        }
        .frame(width: width, height: 34)
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
    }

    private var performanceBar: some View {
        HStack(spacing: 6) {
            Button {
                selectedStuntDeck = effectiveStuntDeck == .a ? .b : .a
            } label: {
                Text(effectiveStuntDeck.rawValue)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 40)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: theme.accent(for: effectiveStuntDeck).opacity(0.20), interactive: true)
            .help("Target Deck for Performance Moves (click to toggle A/B)")

            performanceButton("Drop", systemImage: "arrow.down.to.line") {
                viewModel.triggerBassDrop(effectiveStuntDeck)
            }
            performanceButton("Echo", systemImage: "waveform.path") {
                viewModel.triggerEchoFreeze(effectiveStuntDeck)
            }
            performanceButton("Brake", systemImage: "record.circle") {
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
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(
                tint: viewModel.isAutoTransitioning ? theme.fxAccent.opacity(0.35) : nil,
                interactive: true
            )
            .disabled(viewModel.isAutoTransitioning)
            .help("Smart Auto-Mix")
        }
        .frame(maxWidth: .infinity)
    }

    private func performanceButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
        }
        .buttonStyle(.plain)
        .liquidGlassPill(tint: nil, interactive: true)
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
