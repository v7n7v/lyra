import Foundation

// Overhaul ownership: E1 (wave 1). What the AI DJ key shows: its LED and one line, "Ethiopian · mix in 1:25 · echo out".
// The mixer's key, the header's key and the Up next card read the same value (`StudioViewModel.aiDJKeyStatus`).
// FROZEN: `make(isOn:phase:providerAnswers:)`. The richer overload below is additive.

extension AIDJKeyStatus {
    /// The key's status from the Autopilot phase alone (no genre, no planned transition).
    public static func make(isOn: Bool, phase: AutopilotPhase, providerAnswers: Bool) -> AIDJKeyStatus {
        make(isOn: isOn, phase: phase, providerAnswers: providerAnswers, session: .playing, genre: nil, planSummary: nil)
    }

    /// The key's status from the Autopilot phase, the session phase, the genre in play and the Autopilot's plan.
    ///
    /// - LED: off when the AI DJ is off; red when the session failed; amber while it warms up or when it works without
    ///   the AI (no key, or the provider does not answer); green when it runs and the provider answers.
    /// - Line: the genre, then what the Autopilot is doing ("mix in 1:25", "mixing"), then the planned transition
    ///   ("echo out"). At most 80 characters. Titles and the plan text are untrusted: cleaned and capped.
    public static func make(isOn: Bool, phase: AutopilotPhase, providerAnswers: Bool, session: AIDJPhase,
                            genre: AIDJGenre?, planSummary: String?) -> AIDJKeyStatus {
        guard isOn else { return .off }
        switch session {
        case .failed(let message):
            return AIDJKeyStatus(isOn: true, led: .red, detail: clean(message, max: 80))
        case .warmingUp(let text):
            return AIDJKeyStatus(isOn: true, led: .amber, detail: clean(text, max: 80))
        case .off, .playing:
            break
        }
        let led: AIDJKeyStatus.LED = providerAnswers ? .green : .amber
        var parts: [String] = []
        if let genre { parts.append(genre.displayName) }
        let transition = transitionLabel(fromPlanSummary: planSummary)
        switch phase {
        case .off:
            parts.append("Starting")
        case .waitingForTracks:
            parts.append("Waiting for songs")
        case .playing(let seconds):
            if let seconds, seconds.isFinite, seconds >= 0 {
                let whole = Int(min(seconds, 99 * 60 + 59))
                parts.append(String(format: "mix in %d:%02d", whole / 60, whole % 60))
                if let transition { parts.append(transition) }
            } else {
                parts.append("Playing")
            }
        case .preparing(let title):
            let next = clean(title, max: 24)
            parts.append(next.isEmpty ? "Loading the next song" : "Next: \(next)")
        case .armed:
            parts.append("Mixing soon")
            if let transition { parts.append(transition) }
        case .transitioning:
            parts.append("Mixing")
            if let transition { parts.append(transition) }
        case .recovering(let reason):
            parts.append(clean(reason, max: 40))
        }
        return AIDJKeyStatus(isOn: true, led: led, detail: parts.joined(separator: " · "))
    }

    /// "echo out" from "32-beat echo out · drop on beat 5" (the Autopilot's plan text), or nil when it says nothing usable.
    public static func transitionLabel(fromPlanSummary summary: String?) -> String? {
        guard let summary else { return nil }
        var first = clean(String(summary.split(separator: "·", maxSplits: 1).first ?? ""), max: 40)
        // "32-beat " says how long, not what: the line has no room for it.
        if let range = first.range(of: #"^\d+-beat "#, options: .regularExpression) { first.removeSubrange(range) }
        first = first.trimmingCharacters(in: .whitespaces)
        guard !first.isEmpty else { return nil }
        // "Quick cut" reads as "quick cut" in the line, "EQ blend" keeps its acronym.
        let firstWord = first.split(separator: " ").first.map(String.init) ?? first
        let isAcronym = firstWord.dropFirst().contains { $0.isUppercase }
        return isAcronym ? first : first.prefix(1).lowercased() + first.dropFirst()
    }

    private static func clean(_ text: String, max limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            let blank = scalar.properties.isWhitespace || category == .control || category == .format
                || category == .lineSeparator || category == .paragraphSeparator
            if blank {
                pendingSpace = true
            } else {
                if pendingSpace, !scalars.isEmpty { scalars.append(" ") }
                pendingSpace = false
                scalars.append(scalar)
            }
        }
        return String(String(scalars).prefix(limit))
    }
}
