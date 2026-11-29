import Foundation

/// Plain-language key compatibility for the deck and queue badges.
///
/// Casual users cannot read Camelot codes, so the UI shows a single verdict for
/// "does this track fit the song that is playing?". The verdict is derived from
/// `HarmonicRules` (directional: on-air song -> candidate), so it agrees with what the
/// autopilot planner thinks. Pure logic, no UI types.
public enum HarmonicBadge: Sendable, Equatable, CaseIterable {
    /// Same key, relative major/minor, or one Camelot step either way.
    case match
    /// An energy-lift move (up two Camelot steps, as `HarmonicRules` rates it).
    case boost
    /// Any other pairing.
    case clash
    /// A key is missing.
    case unknown

    /// Detector confidence below which a key's text is drawn dimmer (the verdict itself ignores it).
    public static let minimumKeyConfidence: Double = 0.5

    /// Verdict for mixing `candidate` in after `onAir`.
    public static func compatibility(onAir: MusicalKey?, candidate: MusicalKey?) -> HarmonicBadge {
        // No confidence gate, like the crate's fit LED (`MixFit.keyLight`): the deck, queue and crate print every
        // detected key, so a light that went dark below some confidence would contradict the text beside it, and
        // real songs score far below `minimumKeyConfidence` (the detector's best-vs-runner-up margin).
        guard let onAir, let candidate else { return .unknown }
        let raw = HarmonicRules.compatibility(from: onAir, to: candidate)
        if HarmonicRules.isGood(raw) { return .match }
        if HarmonicRules.isClash(raw) { return .clash }
        return .boost
    }

    /// Short human sentence for tooltips.
    public var text: String {
        switch self {
        case .match: return "Fits the playing song"
        case .boost: return "Energy lift: works for a build"
        case .clash: return "Different key: try Cut or Echo Out"
        case .unknown: return "Key not known yet"
        }
    }

    /// Which deck counts as "on air" for key comparison: the playing one; when both play
    /// (mid-transition) the one the crossfader and fader favour. Nil when neither plays.
    public static func onAirDeck(playingA: Bool, playingB: Bool, gainA: Float, gainB: Float) -> DeckID? {
        switch (playingA, playingB) {
        case (true, false): return .a
        case (false, true): return .b
        case (true, true): return gainB > gainA ? .b : .a
        case (false, false): return nil
        }
    }
}
