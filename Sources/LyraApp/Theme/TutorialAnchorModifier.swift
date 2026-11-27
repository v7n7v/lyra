import LyraCore
import SwiftUI

// FROZEN (orchestrator scaffold): how views tag themselves for the Learn Lyra spotlight.
// `.tutorialAnchor(.crossfader)` publishes the view's bounds; the overlay reads them with
// `.overlayPreferenceValue(TutorialAnchorFramesKey.self) { anchors in ... proxy[anchors[a]!] ... }`.

struct TutorialAnchorFramesKey: PreferenceKey {
    static let defaultValue: [TutorialAnchor: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TutorialAnchor: Anchor<CGRect>], nextValue: () -> [TutorialAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Tags this view as the spotlight target for `anchor` (cheap: one preference, no redraws).
    /// Merges into the subtree's value (`transformAnchorPreference`), so a tagged container — a deck card,
    /// the crate — keeps the tags of the controls inside it (`anchorPreference` would replace them).
    func tutorialAnchor(_ anchor: TutorialAnchor) -> some View {
        transformAnchorPreference(key: TutorialAnchorFramesKey.self, value: .bounds) { $0[anchor] = $1 }
    }
}
