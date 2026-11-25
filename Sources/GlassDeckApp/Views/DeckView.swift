import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GlassDeckCore
import GlassDeckDSP

/// Sleek Liquid Glass deck card for Deck A or Deck B.
@MainActor
public struct DeckView: View {
    public let deck: DeckID
    @ObservedObject public var viewModel: StudioViewModel

    public init(deck: DeckID, viewModel: StudioViewModel) {
        self.deck = deck
        self.viewModel = viewModel
    }

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var accent: Color { GlassPalette.accent(for: deck) }
    private var params: DeckChannelParams { state.params }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            platter
            transport
            fxStrip
        }
        .padding(14)
        .liquidGlassCard(tint: accent.opacity(0.14), cornerRadius: 24)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(deck.displayName)
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .liquidGlassPill(tint: accent.opacity(0.35), interactive: false)
                sourcePill
                Spacer()
                Button { openLocalPanel() } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .help("Load Local Audio File")
                Button { viewModel.toggleAgentWindow(deck) } label: {
                    Image(systemName: "safari")
                }
                .help("Show/Hide YT Agent Window")
            }
            .buttonStyle(.plain)

            Text(state.track?.title.isEmpty == false ? (state.track?.title ?? "") : "No Track Loaded")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .lineLimit(1).truncationMode(.tail)
            Text(state.track?.artist.isEmpty == false ? (state.track?.artist ?? "") : "Drop a file or load from YouTube Music")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
        }
    }

    @ViewBuilder
    private var sourcePill: some View {
        switch state.track?.source {
        case .youtubeMusic:
            HStack(spacing: 5) {
                Circle().fill(.green).frame(width: 6, height: 6)
                    .shadow(color: .green, radius: 4)
                Text("YT LIVE").font(.system(size: 9, weight: .black))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .liquidGlassPill(tint: .green.opacity(0.25), interactive: false)
        case .localFile:
            Text("LOCAL HI-RES").font(.system(size: 9, weight: .black))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .liquidGlassPill(tint: .purple.opacity(0.25), interactive: false)
        default:
            Text("EMPTY").font(.system(size: 9, weight: .black))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .liquidGlassPill(tint: .white.opacity(0.08), interactive: false)
        }
    }

    // MARK: - Kinetic Glass Platter

    private var platter: some View {
        HStack(spacing: 14) {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !state.isPlaying)) { context in
                let angle = state.isPlaying
                    ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 360) * 40
                    : 0
                ZStack {
                    Circle().fill(.white.opacity(0.06))
                    Circle().strokeBorder(accent.opacity(0.35), lineWidth: 1)
                    ForEach(0..<5, id: \.self) { ring in
                        Circle()
                            .strokeBorder(.white.opacity(0.10), lineWidth: 1)
                            .padding(CGFloat(ring) * 7 + 4)
                    }
                    if let urlString = state.track?.artworkURL, let url = URL(string: urlString) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "music.note").foregroundStyle(.secondary)
                        }
                        .frame(width: 74, height: 74)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                            .frame(width: 74, height: 74)
                    }
                    Circle().fill(.black.opacity(0.55)).frame(width: 44, height: 44)
                    VStack(spacing: 1) {
                        Text(Self.format(state.currentTime))
                        Text("-\(Self.format(max(0, state.duration - state.currentTime)))")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                }
                .frame(width: 118, height: 118)
                .rotationEffect(.degrees(angle))
                .shadow(color: accent.opacity(state.isPlaying ? 0.45 : 0.1), radius: state.isPlaying ? 14 : 4)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(state.displayBPM > 0 ? String(format: "%.1f BPM", state.displayBPM) : "— BPM")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .liquidGlassPill(tint: accent.opacity(0.22), interactive: false)
                    Button("TAP") { viewModel.tapBPM(deck) }
                        .font(.system(size: 10, weight: .black))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .liquidGlassPill(tint: .white.opacity(0.10), interactive: true)
                        .buttonStyle(.plain)
                }
                Text("TEMPO  \(String(format: "%.3fx", state.playbackRate))")
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { state.playbackRate },
                        set: { viewModel.setPlaybackRate(deck, rate: $0) }
                    ),
                    in: 0.85...1.15, step: 0.001
                )
                .tint(accent)
                .onTapGesture(count: 2) { viewModel.setPlaybackRate(deck, rate: 1.0) }
                .help("Tempo (double-click resets to 1.0x)")
                ProgressView(value: min(1, max(0, state.duration > 0 ? state.currentTime / state.duration : 0)))
                    .tint(accent)
            }
        }
    }

    // MARK: - Transport + Hot Cues

    private var transport: some View {
        HStack(spacing: 8) {
            Button { viewModel.togglePlayPause(deck) } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .black))
                    .frame(width: 46, height: 38)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(accent.opacity(state.isPlaying ? 0.55 : 0.30)).interactive(), in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: accent.opacity(state.isPlaying ? 0.6 : 0), radius: state.isPlaying ? 10 : 0)
            .help(state.isPlaying ? "Pause" : "Play")

            Button("CUE") { viewModel.cueReturn(deck) }
                .font(.system(size: 11, weight: .black))
                .frame(width: 44, height: 38)
                .glassEffect(.regular.tint(.yellow.opacity(0.30)).interactive(), in: RoundedRectangle(cornerRadius: 14))
                .buttonStyle(.plain)

            ForEach(0..<4, id: \.self) { slot in hotCuePad(slot) }
        }
    }

    private func hotCuePad(_ slot: Int) -> some View {
        let cue = state.hotCues[slot]
        let colors: [Color] = [.cyan, .green, .orange, .pink]
        return Button { viewModel.triggerHotCue(deck, slot: slot) } label: {
            VStack(spacing: 1) {
                Text("\(slot + 1)").font(.system(size: 11, weight: .black))
                Text(cue.map { Self.format($0.positionSeconds) } ?? "--:--")
                    .font(.system(size: 7, weight: .bold, design: .monospaced))
            }
            .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(colors[slot].opacity(cue == nil ? 0.12 : 0.45)).interactive(),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .shadow(color: colors[slot].opacity(cue == nil ? 0 : 0.5), radius: cue == nil ? 0 : 7)
        .contextMenu {
            Button("Clear Hot Cue \(slot + 1)", role: .destructive) {
                viewModel.clearHotCue(deck, slot: slot)
            }
            .disabled(cue == nil)
        }
        .help(cue == nil ? "Set Hot Cue \(slot + 1)" : "Jump to Hot Cue \(slot + 1)")
    }

    // MARK: - FX Strip

    private var fxStrip: some View {
        HStack(spacing: 10) {
            Picker("FX", selection: Binding(
                get: { params.fxMode },
                set: { newMode in viewModel.updateDeckParams(deck) { $0.fxMode = newMode } }
            )) {
                ForEach(DeckFXMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.menu).labelsHidden().frame(width: 104)

            GlassKnob(
                title: "WET",
                value: Binding(
                    get: { params.fxWet },
                    set: { newValue in viewModel.updateDeckParams(deck) { $0.fxWet = newValue } }
                ),
                range: 0...1, defaultValue: 0.35, isBipolar: false,
                accentColor: .purple, size: 44
            )

            HStack(spacing: 4) {
                ForEach([(0.5, "½"), (0.75, "¾"), (1.0, "1")], id: \.0) { fraction, label in
                    Button(label) {
                        viewModel.updateDeckParams(deck) { $0.fxBeatFraction = fraction }
                    }
                    .font(.system(size: 10, weight: .black))
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .liquidGlassPill(
                        tint: params.fxBeatFraction == fraction ? Color.purple.opacity(0.45) : .white.opacity(0.08),
                        interactive: true
                    )
                    .buttonStyle(.plain)
                }
            }

            Spacer()
            Button(params.fxEnabled ? "FX ON" : "FX") {
                viewModel.updateDeckParams(deck) { $0.fxEnabled.toggle() }
            }
            .font(.system(size: 10, weight: .black))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glassEffect(
                .regular.tint(.purple.opacity(params.fxEnabled ? 0.65 : 0.15)).interactive(),
                in: Capsule()
            )
            .buttonStyle(.plain)
            .shadow(color: .purple.opacity(params.fxEnabled ? 0.7 : 0), radius: params.fxEnabled ? 10 : 0)
        }
        .padding(.top, 2)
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
