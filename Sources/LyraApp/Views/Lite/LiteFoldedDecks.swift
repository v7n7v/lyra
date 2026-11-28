import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: L1 (wave 3). The Lite console's folded decks (owner decision 2026-11-28: while the crate is open
// the decks fold into one line). Same bar as the Advanced console's (40 pt, play key, name, time, tempo and key) without
// SYNC, which Lite has no key for; a mini crossfader sits between the two lines. A song dragged from the crate onto a
// line loads on that deck.
// LIGHT RULE: the keys are keycaps; light stays in the LED lens and the lit legend.

@MainActor
struct LiteFoldedDecks: View {
    @ObservedObject var viewModel: StudioViewModel

    static let height = CGFloat(LiteCrateLayout.foldedBarHeight)

    var body: some View {
        HStack(spacing: 8) {
            LiteFoldedDeckLine(deck: .a, viewModel: viewModel)
            LiteFoldedCrossfader(viewModel: viewModel)
            LiteFoldedDeckLine(deck: .b, viewModel: viewModel)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .hardwarePanel(tint: nil, cornerRadius: 14)
        .tutorialAnchor(.foldedDecks)
    }
}

// MARK: - One deck's line

@MainActor
private struct LiteFoldedDeckLine: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var accent: Color { viewModel.colorTheme.accent(for: deck) }

    var body: some View {
        // Deck A reads left to right (play, name, time, tempo); deck B is the mirror image, so both tempo readouts sit
        // next to the crossfader between them.
        let text = FoldedDeckLineText.make(
            title: state.track?.title, currentTime: state.currentTime, duration: state.duration,
            bpm: state.displayBPM, keyCamelot: viewModel.deckAnalysis[deck]?.key?.camelot)
        HStack(spacing: 10) {
            if deck == .a {
                playKey
                nameBlock(text)
                LiteFoldedTime(deck: deck, viewModel: viewModel)
                bpmText(text)
            } else {
                bpmText(text)
                LiteFoldedTime(deck: deck, viewModel: viewModel)
                nameBlock(text)
                playKey
            }
        }
        .frame(height: LiteFoldedDecks.height)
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

    private var playKey: some View {
        let playing = state.isPlaying
        return Button { viewModel.togglePlayPause(deck) } label: {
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

    private func nameBlock(_ text: FoldedDeckLineText) -> some View {
        let tag = HStack(spacing: 5) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text("DECK \(deck.rawValue)")
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .tracking(0.5)
                .foregroundStyle(Color.white.opacity(0.92))
                .fixedSize()
        }
        let name = Text(text.name)
            .font(.system(size: 12.5, weight: text.hasTrack ? .semibold : .regular))
            .foregroundStyle(text.hasTrack ? Color.white.opacity(0.95) : Color.white.opacity(0.45))
            .lineLimit(1)
            .truncationMode(.tail)
            .help(text.hasTrack ? text.name : "Drop a song here, or load one from the crate")
        return HStack(spacing: 7) {
            if deck == .b { Spacer(minLength: 0); name; tag } else { tag; name; Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
    }

    private func bpmText(_ text: FoldedDeckLineText) -> some View {
        HStack(spacing: 8) {
            let bpm = Text(text.bpm)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.72))
                .lineLimit(1)
                .fixedSize()
            let key = Text(text.key ?? "")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.9))
                .fixedSize()
            if deck == .a { bpm; key } else { key; bpm }
        }
        .fixedSize()
    }
}

// MARK: - Time (the only part that follows the playhead)

/// "1:41 −0:35". Reads the telemetry twice a second while the deck plays, so only this small view updates.
@MainActor
private struct LiteFoldedTime: View {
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
            bpm: nil, keyCamelot: nil)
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
private struct LiteFoldedCrossfader: View {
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
        .tutorialAnchor(.liteCrossfader)
    }
}
