import Foundation
import LyraCore

// B6 owns this file. SCAFFOLD PLACEHOLDER: B6 applies key lock to stream decks (preservesPitch) and
// local decks (time-pitch).

extension StudioViewModel {
    public func setKeyLock(_ on: Bool) {
        keyLockEnabled = on
    }
}
