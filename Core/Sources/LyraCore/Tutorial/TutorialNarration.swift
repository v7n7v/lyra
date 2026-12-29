import Foundation

// Learn Lyra narration: every card and demo caption read aloud by a recorded voice.
//
// The audio is generated ahead of time (Scripts/generate_narration.sh, Supertonic TTS on the owner's server) and
// ships inside the app (Assets/Narration/<voice>/<id>.m4a → Contents/Resources/Narration), so the app never calls
// a server and narration works offline for everyone. A line's file name is a stable hash of its text, so editing a
// lesson only needs the changed lines regenerated, and a test fails when a line has no recording.

/// Which recorded voice reads the tutorial.
public enum TutorialVoice: String, Codable, Sendable, CaseIterable, Identifiable {
    case female
    case male
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .female: return "Female"
        case .male: return "Male"
        case .off: return "Off"
        }
    }

    /// Folder of this voice's recordings (nil when narration is off).
    public var folder: String? { self == .off ? nil : rawValue }

    /// The recorded voices.
    public static let recorded: [TutorialVoice] = [.female, .male]
}

/// Reads tutorial text aloud. The app's narrator plays the recording for a line; the session awaits it.
@MainActor
public protocol TutorialNarrating: AnyObject {
    /// Reads `text` and returns when it has finished (or was stopped). Returns at once when there is no
    /// recording or narration is off.
    func speak(_ text: String) async
    /// Stops whatever is being read (a pending `speak` returns).
    func stopSpeaking()
}

public enum TutorialNarration {
    /// One recorded line: the text as shown, the text as spoken, and its file ID.
    public struct Line: Codable, Sendable, Equatable {
        public var id: String
        public var text: String
        public var spoken: String
    }

    /// What is read when a step opens: its title, then its body.
    public static func stepText(_ step: TutorialStep) -> String {
        let title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = step.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return body }
        let joiner = title.last.map { ".!?:".contains($0) } == true ? " " : ". "
        return title + joiner + body
    }

    /// Every line the tutorial can read, de-duplicated, in catalog order.
    public static func lines(for lessons: [TutorialLesson] = TutorialCatalog.lessons) -> [Line] {
        var seen = Set<String>()
        var result: [Line] = []
        func add(_ text: String) {
            let id = id(for: text)
            guard !normalized(text).isEmpty, seen.insert(id).inserted else { return }
            result.append(Line(id: id, text: normalized(text), spoken: spokenForm(text)))
        }
        for lesson in lessons {
            for step in lesson.steps {
                add(stepText(step))
                for action in step.setup + step.demo {
                    if case .caption(let caption) = action { add(caption) }
                }
            }
        }
        return result
    }

    /// Whitespace-collapsed, trimmed text.
    public static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Stable file ID: FNV-1a 64-bit of the normalized text, as 16 hex digits. "Color" and "colour" sound the same and
    /// share a recording.
    public static func id(for text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let sound = normalized(text).replacingOccurrences(of: "olor", with: "olour").replacingOccurrences(of: "gray", with: "grey")
        for byte in sound.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    /// The text as the voice should say it: symbols and abbreviations spelled out.
    public static func spokenForm(_ text: String) -> String {
        var s = normalized(text)
        let symbols: [(String, String)] = [
            ("×2", "times two"), ("÷2", "divided by two"), ("▸", ", then "), ("→", " to "), ("↔", " to "),
            ("…", "..."), ("⋯", "more"), ("&", " and "), ("+", " plus "), ("⌘", "Command "), ("⇧", "Shift "), ("⌥", "Option "),
            ("Cmd+", "Command "), ("Ctrl+", "Control "), ("±", "plus or minus "), ("%", " percent"), (" / ", " or "),
        ]
        for (from, to) in symbols { s = s.replacingOccurrences(of: from, with: to) }
        // Abbreviations, whole words only (so "EQ" is spelled out but "EQUAL" is left alone).
        let words: [(String, String)] = [
            ("BPMs", "B P Ms"), ("BPM", "B P M"), ("EQ", "E Q"), ("FX", "effects"), ("XY", "X Y"),
            ("CC0", "C C zero"), ("DJs", "D Js"), ("DJ", "D J"), ("AI", "A I"), ("Esc", "Escape"),
            ("SYNC", "sync"), ("AUTO", "auto"), ("ON", "on"), ("CUE", "cue"), ("LOW", "low"), ("MID", "mid"),
            ("HI", "high"), ("WET", "wet"), ("MP3", "M P 3"), ("WAV", "wave"), ("AIFF", "A I F F"),
            ("AAC", "A A C"), ("FLAC", "flack"), ("MIDI", "middy"),
        ]
        for (from, to) in words {
            s = s.replacingOccurrences(of: "\\b\(from)\\b", with: to, options: .regularExpression)
        }
        // "Show me" and other quoted UI names read better without the quote marks.
        s = s.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")
        return normalized(s)
    }
}
