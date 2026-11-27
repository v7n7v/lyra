// DELETE AT INTEGRATION
// Temporary stand-in so the T4 branch compiles before T1's real `TutorialMarkdown.swift` is merged
// (T1 owns `TutorialMarkdown`). When both exist the compiler reports a duplicate type: delete this file.
import Foundation

public enum TutorialMarkdown {
    /// Minimal guide: one section per lesson, one picture per step at images/<lessonID>--<stepID>.png.
    public static func render(_ lessons: [TutorialLesson]) -> String {
        var out = "# Learn Lyra\n\n"
        for lesson in lessons {
            out += "## \(lesson.title)\n\n\(lesson.summary)\n\n"
            for (index, step) in lesson.steps.enumerated() {
                out += "### \(index + 1). \(step.title)\n\n\(step.body)\n\n"
                out += "![\(step.title)](images/\(lesson.id)--\(step.id).png)\n\n"
            }
        }
        return out
    }
}
