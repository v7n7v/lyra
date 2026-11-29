import Foundation

// U1: pure view-model logic behind the always-visible AI DJ Live Strip (the strip itself lives in
// LyraApp/AIDJ/AIDJLiveStrip.swift). It turns the session's published state into what one slim row shows, so the
// choices (which LED, which line, which controls, icons or labels) are testable without a view.

public struct AIDJStripModel: Equatable, Sendable {
    /// The status dot: green while the set plays, amber while it warms up, red when it failed.
    public enum LED: Equatable, Sendable { case off, warmingUp, playing, failed }

    /// What the middle of the strip shows in co-pilot mode.
    public enum Decision: Equatable, Sendable {
        /// Nothing to decide (hands-free, still warming up, failed, or no proposal yet).
        case none
        /// The top proposal, with Approve / Swap / Remove and, once a countdown runs, its seconds.
        case proposal(Proposal)
        /// A swap is open: the alternatives, or an empty list while they are being found. The session keeps
        /// counting down during a swap (and at 0 queues the original pick), so the countdown stays visible here.
        case swapping(videoID: String, options: [Option], countdownSeconds: Int?)
    }

    public struct Proposal: Equatable, Sendable {
        public var videoID: String
        public var title: String
        public var artist: String
        public var countdownSeconds: Int?
    }

    public struct Option: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var artist: String
    }

    public enum SteeringLayout: Equatable, Sendable {
        /// Icon and short label on each steering button.
        case labelled
        /// Icon only, the label moves into the tooltip.
        case iconOnly
    }

    public var led: LED
    /// One line: the newest DJ note, or the status line when there is none.
    public var headline: String
    public var decision: Decision
    /// More energy / Chill / Surprise me / Love / Skip work only while a set plays.
    public var steeringEnabled: Bool
    /// A failed set: the strip says why and offers Close instead of Stop.
    public var isFailed: Bool
    /// The run mixes your queue (My queue, or a set that ran its course and keeps going): there is no ranked list to
    /// pick "outside the usual choices" from, so Surprise me is not offered, and Stop turns the AI DJ off.
    public var isQueueDriven: Bool

    /// Longest headline the strip keeps (the view truncates to its width; `.help` carries this text).
    public static let maxHeadlineLength = 240

    public init(phase: AIDJPhase, statusLine: String, notes: [AIDJNote], proposals: [AIDJProposal],
                swappingVideoID: String?, swapOptions: [AIDJProposal], coPilotCountdown: Int?, isCoPilot: Bool,
                isQueueDriven: Bool = false) {
        self.isQueueDriven = isQueueDriven
        switch phase {
        case .off: led = .off
        case .warmingUp: led = .warmingUp
        case .playing: led = .playing
        case .failed: led = .failed
        }
        isFailed = led == .failed
        steeringEnabled = led == .playing

        // The newest note speaks while the set plays; warming up and failure are the status line's to say.
        let noteText = notes.first.map { Self.cleaned($0.text) } ?? ""
        let status = Self.cleaned(statusLine)
        headline = (led == .playing && !noteText.isEmpty) ? noteText : status

        guard isCoPilot, led == .playing else { decision = .none; return }
        let seconds = coPilotCountdown.flatMap { $0 > 0 ? $0 : nil }
        if let swapping = swappingVideoID {
            decision = .swapping(videoID: swapping, options: swapOptions.prefix(3).map {
                Option(id: $0.id, title: $0.candidate.title, artist: $0.candidate.artist)
            }, countdownSeconds: seconds)
        } else if let top = proposals.first {
            decision = .proposal(Proposal(videoID: top.id, title: top.candidate.title, artist: top.candidate.artist,
                                          countdownSeconds: seconds))
        } else {
            decision = .none
        }
    }

    /// Collapses newlines and runs of spaces to single spaces, trims, and caps the length.
    public static func cleaned(_ text: String) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard flat.count > maxHeadlineLength else { return flat }
        return String(flat.prefix(maxHeadlineLength - 1)) + "…"
    }

    /// The smallest height the open Advanced crate can have: the 40 pt header, 10 pt spacing, 24 pt vertical panel
    /// padding and the ~26 pt "Make the window taller" bar. Below this the crate cannot show anything useful anyway.
    public static let crateFloorHeight: Double = 100
    /// Height of the slim strip and the gap between it and the crate.
    public static let slimStripHeight: Double = 36
    public static let stripGap: Double = 6

    /// Whether the slim strip sits above the open crate. The strip shows whenever the bottom region can hold it
    /// plus the crate's hard floor, so the co-pilot countdown is visible at 1320 x 840. Trade-off, accepted: where
    /// the region leaves the web crate 240 to 282 pt of content (LibraryDrawerView's real threshold), the strip's
    /// 42 pt tips the crate into its "Make the window taller" bar while a set is active.
    public static func showsStripAboveCrate(regionHeight: Double, setActive: Bool, crateOpen: Bool) -> Bool {
        setActive && crateOpen && regionHeight >= slimStripHeight + stripGap + crateFloorHeight
    }

    public var showsDecision: Bool { decision != .none }

    /// "Surprise me" re-picks from a set's ranked list; a queue-driven run has none, so the button is left out.
    public var showsSurprise: Bool { !isQueueDriven }

    /// The tooltip of the strip's end button: a set hands over to the queue, a queue run turns the AI DJ off.
    public var stopHelp: String {
        if isFailed { return "Close the AI DJ" }
        return isQueueDriven ? "Turn the AI DJ off. The songs on the decks keep playing."
                             : "End the AI DJ set. The AI DJ keeps mixing your queue."
    }

    /// Whether the steering buttons keep their labels at this strip width. `stacked` is the two-row Lite strip,
    /// whose second row holds only the decision and the steering; the single slim row also holds the headline,
    /// Panel and Stop, so it needs more width before the labels stay.
    public static func steeringLayout(width: Double, stacked: Bool, showsDecision: Bool) -> SteeringLayout {
        let needed: Double
        switch (stacked, showsDecision) {
        case (true, true): needed = 1100
        case (true, false): needed = 420
        case (false, true): needed = 1400
        case (false, false): needed = 820
        }
        return width >= needed ? .labelled : .iconOnly
    }
}
