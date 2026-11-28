import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: U3 (wave 2). The folded deck line the crate shows while browsing (crate plan §3 Browse,
// owner decision 2026-11-28): per deck play, name, time, BPM and key, SYNC; a mini crossfader between the two.
// FROZEN: `FoldedDeckLine(deck:viewModel:)`, `FoldedDecksBar(viewModel:)`, `FoldedDecksBar.height`.
// U5 places `FoldedDecksBar` under the waveforms in Browse.
//
// The fold animates with render-time transforms only (scale and opacity inside `visualEffect`, no relayout per
// frame): `.transition(.deckFoldLine)` on the bar and `.transition(.deckFoldDecks)` on the full decks; U5 wraps the
// state change in `withAnimation(.deckFold)`. Touches report through `noteDeckTouched` so the moves row follows.
// LIGHT RULE: the keys are keycaps (light only in the LED lens and the lit legend); nothing glows.

// MARK: - The bar

@MainActor
struct FoldedDecksBar: View {
    @ObservedObject var viewModel: StudioViewModel

    /// The bar's fixed height (one line).
    static let height: CGFloat = 40

    var body: some View {
        HStack(spacing: 8) {
            FoldedDeckLine(deck: .a, viewModel: viewModel)
            FoldedMiniCrossfader(viewModel: viewModel)
            FoldedDeckLine(deck: .b, viewModel: viewModel)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .hardwarePanel(tint: nil, cornerRadius: 14)
        .tutorialAnchor(.foldedDecks)
        .transition(.deckFoldLine)
    }
}

// MARK: - One deck's line

@MainActor
struct FoldedDeckLine: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    @State private var isDropTargeted = false

    private enum Piece: Hashable { case play, title, time, tempo, sync }

    /// Deck A reads left to right (play, name, time, BPM and key, SYNC); deck B is the mirror image, so both SYNC
    /// keys sit next to the crossfader between them.
    private var pieces: [Piece] {
        let order: [Piece] = [.play, .title, .time, .tempo, .sync]
        return deck == .a ? order : order.reversed()
    }

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var accent: Color { viewModel.colorTheme.accent(for: deck) }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(pieces, id: \.self) { piece in
                switch piece {
                case .play: playKey
                case .title: titleBlock
                case .time: FoldedDeckTime(deck: deck, viewModel: viewModel)
                case .tempo: tempoBlock
                case .sync: syncKey
                }
            }
        }
        .frame(height: FoldedDecksBar.height)
        .frame(maxWidth: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(accent.opacity(0.8), lineWidth: 1.5)
                    .padding(.vertical, 3)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: DeckDrop.types, isTargeted: $isDropTargeted) { providers in
            DeckDrop.handle(providers, on: deck, viewModel: viewModel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Deck \(deck.rawValue), folded")
    }

    // MARK: Pieces

    private var playKey: some View {
        let playing = state.isPlaying
        return Button {
            viewModel.togglePlayPause(deck)
            viewModel.noteDeckTouched(deck, kind: .transport)
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .bold))
                .ledLegend(StudioPalette.ledGreen, isOn: playing, offColor: Color.white.opacity(0.92))
                .offset(y: -1.5)
                .frame(width: 36, height: 28)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledGreen, pose: playing ? .latched : .rest, metrics: .small)
        .disabled(state.track == nil)
        .opacity(state.track == nil ? 0.5 : 1)
        .help(playing ? "Pause deck \(deck.rawValue)" : "Play deck \(deck.rawValue)")
        .accessibilityLabel(playing ? "Pause" : "Play")
    }

    private var titleBlock: some View {
        let text = lineText(at: nil)
        let mirrored = deck == .b
        return HStack(spacing: 7) {
            if mirrored {
                Spacer(minLength: 0)
                nameText(text)
                deckTag
            } else {
                deckTag
                nameText(text)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity)
        .layoutPriority(0)
    }

    private var deckTag: some View {
        HStack(spacing: 5) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text("DECK \(deck.rawValue)")
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .tracking(0.5)
                .foregroundStyle(Color.white.opacity(0.92))
                .fixedSize()
        }
    }

    private func nameText(_ text: FoldedDeckLineText) -> some View {
        Text(text.name)
            .font(.system(size: 12.5, weight: text.hasTrack ? .semibold : .regular))
            .foregroundStyle(text.hasTrack ? Color.white.opacity(0.95) : Color.white.opacity(0.45))
            .lineLimit(1)
            .truncationMode(.tail)
            .help(text.hasTrack ? text.name : "Drop a song here, or load one from the crate")
    }

    private var tempoBlock: some View {
        let text = lineText(at: nil)
        let key = viewModel.deckAnalysis[deck]?.key
        let verdict = viewModel.deckKeyVerdict(deck)
        let bpm = Text(text.bpm)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.72))
            .lineLimit(1)
            .fixedSize()
        let keyBadge = HStack(spacing: 4) {
            if let camelot = text.key {
                HarmonicKeyLED(verdict: verdict, size: 5.5)
                Text(camelot)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity((key?.confidence ?? 1) >= HarmonicBadge.minimumKeyConfidence ? 0.92 : 0.6))
                    .fixedSize()
            }
        }
        .help(key.map { k in
            verdict.map { "\($0.text) (key \(k.camelot), \(k.displayName))" } ?? "Key \(k.camelot) (\(k.displayName))"
        } ?? "")
        return HStack(spacing: 8) {
            if deck == .a { bpm; keyBadge } else { keyBadge; bpm }
        }
        .fixedSize()
    }

    private var syncKey: some View {
        Button {
            viewModel.syncTempo(deck)
            viewModel.noteDeckTouched(deck, kind: .tempo)
        } label: {
            Text("SYNC")
                .font(.system(size: 10, weight: .black, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.9))
                .offset(y: -1.5)
                .frame(width: 46, height: 28)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledBlue, pose: .rest, metrics: .small)
        .disabled(state.track == nil)
        .opacity(state.track == nil ? 0.5 : 1)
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
        .help("Match deck \(deck.rawValue)'s tempo to the other deck. Mode: \(StudioViewModel.syncModeSummary(viewModel.settings.syncMode)). Right-click to change the mode.")
    }

    // MARK: Text

    /// The line's text; `live` supplies the playhead (nil = the deck's published state).
    private func lineText(at live: (currentTime: Double, duration: Double)?) -> FoldedDeckLineText {
        FoldedDeckLineText.make(
            title: state.track?.title,
            currentTime: live?.currentTime ?? state.currentTime,
            duration: live?.duration ?? state.duration,
            bpm: state.displayBPM,
            keyCamelot: viewModel.deckAnalysis[deck]?.key?.camelot
        )
    }
}

// MARK: - Time (the only part that follows the playhead)

/// "1:41 −0:35". Reads the telemetry directly twice a second while the deck plays, so only this small view updates.
@MainActor
private struct FoldedDeckTime: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        if viewModel.deckState(deck).isPlaying {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in content }
        } else {
            content
        }
    }

    private var content: some View {
        let state = viewModel.deckState(deck)
        let live = viewModel.telemetry.playhead(for: deck)
        let hasLive = live.currentTime > 0 || live.duration > 0
        let text = FoldedDeckLineText.make(
            title: state.track?.title,
            currentTime: hasLive ? live.currentTime : state.currentTime,
            duration: live.duration > 0 ? live.duration : state.duration,
            bpm: nil,
            keyCamelot: nil
        )
        return HStack(spacing: 6) {
            Text(state.track == nil ? "—:——" : text.elapsed)
                .foregroundStyle(Color.white.opacity(0.92))
            Text(state.track == nil ? "" : text.remaining)
                .foregroundStyle(Color.white.opacity(0.5))
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - The mini crossfader between the two lines

@MainActor
private struct FoldedMiniCrossfader: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        TransitionVisualReader(model: viewModel.transitionVisual) { visual in
            HardwareLinearFader(
                orientation: .horizontal,
                value: visual?.crossfader ?? viewModel.masterParams.crossfader,
                range: -1...1,
                defaultValue: 0,
                enableCenterDetent: true,
                glideSeconds: visual == nil ? 0 : StudioViewModel.transitionVisualInterval
            ) { newPosition, isFinal in
                viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.crossfader = newPosition }
            }
        }
        .frame(width: 112, height: 28)
        .help("Crossfader (double-click centers)")
        .accessibilityLabel("Crossfader")
        .tutorialAnchor(.crossfader)
    }
}

// MARK: - The fold (render-time transforms)

/// Folded-line state for a 0…1 fold progress (0 = full decks, 1 = folded line).
private struct DeckFoldLineEffect: ViewModifier {
    var progress: Double

    func body(content: Content) -> some View {
        let frame = DeckFoldMath.frame(progress: progress)
        content.visualEffect { view, _ in
            view
                .scaleEffect(x: 1, y: frame.lineScaleY, anchor: .top)
                .opacity(frame.lineOpacity)
        }
    }
}

/// Full-decks state for the same progress.
private struct DeckFoldDecksEffect: ViewModifier {
    var progress: Double

    func body(content: Content) -> some View {
        let frame = DeckFoldMath.frame(progress: progress)
        content.visualEffect { view, _ in
            view
                .scaleEffect(x: 1, y: frame.deckScaleY, anchor: .top)
                .opacity(frame.deckOpacity)
        }
    }
}

extension AnyTransition {
    /// The folded bar growing in from its top edge (and flattening out on the way back).
    static var deckFoldLine: AnyTransition {
        .modifier(active: DeckFoldLineEffect(progress: 0), identity: DeckFoldLineEffect(progress: 1))
    }

    /// The full decks flattening toward their top edge while they fade.
    static var deckFoldDecks: AnyTransition {
        .modifier(active: DeckFoldDecksEffect(progress: 1), identity: DeckFoldDecksEffect(progress: 0))
    }
}

extension Animation {
    /// The fold's timing: `withAnimation(.deckFold) { … }` around the browse state change.
    static var deckFold: Animation { .easeInOut(duration: DeckFoldMath.duration) }
}

extension View {
    /// Drives the decks' fold from a 0…1 progress (for a parent that animates the value itself).
    func deckFold(progress: Double) -> some View { modifier(DeckFoldDecksEffect(progress: progress)) }
}
