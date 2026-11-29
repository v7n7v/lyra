import Foundation
import ObjectiveC
import LyraCore
import LyraDSP

// Key lock (AI DJ, B6): a tempo change keeps the pitch.
//
// - Local decks: `LocalDeckPlayer.keyLockEnabled` switches the player from varispeed (pitch follows tempo) to the
//   WSOLA `TimeStretcher`. It is a property of the player, so it also applies to files loaded later.
// - Stream decks: the helper's media element gets `preservesPitch` / `webkitPreservesPitch` set explicitly
//   (`AgentCommand.setKeyLock`), re-asserted by the helper on every load and rate change.
//
// Defaults for anyone who never touches key lock: local decks stay varispeed (as before); stream decks are never
// sent anything, so the media element keeps WebKit's default, which is `preservesPitch = true`: streams already
// hold their pitch when the rate changes. Turning key lock OFF is therefore the one explicit act that changes how a
// stream sounds (its pitch then follows the tempo, like a local deck), and is only sent after `setKeyLock(false)`.

/// Bookkeeping that cannot be a stored property of the view model (extensions cannot add them).
@MainActor
private final class KeyLockState {
    /// True once `setKeyLock` has been called: before that the stream helpers are left on WebKit's default.
    var touched = false
}

private nonisolated(unsafe) var keyLockStateKey: UInt8 = 0

extension StudioViewModel {
    private var keyLockState: KeyLockState {
        if let existing = objc_getAssociatedObject(self, &keyLockStateKey) as? KeyLockState { return existing }
        let created = KeyLockState()
        objc_setAssociatedObject(self, &keyLockStateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// Turns key lock on or off for both decks (local players and stream helpers).
    public func setKeyLock(_ on: Bool) {
        keyLockState.touched = true
        keyLockEnabled = on
        applyKeyLock(on)
    }

    /// Pushes the current key-lock state to both decks. Also the hook to call after a stream helper (re)starts,
    /// since a fresh helper knows nothing until it is told; it does nothing until `setKeyLock` has been used.
    public func reapplyKeyLockToDecks() {
        guard keyLockState.touched else { return }
        applyKeyLock(keyLockEnabled)
    }

    /// True once key lock has been set explicitly (before that, decks run on their defaults).
    var keyLockWasSet: Bool { keyLockState.touched }

    /// Back to the never-touched defaults: local decks varispeed, stream decks pitch-preserving (WebKit's
    /// default, re-asserted explicitly because the set changed it). Used when an AI DJ set ends for someone
    /// who never chose key lock themselves.
    func resetKeyLockToDefaults() {
        keyLockEnabled = false
        for deck in DeckID.allCases {
            engine.localPlayer(for: deck).keyLockEnabled = false
            server(for: deck)?.send(.setKeyLock(true))
        }
        keyLockState.touched = false
    }

    private func applyKeyLock(_ on: Bool) {
        for deck in DeckID.allCases {
            engine.localPlayer(for: deck).keyLockEnabled = on
            // A running silent pre-scan keeps the pitch pinned (its analysis needs true frequencies at 2x); it puts
            // the user's key lock back when it ends.
            if preScan.sessions[deck]?.isRunning == true { continue }
            server(for: deck)?.send(.setKeyLock(on))
        }
    }
}
