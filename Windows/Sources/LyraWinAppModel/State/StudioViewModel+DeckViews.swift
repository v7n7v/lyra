import Foundation
import LyraCore
import LyraWinAudio

// The non-drawing half of the overhaul's deck, mixer and Lite views, so the Windows UI draws from the model.
//   Views/Deck/DeckDrop.swift           (what a drop on a deck does)
//   Views/Deck/DeckBPMControl.swift     (the readout and its press timing)
//   Views/Mixer/MixerMovesRow.swift     (what a move key triggers)
//   Views/Lite/LiteAIDJPanel.swift      (the on state and the Mix now key's title)

// MARK: - DeckDrop.swift

extension StudioViewModel {
    /// A file or link dropped on a deck (the full deck card and the folded deck line share it): a local file loads
    /// it, any other link goes through the dropped-URL rules.
    public func dropOnDeck(url: URL, deck: DeckID) {
        if url.isFileURL {
            loadLocalFile(deck: deck, url: url)
            noteDeckTouched(deck, kind: .load)
        } else {
            _ = handleDroppedURLOrText(deck: deck, text: url.absoluteString)
        }
    }

    /// Text dropped on a deck: a song dragged out of the crate's table (validated "lyra-track:" text) loads like a
    /// click on A / B; a `file:` link loads the file; anything else goes through the dropped-URL rules.
    public func dropOnDeck(text: String, deck: DeckID) {
        if let drag = CrateTrackDrag(dragText: text) {
            loadCrateTrack(drag, on: deck)
            noteDeckTouched(deck, kind: .load)
        } else if let url = URL(string: text), url.isFileURL {
            loadLocalFile(deck: deck, url: url)
            noteDeckTouched(deck, kind: .load)
        } else {
            _ = handleDroppedURLOrText(deck: deck, text: text)
        }
    }
}

// MARK: - DeckBPMControl.swift

/// What the deck's BPM control shows and says (Mac: the readout, `readoutHelp` and the press timing).
public struct DeckBPMReadout: Equatable, Sendable {
    /// "128.0", or "—" with no tempo.
    public var text: String
    /// The ÷2 / ×2 choice in force (the readout shows its short title instead of "BPM" when it is not normal).
    public var choice: DeckTempoFixChoice
    /// Amber legend: the tempo is an exact value you set.
    public var isExact: Bool
    /// "tapped tempo", "set by you, analysed 127.98", "set by you" or "analysed".
    public var help: String
    public var hasTrack: Bool

    /// A long press this long opens the ÷2 / ×2 menu (the click that follows its release is ignored).
    public static let longPressMinimumDuration = 0.4
    public static let longPressMaximumDistance = 8.0
    /// How long the click that follows a long press's release is ignored.
    public static let clickSuppression = 0.3
}

extension StudioViewModel {
    public func deckBPMReadout(_ deck: DeckID) -> DeckBPMReadout {
        let state = deckState(deck)
        let help: String
        if state.manualBPM != nil {
            help = "tapped tempo"
        } else if state.bpmOverride != nil {
            help = state.analysedBPM > 0 ? String(format: "set by you, analysed %.2f", state.analysedBPM) : "set by you"
        } else {
            help = "analysed"
        }
        return DeckBPMReadout(
            text: state.displayBPM > 0 ? String(format: "%.1f", state.displayBPM) : "—",
            choice: DeckTempoFixChoice(multiplier: state.tempoMultiplier),
            isExact: state.bpmOverride != nil && state.manualBPM == nil,
            help: help, hasTrack: state.track != nil)
    }
}

// MARK: - MixerMovesRow.swift / LiteAIDJPanel.swift

extension StudioViewModel {
    /// A move key on the mixer's moves row, on the target deck.
    public func triggerMixerMove(_ move: MixerMove, on deck: DeckID) {
        switch move {
        case .drop: triggerBassDrop(deck)
        case .echo: triggerEchoFreeze(deck)
        case .brake: triggerVinylBrake(deck)
        }
    }

    /// Lite: the AI DJ key's lit state (the Lite panel's preview, else the session's).
    public var liteAIDJIsOn: Bool { autopilotReadoutPreview?.enabled ?? isAIDJOn }

    /// Lite: the Mix now key's title ("Mixing 40%" while a mix runs).
    public var mixNowKeyTitle: String {
        transitionVisual.state.map { "Mixing \(Int(($0.progress * 100).rounded()))%" } ?? "Mix now"
    }
}
