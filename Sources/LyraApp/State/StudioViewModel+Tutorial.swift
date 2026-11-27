import Foundation
import LyraCore

// Learn Lyra: the console side of tutorial actions (T2 implements). FROZEN: the conformance itself.

extension StudioViewModel: TutorialActionPerformer {
    public func perform(_ action: TutorialAction) async {}
    public func canPerform(_ action: TutorialAction) -> Bool { false }
    public func cancelTutorialActions() {}
}
