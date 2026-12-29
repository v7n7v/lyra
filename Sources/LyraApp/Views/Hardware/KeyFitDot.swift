import SwiftUI
import LyraCore
import LyraDSP

// MARK: - How a song's key fits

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

/// The dot beside a song's key: green fits, amber lifts the energy, gray clashes with the song that is playing, a ring when
/// there is nothing to compare it with.
struct KeyFitDot: View {
    /// Nil = not compared (on-air deck / nothing playing).
    let verdict: HarmonicBadge?
    var size: CGFloat = 6

    var body: some View {
        Group {
            switch verdict {
            case .match: StatusDot(color: StudioPalette.green, size: size)
            case .boost: StatusDot(color: StudioPalette.amber, size: size)
            case .clash: StatusDot(color: .white, isOn: false, size: size)
            case .unknown, .none: Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
