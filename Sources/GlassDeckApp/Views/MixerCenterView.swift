import SwiftUI
import GlassDeckCore
import GlassDeckDSP

/// Central mixer: compact 2-row EQ/filter matrix, stereo VU spine, glowing crossfader and club stunts.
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
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    channelStrip(.a)
                    GlassVUMeter(
                        leftLevel: viewModel.masterPeakLeft,
                        rightLevel: viewModel.masterPeakRight,
                        segmentCount: 22,
                        accentColor: theme.deckA
                    )
                    .frame(width: 28, height: 222)
                    .padding(.top, 4)
                    channelStrip(.b)
                }

                crossfaderDeck
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .liquidGlassCard(tint: theme.fxAccent.opacity(0.10), cornerRadius: 22, glowIntensity: 0.22)
        }
    }

    // MARK: - Compact 2-Row Channel Strip

    private func channelStrip(_ deck: DeckID) -> some View {
        let state = viewModel.deckState(deck)
        let p = state.params
        let accent = theme.accent(for: deck)
        let secondary = theme.secondary(for: deck)

        return VStack(spacing: 6) {
            Text(deck == .a ? "CH A" : "CH B")
                .font(.system(size: 9, weight: .black, design: .rounded))
                .tracking(1.0)
                .foregroundStyle(accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .liquidGlassPill(tint: accent.opacity(0.28), interactive: false)

            // Row 1: TRIM + FILTER
            HStack(spacing: 10) {
                GlassKnob(
                    title: "TRIM",
                    value: binding(deck, get: { $0.trimDB }, set: { $0.trimDB = $1 }),
                    range: -12...12, defaultValue: 0, isBipolar: true,
                    accentColor: accent, size: 36,
                    valueFormatter: { String(format: "%+.0f dB", $0) }
                )
                GlassKnob(
                    title: "FILTER",
                    value: binding(deck, get: { $0.filter }, set: { $0.filter = $1 }),
                    range: -1...1, defaultValue: 0, isBipolar: true,
                    accentColor: p.filter < 0 ? secondary : accent, size: 36
                )
            }

            // Row 2: 3-Band Isolator EQ Matrix
            HStack(spacing: 6) {
                knob(deck, title: "HI", get: { $0.eqHigh }, set: { $0.eqHigh = $1 },
                     killed: p.killHigh, accent: theme.deckB) {
                    viewModel.updateDeckParams(deck) { $0.killHigh.toggle() }
                }
                knob(deck, title: "MID", get: { $0.eqMid }, set: { $0.eqMid = $1 },
                     killed: p.killMid, accent: GlassPalette.emerald) {
                    viewModel.updateDeckParams(deck) { $0.killMid.toggle() }
                }
                knob(deck, title: "LOW", get: { $0.eqLow }, set: { $0.eqLow = $1 },
                     killed: p.killLow, accent: theme.deckA) {
                    viewModel.updateDeckParams(deck) { $0.killLow.toggle() }
                }
            }

            // CUE + Channel Fader
            Button {
                viewModel.updateDeckParams(deck) { $0.cueEnabled.toggle() }
            } label: {
                Text("🎧 CUE")
                    .font(.system(size: 9, weight: .black))
                    .foregroundStyle(p.cueEnabled ? .black : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .background(
                Capsule().fill(p.cueEnabled ? GlassPalette.amber : Color.clear)
            )
            .liquidGlassPill(tint: GlassPalette.amber.opacity(p.cueEnabled ? 0.85 : 0.16), interactive: true)
            .shadow(color: GlassPalette.amber.opacity(p.cueEnabled ? 0.75 : 0), radius: p.cueEnabled ? 8 : 0)

            channelFader(deck, value: p.channelFader, accent: accent, secondary: secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func knob(
        _ deck: DeckID, title: String,
        get: @escaping (DeckChannelParams) -> Float,
        set: @escaping (inout DeckChannelParams, Float) -> Void,
        killed: Bool, accent: Color, onKill: @escaping () -> Void
    ) -> some View {
        GlassKnob(
            title: title,
            value: binding(deck, get: get, set: set),
            range: 0...2, defaultValue: 1.0, isBipolar: true,
            accentColor: accent, size: 34,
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

    private func channelFader(_ deck: DeckID, value: Float, accent: Color, secondary: Color) -> some View {
        GeometryReader { geo in
            let height = max(1, geo.size.height)
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.black.opacity(0.45))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [secondary, accent],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )
                    .frame(height: max(4, height * CGFloat(value)))
                    .shadow(color: accent.opacity(0.65), radius: 5)
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(0.95))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(accent.opacity(0.85), lineWidth: 1)
                    )
                    .frame(width: geo.size.width + 10, height: 12)
                    .offset(y: -CGFloat(value) * (height - 12))
                    .shadow(color: accent.opacity(0.65), radius: 4)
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
        .frame(width: 20, height: 74)
        .help("Channel Fader \(deck.rawValue)")
    }

    // MARK: - Crossfader + Performance Stunt Strip

    private var crossfaderDeck: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                ForEach(CrossfaderCurve.allCases, id: \.self) { curve in
                    Button(curve.rawValue) {
                        viewModel.updateMasterParams { $0.crossfaderCurve = curve }
                    }
                    .font(.system(size: 9, weight: .black))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .liquidGlassPill(
                        tint: master.crossfaderCurve == curve ? theme.deckA.opacity(0.55) : .white.opacity(0.08),
                        interactive: true
                    )
                    .buttonStyle(.plain)
                }
                Spacer()
                Picker("Auto-Mix Duration", selection: $viewModel.autoTransitionDuration) {
                    Text("4s").tag(4.0)
                    Text("6s").tag(6.0)
                    Text("8s").tag(8.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 102)
            }

            crossfader

            if viewModel.isAutoTransitioning {
                ProgressView(value: min(1, max(0, viewModel.autoTransitionProgress)))
                    .tint(theme.fxAccent)
            }

            stuntStrip
        }
    }

    private var crossfader: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let thumbX = CGFloat((master.crossfader + 1) / 2) * width
            let activeColor = master.crossfader < -0.08
                ? theme.deckA
                : (master.crossfader > 0.08 ? theme.deckB : theme.fxAccent)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.black.opacity(0.45))
                    .frame(height: 10)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))

                HStack(spacing: 0) {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [theme.deckA, theme.deckASecondary.opacity(0.75)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .shadow(color: theme.deckA.opacity(master.crossfader <= 0.2 ? 0.65 : 0.2), radius: 5)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [theme.deckBSecondary.opacity(0.75), theme.deckB],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .shadow(color: theme.deckB.opacity(master.crossfader >= -0.2 ? 0.65 : 0.2), radius: 5)
                }
                .frame(height: 6)
                .padding(.horizontal, 2)

                Rectangle()
                    .fill(.white.opacity(0.65))
                    .frame(width: 1.5, height: 18)
                    .offset(x: width / 2)

                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(0.95))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(activeColor, lineWidth: 1.5)
                    )
                    .frame(width: 22, height: 26)
                    .offset(x: min(max(0, thumbX - 11), width - 22))
                    .shadow(color: activeColor.opacity(0.85), radius: 7)

                HStack {
                    Text("A").foregroundStyle(theme.deckA)
                    Spacer()
                    Text("B").foregroundStyle(theme.deckB)
                }
                .font(.system(size: 8.5, weight: .black))
                .offset(y: 17)
            }
            .frame(maxHeight: .infinity)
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
        .frame(height: 36)
        .help("Crossfader (double-click centers)")
    }

    private var stuntStrip: some View {
        HStack(spacing: 5) {
            Button {
                selectedStuntDeck = effectiveStuntDeck == .a ? .b : .a
            } label: {
                Text(effectiveStuntDeck.rawValue)
                    .font(.system(size: 9.5, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: theme.accent(for: effectiveStuntDeck).opacity(0.65), interactive: true)
            .help("Target Deck for Stunts (click to toggle A/B)")

            stuntButton("🔥 DROP", tint: theme.deckBSecondary) {
                viewModel.triggerBassDrop(effectiveStuntDeck)
            }
            stuntButton("🌀 ECHO", tint: theme.deckA) {
                viewModel.triggerEchoFreeze(effectiveStuntDeck)
            }
            stuntButton("⚡ BRAKE", tint: theme.deckB) {
                viewModel.triggerVinylBrake(effectiveStuntDeck)
            }

            Button {
                viewModel.triggerSmartAutoTransition()
            } label: {
                Text("✨ AUTO-MIX")
                    .font(.system(size: 9, weight: .black))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(
                tint: theme.fxAccent.opacity(viewModel.isAutoTransitioning ? 0.80 : 0.45),
                interactive: true
            )
            .shadow(color: theme.fxAccent.opacity(viewModel.isAutoTransitioning ? 0.85 : 0.3), radius: viewModel.isAutoTransitioning ? 9 : 3)
            .disabled(viewModel.isAutoTransitioning)
            .help("Smart Auto-Mix")
        }
    }

    private func stuntButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .black))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .liquidGlassPill(tint: tint.opacity(0.42), interactive: true)
        .shadow(color: tint.opacity(0.35), radius: 4)
    }
}
