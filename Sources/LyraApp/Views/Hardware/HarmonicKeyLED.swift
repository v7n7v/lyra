import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: E5 (wave 1); frozen in waves 2-3. The key-fit LED shared by decks, queue and crate. See docs/plans/overhaul-ownership.md.

// MARK: - Key compatibility LED (plain-language key badge)

extension StudioViewModel {
    /// The deck whose key the others are compared against: the one playing (the louder one mid-transition).
    var onAirDeckForKeys: DeckID? {
        let (gainA, gainB) = CrossfaderMath.gains(position: masterParams.crossfader, curve: masterParams.crossfaderCurve)
        let a = deckState(.a), b = deckState(.b)
        return HarmonicBadge.onAirDeck(
            playingA: a.isPlaying, playingB: b.isPlaying,
            gainA: gainA * a.params.channelFader, gainB: gainB * b.params.channelFader
        )
    }
}

/// A tiny console LED for a key verdict: green fits, amber energy lift, unlit dim lens for a key clash,
/// hollow ring when unknown or not compared. Only the LED emits; the badge face stays matte.
struct HarmonicKeyLED: View {
    /// Nil = not compared (on-air deck / nothing playing).
    let verdict: HarmonicBadge?
    var size: CGFloat = 6

    var body: some View {
        Group {
            switch verdict {
            case .match: HardwareLED(color: StudioPalette.ledGreen, isOn: true, width: size, height: size)
            case .boost: HardwareLED(color: StudioPalette.ledAmber, isOn: true, width: size, height: size)
            case .clash: HardwareLED(color: Color.white, isOn: false, width: size, height: size)
            case .unknown, .none:
                Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
            }
        }
        // The LED's bloom overflows its lens; pin the layout size so the badge keeps its width.
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
