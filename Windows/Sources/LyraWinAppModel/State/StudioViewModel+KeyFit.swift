import Foundation
import LyraCore
import LyraWinAudio

// Mac: Views/Hardware/HarmonicKeyLED.swift (`onAirDeckForKeys`). The LED itself is UI.

extension StudioViewModel {
    /// The deck whose key the others are compared against: the one playing (the louder one mid-transition).
    public var onAirDeckForKeys: DeckID? {
        let (gainA, gainB) = CrossfaderMath.gains(position: masterParams.crossfader, curve: masterParams.crossfaderCurve)
        let a = deckState(.a), b = deckState(.b)
        return HarmonicBadge.onAirDeck(
            playingA: a.isPlaying, playingB: b.isPlaying,
            gainA: gainA * a.params.channelFader, gainB: gainB * b.params.channelFader
        )
    }
}
