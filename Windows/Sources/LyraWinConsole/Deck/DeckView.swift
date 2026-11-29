import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

/// One deck (spec §2/§3: title/artist, BPM, key, tempo, key lock, sync, transport keycaps, hot cues). Placeholder until its region lands.
public final class DeckView: View {
    public let model: StudioViewModel
    public let deck: DeckID
    public init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        super.init(frame: .zero)
    }
}
