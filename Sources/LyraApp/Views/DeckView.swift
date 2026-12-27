import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// One deck: the song (its picture on the platter, title, key, time and tempo), Play, Match speed and the whole song as a
/// strip. What belongs to performing (saved spots, sounds, moves, effects, speed, loudness) waits in a drawer.
@MainActor
public struct DeckView: View {
    public let deck: DeckID
    @ObservedObject public var viewModel: StudioViewModel
    @ObservedObject private var console: ConsoleModel
    @ObservedObject private var stage: WaveformStageModel

    @State private var isDropTargeted = false
    @State private var artwork: DeckArtwork?
    @State private var isEffectMenuOpen = false
    @State private var effectMenuTab: DeckEffectMenu.Tab = .effects

    private static let platterSize: CGFloat = 76
    private static let keyHeight: CGFloat = 46
    private static let cornerRadius: CGFloat = 18

    public init(deck: DeckID, viewModel: StudioViewModel) {
        self.deck = deck
        self.viewModel = viewModel
        console = viewModel.console
        stage = viewModel.waveformStage
    }

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var accent: Color { viewModel.colorTheme.accent(for: deck) }
    private var reader: StageDeckReader { StageDeckReader(viewModel: viewModel, stage: stage) }
    private var isDrawerOpen: Bool { console.openDrawers.contains(deck) }
    private var isOnAir: Bool { state.isPlaying && viewModel.isDeckOnAir(deck) }
    private var hasSong: Bool { reader.hasSong(deck) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            songRow
            transportRow
            VStack(spacing: 8) {
                DrawerKey(title: ConsoleWords.effectsAndSounds, isOpen: isDrawerOpen,
                          note: state.params.fxEnabled ? "\(state.params.fxMode.rawValue) on" : nil,
                          hint: ConsoleHints.drawer(isOpen: isDrawerOpen)) {
                    viewModel.setDeckDrawer(deck, open: !isDrawerOpen)
                }
                .accessibilityLabel("\(ConsoleWords.effectsAndSounds), deck \(deck.rawValue)")
                .tutorialAnchorIf(!isDrawerOpen, .deckFX(deck))
                if isDrawerOpen {
                    DeckDrawer(deck: deck, viewModel: viewModel, isEffectMenuOpen: $isEffectMenuOpen, effectMenuTab: $effectMenuTab)
                }
            }
        }
        .padding(14)
        .background(backdrop)
        .hardwarePanel(tint: nil, cornerRadius: Self.cornerRadius)
        .tutorialAnchor(.deckCard(deck))
        .overlay { if isDropTargeted { dropHint } }
        .onDrop(of: DeckDrop.types, isTargeted: $isDropTargeted) { providers in
            DeckDrop.handle(providers, on: deck, viewModel: viewModel)
        }
        .task(id: "\(state.track?.id ?? "")|\(state.track?.artworkURL ?? "")") {
            artwork = nil
            guard let track = state.track else { return }
            let loaded = await DeckArtwork.load(for: track)
            if !Task.isCancelled { artwork = loaded }
        }
        #if DEBUG || LYRA_DEV_HOOKS
        .task {
            guard deck == .a, ConsoleQAHooks.opensEffectMenu else { return }
            try? await Task.sleep(for: .seconds(3))
            isEffectMenuOpen = true
        }
        #endif
        // The XY pad lesson asks for the pad, which is in the effect menu, which is in the drawer.
        .onChange(of: viewModel.tutorialXYPadDecks.contains(deck)) { _, showPad in
            effectMenuTab = showPad ? .xyPad : .effects
            guard showPad, !isDrawerOpen else {
                isEffectMenuOpen = showPad
                return
            }
            viewModel.setDeckDrawer(deck, open: true, remember: false)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))   // the key must be on screen before its menu can open
                isEffectMenuOpen = viewModel.tutorialXYPadDecks.contains(deck)
            }
        }
    }

    // MARK: - The song

    private var songRow: some View {
        HStack(alignment: .center, spacing: 14) {
            platter
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(hasSong ? (state.track?.title ?? "Untitled") : "No song")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(hasSong ? 1 : 0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    DeckClock(viewModel: viewModel, deck: deck, isLoaded: hasSong, duration: reader.duration(deck), shows: .elapsed)
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    secondLine.frame(maxWidth: .infinity, alignment: .leading)
                    DeckClock(viewModel: viewModel, deck: deck, isLoaded: hasSong, duration: reader.duration(deck), shows: .remaining)
                }
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 6) {
                        keyTag
                        if isNextUp { nextTag }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    DeckBPMControl(deck: deck, viewModel: viewModel)
                }
            }
            .lineLimit(1)
        }
        .frame(height: Self.platterSize)
        .help(songHelp)
    }

    private var songHelp: String {
        guard hasSong, let track = state.track else { return "" }
        let source: String
        switch track.source {
        case .youtubeMusic: source = StreamingService.youtubeMusic.displayName
        case .stream(let service, _, _): source = service.displayName
        case .localFile: source = "A file on this Mac"
        default: source = ""
        }
        return [track.title, track.artist, track.album ?? "", source].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The artist; a problem with the song's service; or, on an empty deck, how to load one.
    @ViewBuilder
    private var secondLine: some View {
        if let problem = viewModel.deckAdapterStatus[deck] {
            Label(problem.short, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(StudioPalette.amber)
                .help(problem.text)
        } else if hasSong, !state.isLocalMode, state.duration <= 0 {   // only the song itself says how long it is
            DeckOpeningLine(viewModel: viewModel, deck: deck, artist: state.track?.artist ?? "", isPlaying: state.isPlaying)
                .id(state.track?.id)
        } else {
            Text(hasSong ? (state.track?.artist ?? "") : "Press \(deck.rawValue) on a song, or drop one here")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(hasSong ? 0.72 : 0.5))
        }
    }

    private var platter: some View {
        SmoothPlatterView(
            deck: deck,
            telemetry: viewModel.telemetry,
            artworkImage: artwork?.picture,
            isPlaying: state.isPlaying,
            playbackRate: state.playbackRate,
            accentColor: NSColor(accent),
            diameter: Self.platterSize,
            onScrubDeltaSeconds: { [weak viewModel] delta in
                guard let viewModel else { return }
                let live = viewModel.telemetry.playhead(for: deck)
                let state = viewModel.deckState(deck)
                let position = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : state.currentTime
                let length = live.duration > 0 ? live.duration : state.duration
                viewModel.pushSong(deck, to: min(length > 0 ? length : .greatestFiniteMagnitude, position + delta))
            }
        )
        .frame(width: Self.platterSize, height: Self.platterSize)
        .tutorialAnchor(.deckPlatter(deck))
        .contextMenu { mixPointItems }
        .hint(hasSong ? ConsoleHints.platter : "")
        .accessibilityLabel("Platter, deck \(deck.rawValue)")
        .overlay(alignment: .topLeading) { deckLetter }
    }

    /// "A" in the deck's colour: filled while the audience hears this deck.
    private var deckLetter: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Text(deck.rawValue)
            .font(.system(size: 13, weight: .heavy, design: .rounded))
            .foregroundStyle(isOnAir ? Color.black.opacity(0.85) : accent)
            .frame(width: 22, height: 22)
            .background(isOnAir ? accent : HardwareSurface.panelMid, in: shape)
            .overlay { shape.strokeBorder(isOnAir ? Color.white.opacity(0.35) : accent.opacity(0.55), lineWidth: 1) }
            .offset(x: -5, y: -5)
            .allowsHitTesting(false)
            .accessibilityLabel("Deck \(deck.rawValue)" + (isOnAir ? ", on air" : ""))
    }

    /// The song's key and how it sits with the song that is playing: "● 8A fits". Cached state only.
    @ViewBuilder
    private var keyTag: some View {
        if let key = viewModel.deckAnalysis[deck]?.key {
            let isSure = key.confidence >= HarmonicBadge.minimumKeyConfidence
            let verdict = viewModel.deckKeyVerdict(deck)
            HStack(spacing: 5) {
                HarmonicKeyLED(verdict: verdict)
                Text(ConsoleWords.songKey(key.camelot, verdict: verdict))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(isSure ? 0.9 : 0.6))
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .hardwarePill(tint: nil, interactive: false)
            .fixedSize()
            .hint(ConsoleHints.songKey(ConsoleWords.keyName(key), isSure: isSure, verdict))
        }
    }

    /// The AI DJ plays this deck's song next.
    private var isNextUp: Bool {
        if let preview = viewModel.autopilotReadoutPreview { return preview.nextDeck == deck }
        guard viewModel.autopilotIsEnabled, let next = viewModel.autopilotNextTrackID, let song = state.track?.id else { return false }
        return next == song && !viewModel.isDeckOnAir(deck)
    }

    private var nextTag: some View {
        HStack(spacing: 5) {
            HardwareLED(color: StudioPalette.ledAmber, isOn: true, width: 6, height: 6).frame(width: 6, height: 6)
            Text("Next")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.9))
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .hardwarePill(tint: nil, interactive: false)
        .fixedSize()
        .help("The AI DJ plays this song next")
    }

    // MARK: - Play, Match speed and the song strip

    private var transportRow: some View {
        HStack(spacing: 10) {
            Button { viewModel.togglePlayPause(deck) } label: {
                keyFace(ConsoleWords.playKey(isPlaying: state.isPlaying), symbol: state.isPlaying ? "pause.fill" : "play.fill",
                        light: StudioPalette.ledGreen, isOn: state.isPlaying)
                    .frame(width: 68, height: Self.keyHeight)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardwareKeycap(led: StudioPalette.ledGreen, pose: state.isPlaying ? .latched : .rest)
            .disabled(!hasSong)
            .hint(ConsoleHints.play(deck, isPlaying: state.isPlaying, hasSong: hasSong))
            .accessibilityLabel(ConsoleWords.playKey(isPlaying: state.isPlaying) + " deck \(deck.rawValue)")
            .tutorialAnchor(.deckPlay(deck))

            Button { viewModel.syncTempo(deck) } label: {
                keyFace(ConsoleWords.matchSpeed, symbol: "speedometer", light: StudioPalette.ledBlue, isOn: viewModel.speedsMatch)
                    .frame(width: 88, height: Self.keyHeight)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardwareKeycap(led: StudioPalette.ledBlue, pose: .rest, isLit: viewModel.speedsMatch)
            .disabled(!hasSong)
            .contextMenu { MatchSpeedMenu(viewModel: viewModel) }
            .hint(ConsoleHints.matchSpeed(deck, isMatched: viewModel.speedsMatch))
            .accessibilityLabel(ConsoleWords.matchSpeed + ", deck \(deck.rawValue)")
            .accessibilityValue(viewModel.speedsMatch ? "both songs play at the same speed" : "")
            .tutorialAnchor(.deckSync(deck))

            StageOverviewCard(input: reader.overview(deck), telemetry: viewModel.telemetry) { [weak viewModel] seconds in
                viewModel?.moveSong(deck, to: seconds)
            }
            .frame(maxWidth: .infinity)
            .contextMenu { mixPointItems }
            .hint(hasSong ? ConsoleHints.songStrip(isWaiting: viewModel.isNextInMix(deck)) : "", tooltip: false)
            .tutorialAnchor(.deckMixPoints(deck))
        }
        .frame(height: Self.keyHeight)
    }

    /// A key's face: a picture and the word for it.
    private func keyFace(_ title: String, symbol: String, light: Color, isOn: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(height: 16)
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .ledLegend(light, isOn: isOn, offColor: Color.white.opacity(0.92))
        .offset(y: -3)
    }

    /// Where the AI DJ and Mix now come in and go out.
    @ViewBuilder
    private var mixPointItems: some View {
        Button(ConsoleWords.MixPlace.start.menuTitle) { viewModel.setMixPointHere(deck, .mixIn) }.disabled(!hasSong)
        Button(ConsoleWords.MixPlace.leave.menuTitle) { viewModel.setMixPointHere(deck, .mixOut) }.disabled(!hasSong)
        Button(ConsoleWords.MixPlace.automatic.menuTitle) { viewModel.clearMixPoints(deck) }.disabled(!viewModel.hasOwnMixPlace(deck))
        if let range = state.songRange, !range.isEmpty {
            Divider()
            if let start = range.mixInSeconds { Text("Mixes start it at \(StudioViewModel.formatMixPoint(start))") }
            if let leave = range.mixOutSeconds { Text("Mixes leave it at \(StudioViewModel.formatMixPoint(leave))") }
        }
    }

    // MARK: - The card

    private var backdrop: some View {
        Color.clear
            .overlay {
                if let blurred = artwork?.backdrop {
                    Image(nsImage: blurred)
                        .resizable()
                        .scaledToFill()
                        .opacity(state.isPlaying ? 0.24 : 0.16)
                }
            }
            .overlay { Color.black.opacity(0.36) }
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .allowsHitTesting(false)
    }

    private var dropHint: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return ZStack {
            shape.fill(Color.black.opacity(0.45))
            shape.strokeBorder(accent.opacity(0.8), lineWidth: 1.5)
            Label("Load on deck \(deck.rawValue)", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

/// The deck's clock: reads the playhead four times a second, without redrawing the deck. It also runs while the song is
/// paused, so it follows a drag on the platter or the waveform. The view model is not observed here: everything that
/// must rebuild the clock (`isLoaded`, `duration`) is a parameter.
@MainActor
private struct DeckClock: View {
    enum Part { case elapsed, remaining }

    let viewModel: StudioViewModel
    let deck: DeckID
    let isLoaded: Bool
    let duration: Double
    let shows: Part

    var body: some View {
        if isLoaded {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in text }
        } else {
            text
        }
    }

    private var text: some View {
        let live = viewModel.telemetry.playhead(for: deck)
        let state = viewModel.deckState(deck)
        let position = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : state.currentTime
        let length = max(duration, live.duration)
        return Group {
            switch shows {
            case .elapsed:
                Text(DeckView.format(position))
                    .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(length > 0 || position > 0 ? 1 : 0.4))
                    .accessibilityLabel("Played")
                    .accessibilityValue(DeckView.format(position))
            case .remaining:
                Text(length > 0 ? "\u{2212}" + DeckView.format(max(0, length - position)) : " ")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.6))
                    .accessibilityLabel("Left")
                    .accessibilityValue(length > 0 ? DeckView.format(max(0, length - position)) : "unknown")
            }
        }
        .fixedSize()
    }
}

/// Under the title of a streamed song that is not on yet: the artist at first, and what it waits for when it takes longer.
private struct DeckOpeningLine: View {
    let viewModel: StudioViewModel
    let deck: DeckID
    let artist: String
    let isPlaying: Bool
    @State private var line: String?

    var body: some View {
        Text(line ?? artist)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.72))
            .hint(line == nil ? "" : ConsoleHints.opening)
            .task(id: isPlaying) {
                line = nil
                var isAdvertHeard = false
                try? await Task.sleep(for: .seconds(2.5))
                while !Task.isCancelled {
                    let meter = viewModel.telemetry.meter(for: deck)
                    // An advert has silent moments too.
                    isAdvertHeard = isAdvertHeard || (isPlaying && max(meter.peakLeft, meter.peakRight) > 0.003)
                    line = ConsoleWords.opening(isAdvertHeard: isAdvertHeard)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }
}
