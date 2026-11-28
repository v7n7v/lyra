import SwiftUI
import LyraCore

// Overhaul U1: the mixer's one moves row (plan §4 Mixer, clean-mixer image): Drop / Echo / Brake aimed at the deck you
// last touched, then Mix now. There is no separate A/B key any more: each key's label ends in the target deck's letter,
// in that deck's colour, and clicking the letter flips the target. Touching any deck (its transport, tempo, cues,
// effects, its mixer channel) aims the moves at it.
//
// The row observes `movesTarget` itself (a separate store) and also the view model, so it refreshes with the view
// model as the old mixer did; a touch that does not change the target publishes nothing from the target store. LIGHT RULE: a key lights (LED lens and lit legend) only while its move runs on the
// deck it aims at; the key face never takes a colour.

struct MixerMovesRow: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var movesTarget: MovesTargetModel

    static let height: CGFloat = 42
    /// Room added around the letter's own width for its click zone (each side).
    private static let letterPad: CGFloat = 6

    private var theme: StudioColorTheme { viewModel.colorTheme }

    var body: some View {
        let target = viewModel.movesTargetDeck
        HStack(spacing: 8) {
            ForEach(MixerMove.allCases) { move in
                moveKey(move, target: target)
            }
            mixNowKey
        }
        .frame(height: Self.height)
        .tutorialAnchor(.performanceBar)
    }

    private func trigger(_ move: MixerMove, on deck: DeckID) {
        switch move {
        case .drop: viewModel.triggerBassDrop(deck)
        case .echo: viewModel.triggerEchoFreeze(deck)
        case .brake: viewModel.triggerVinylBrake(deck)
        }
    }

    // MARK: A move key

    private func moveKey(_ move: MixerMove, target: DeckID) -> some View {
        let deckColor = theme.accent(for: target)
        let lit = move.isLit(activeStunt: viewModel.activeStuntLabel, target: target)
        return Button {
            trigger(move, on: target)
        } label: {
            HStack(spacing: 5) {
                Text(move.title)
                    .ledLegend(deckColor, isOn: lit, offColor: Color.white.opacity(0.92))
                Text(target.rawValue)
                    .foregroundStyle(deckColor)
                    .anchorPreference(key: MoveLetterBoundsKey.self, value: .bounds) { $0 }
            }
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: deckColor, pose: lit ? .latched : .rest)
        // Only the letter (and a few points round it) flips the target; the rest of the key face fires the move. The
        // zone follows the letter's measured frame (a button inside the label would not take the click).
        .overlayPreferenceValue(MoveLetterBoundsKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let letter = proxy[anchor]
                    Button {
                        viewModel.flipMovesTarget()
                    } label: {
                        Color.clear
                            .frame(width: letter.width + Self.letterPad * 2, height: Self.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Aim the moves at Deck \(MovesTargetRules.other(than: target).rawValue)")
                    .accessibilityLabel("Aim the moves at deck \(MovesTargetRules.other(than: target).rawValue)")
                    .position(x: letter.midX, y: proxy.size.height / 2)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(move.label(target: target))
        .help(move.help(target: target))
    }

    // MARK: Mix now

    private var mixNowKey: some View {
        Button {
            viewModel.mixNow()
        } label: {
            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                Text(visual.map { "Mixing \(Int(($0.progress * 100).rounded()))%" } ?? "Mix now")
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(viewModel.isAutoTransitioning ? StudioPalette.ledGreen : Color.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: StudioPalette.ledGreen, pose: viewModel.isAutoTransitioning ? .latched : .rest)
        .disabled(!viewModel.mixNowAvailable)
        .help(viewModel.isAIDJOn
              ? "Mix now: start the next transition at the next phrase"
              : "Mix now: blend from the playing deck into the song loaded on the other deck, using the AI DJ's mixing style")
        .tutorialAnchor(.mixNow)
    }
}

/// The target letter's frame inside a move key, so its click zone can be sized to it.
private struct MoveLetterBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
