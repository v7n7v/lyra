import Foundation

/// The written step-by-step guide ("Learn Lyra") built from the same lessons the in-app tutorial plays.
/// Each step references one picture at `images/<lessonID>--<stepID>.jpg` (the showcase run writes them).
/// Deterministic: the same lessons always give the same text.
public enum TutorialMarkdown {
    /// Relative path of the picture for a step.
    public static func imagePath(lessonID: String, stepID: String) -> String {
        "images/\(lessonID)--\(stepID).jpg"
    }

    /// The guide of the one console: the lessons in order, without console sections.
    public static func renderOneConsole(_ lessons: [TutorialLesson]) -> String {
        var out: [String] = []
        out.append("# Learn Lyra")
        out.append("")
        out.append("Learn Lyra is a hands-on tutorial that is built into the app. Every card says what a control does, shows you on the real console with free sample songs, and lets you try it yourself. This guide is the same tutorial, written down with a picture for each card.")
        out.append("")
        out.append("**How to open it:** choose Learn Lyra in the ⋯ menu at the top right, or in the Help menu. Pick a lesson, or choose Watch the tour: Lyra then plays the first three lessons by itself. Press Esc to leave at any time.")
        out.append("")
        out.append("A card has up to three parts: the explanation, Show me (Lyra does it for you, with captions) and Try it (you do it, and the card notices).")
        for lesson in lessons { out.append(contentsOf: render(lesson)) }
        out.append(contentsOf: credits())
        return out.joined(separator: "\n")
    }

    public static func render(_ lessons: [TutorialLesson]) -> String {
        var out: [String] = []
        out.append("# Learn Lyra")
        out.append("")
        out.append("Learn Lyra is a hands-on tutorial that is built into the app. For every feature it tells you what the control does, shows you on the real console with free sample songs, and lets you try it yourself. This guide is the same tutorial, written down with a picture for each step.")
        out.append("")
        out.append("**How to open it:** press the Learn button at the top of Lyra, or choose Help ▸ Learn Lyra. Pick a lesson, or choose Watch the tour to see every step play by itself, hands-free. Press Esc to leave at any time.")
        out.append("")
        out.append("Each step has up to three parts: the explanation, Show me (Lyra performs it for you, with captions) and Try it (you do it, and the card notices).")

        let sections: [(title: String, intro: String, console: TutorialConsole)] = [
            ("Both consoles", "These lessons work the same on Lite and Advanced.", .both),
            ("Lite console", "The simple console: two songs, a crossfader and the AI DJ.", .lite),
            ("Advanced console", "The full DJ console: decks, mixer, effects and more.", .advanced),
        ]
        for section in sections {
            let group = lessons.filter { $0.console == section.console }
            guard !group.isEmpty else { continue }
            out.append("")
            out.append("# \(section.title)")
            out.append("")
            out.append(section.intro)
            for lesson in group {
                out.append(contentsOf: render(lesson))
            }
        }

        out.append(contentsOf: credits())
        return out.joined(separator: "\n")
    }

    private static func credits() -> [String] {
        var out = ["", "# Credits", "",
                   "The sample songs are public domain (CC0) and free to use. Thank you to the artist.", ""]
        for sample in TutorialSampleLibrary.samples {
            let bpm = sample.bpm == sample.bpm.rounded() ? String(Int(sample.bpm)) : String(sample.bpm)
            out.append("- **\(sample.title)** by \(sample.artist), \(bpm) BPM, \(sample.license). [Source](\(sample.sourceURL))")
        }
        out.append("")
        return out
    }

    private static func render(_ lesson: TutorialLesson) -> [String] {
        var out: [String] = []
        out.append("")
        out.append("## \(lesson.title)")
        out.append("")
        out.append("\(lesson.summary) About \(lesson.minutes) \(lesson.minutes == 1 ? "minute" : "minutes").")
        for (offset, step) in lesson.steps.enumerated() {
            out.append("")
            out.append("\(offset + 1). **\(step.title)**")
            out.append("")
            out.append("   \(step.body)")
            out.append("")
            out.append("   ![\(step.title)](\(imagePath(lessonID: lesson.id, stepID: step.id)))")
            if let goal = step.goal {
                out.append("")
                out.append("   Try it: \(goal.instruction)")
            }
            let captions = step.demo.compactMap { action -> String? in
                if case .caption(let text) = action { return text }
                return nil
            }
            if !captions.isEmpty {
                out.append("")
                out.append("   Show me: \(captions.joined(separator: " → "))")
            }
        }
        return out
    }
}
