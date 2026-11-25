import SwiftUI
import GlassDeckCore
import GlassDeckDSP

/// Central mixer: dual channel strips, VU spine, crossfader and Smart Auto-Mix.
@MainActor
public struct MixerCenterView: View {
    @ObservedObject public var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var master: MasterMixerParams { viewModel.masterParams }

    public var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    channelStrip(.a)
                    GlassVUMeter(
                        leftLevel: viewModel.masterPeakLeft,
                        rightLevel: viewModel.masterPeakRight,
                        segmentCount: 24,
                        accentColor: .green
                    )
                    .frame(width: 34)
                    channelStrip(.b)
                }
                crossfaderDeck
            }
            .padding(14)
            .liquidGlassCard(tint: .white.opacity(0.06), cornerRadius: 24)
        }
    }

    // MARK: - Channel strip

    private func channelStrip(_ deck: DeckID) -> some View {
        let state = viewModel.deckState(deck)
        let p = state.params
        let accent: Color = GlassPalette.accent(for: deck)
        return VStack(spacing: 8) {
            Text(deck == .a ? "CH A" : "CH B")
                .font(.system(size: 9, weight: .black)).foregroundStyle(.secondary)

            GlassKnob(
                title: "TRIM",
                value: binding(deck, get: { $0.trimDB }, set: { $0.trimDB = $1 }),
                range: -12...12, defaultValue: 0, isBipolar: true,
                accentColor: accent, size: 46,
                valueFormatter: { String(format: "%+.0f dB", $0) }
            )
            knob(deck, title: "HI", get: { $0.eqHigh }, set: { $0.eqHigh = $1 },
                 killed: p.killHigh, accent: .pink) { viewModel.updateDeckParams(deck) { $0.killHigh.toggle() } }
            knob(deck, title: "MID", get: { $0.eqMid }, set: { $0.eqMid = $1 },
                 killed: p.killMid, accent: .green) { viewModel.updateDeckParams(deck) { $0.killMid.toggle() } }
            knob(deck, title: "LOW", get: { $0.eqLow }, set: { $0.eqLow = $1 },
                 killed: p.killLow, accent: .blue) { viewModel.updateDeckParams(deck) { $0.killLow.toggle() } }

            GlassKnob(
                title: "FILTER",
                value: binding(deck, get: { $0.filter }, set: { $0.filter = $1 }),
                range: -1...1, defaultValue: 0, isBipolar: true,
                accentColor: p.filter < 0 ? GlassPalette.amber : .cyan, size: 52
            )

            Button {
                viewModel.updateDeckParams(deck) { $0.cueEnabled.toggle() }
            } label: {
                Text("🎧 CUE").font(.system(size: 10, weight: .black))
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.yellow.opacity(p.cueEnabled ? 0.65 : 0.12)).interactive(), in: Capsule())
            .shadow(color: .yellow.opacity(p.cueEnabled ? 0.7 : 0), radius: p.cueEnabled ? 9 : 0)

            channelFader(deck, value: p.channelFader, accent: accent)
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
            accentColor: accent, size: 46,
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
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.10))
                Capsule().fill(accent.opacity(0.55))
                    .frame(height: max(4, geo.size.height * CGFloat(value)))
                RoundedRectangle(cornerRadius: 6)
                    .fill(.white.opacity(0.85))
                    .frame(width: geo.size.width + 10, height: 14)
                    .offset(y: -CGFloat(value) * (geo.size.height - 14))
                    .shadow(radius: 3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let ratio = Float(1 - min(1, max(0, drag.location.y / max(1, geo.size.height))))
                    viewModel.updateDeckParams(deck) { $0.channelFader = ratio }
                }
            )
        }
        .frame(width: 22, height: 92)
        .help("Channel Fader \(deck.rawValue)")
    }

    // MARK: - Crossfader deck

    private var crossfaderDeck: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(CrossfaderCurve.allCases, id: \.self) { curve in
                    Button(curve.rawValue) {
                        viewModel.updateMasterParams { $0.crossfaderCurve = curve }
                    }
                    .font(.system(size: 10, weight: .black))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .liquidGlassPill(
                        tint: master.crossfaderCurve == curve ? Color.cyan.opacity(0.45) : .white.opacity(0.08),
                        interactive: true
                    )
                    .buttonStyle(.plain)
                }
                Spacer()
                Picker("Auto-Mix Duration", selection: $viewModel.autoTransitionDuration) {
                    Text("4s").tag(4.0); Text("6s").tag(6.0); Text("8s").tag(8.0)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 112)
            }

            crossfader

            if viewModel.isAutoTransitioning {
                ProgressView(value: min(1, max(0, viewModel.autoTransitionProgress)))
                    .tint(.purple)
            }

            Button {
                viewModel.triggerSmartAutoTransition()
            } label: {
                Label("Smart Auto-Mix", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .black))
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.purple.opacity(viewModel.isAutoTransitioning ? 0.65 : 0.35)).interactive(), in: Capsule())
            .shadow(color: .purple.opacity(0.6), radius: viewModel.isAutoTransitioning ? 10 : 0)
            .disabled(viewModel.isAutoTransitioning)
        }
    }

    private var crossfader: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let thumbX = CGFloat((master.crossfader + 1) / 2) * width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.10)).frame(height: 10)
                HStack(spacing: 0) {
                    Capsule().fill(Color.cyan.opacity(0.55))
                    Capsule().fill(Color.orange.opacity(0.55))
                }
                .frame(height: 6).padding(.horizontal, 2)
                Rectangle().fill(.white.opacity(0.5)).frame(width: 1, height: 18)
                    .offset(x: width / 2)
                RoundedRectangle(cornerRadius: 10)
                    .fill(.white.opacity(0.9))
                    .frame(width: 22, height: 30)
                    .offset(x: min(max(0, thumbX - 11), width - 22))
                    .shadow(color: .white.opacity(0.5), radius: 5)
                HStack { Text("A"); Spacer(); Text("B") }
                    .font(.system(size: 9, weight: .black)).foregroundStyle(.secondary)
                    .offset(y: 22)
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
        .frame(height: 44)
        .help("Crossfader (double-click centers)")
    }
}
