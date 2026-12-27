import Foundation

// Overhaul ownership: U4 (wave 2). The AI DJ mix window on the lanes (waveform plan §2 Markings, §5 Interaction): the
// part of each song the planned transition covers, shaded on both lanes with edge lines and a tag. Its start edge is
// the song's mix point (mix-out on the song that is leaving, mix-in on the one coming), so dragging the edge moves
// that point (`CueStore.setSongRange`). Pure, so it is unit-tested; the app feeds it the controller's phase.

/// The mix window on one deck's lane.
public struct LaneMixWindow: Equatable, Sendable {
    public enum Role: Sendable, Hashable {
        /// This song is leaving: the window starts at its mix-out point.
        case outgoing
        /// This song is coming in: the window starts at its mix-in point.
        case incoming
    }

    public enum Source: Sendable, Equatable {
        /// The Autopilot / AI DJ has planned (armed, or is running) this transition.
        case plan
        /// The user's own mix point (`SongRange`), nothing planned.
        case userPoint
    }

    public var role: Role
    public var source: Source
    /// Song seconds.
    public var startSeconds: Double
    public var endSeconds: Double
    /// Length in bars when known.
    public var lengthBars: Int?

    public init(role: Role, source: Source, startSeconds: Double, endSeconds: Double, lengthBars: Int? = nil) {
        self.role = role
        self.source = source
        self.startSeconds = startSeconds
        self.endSeconds = max(startSeconds, endSeconds)
        self.lengthBars = lengthBars
    }
}

/// What the planner needs to know about a deck.
public struct MixDeckSnapshot: Equatable, Sendable {
    public var position: Double
    public var rate: Double
    /// The song's own tempo (rate 1). nil when unknown.
    public var bpm: Double?
    public var duration: Double
    public var isPlaying: Bool

    public init(position: Double, rate: Double = 1, bpm: Double? = nil, duration: Double = 0, isPlaying: Bool = false) {
        self.position = position
        self.rate = rate.isFinite && rate > 0 ? rate : 1
        self.bpm = bpm
        self.duration = duration
        self.isPlaying = isPlaying
    }

    var secondsPerBeat: Double? {
        guard let bpm, bpm.isFinite, bpm > 0 else { return nil }
        return 60 / bpm
    }
}

public enum MixWindowPlanner {
    public static let beatsPerBar: Double = 4
    /// Start times closer than this (seconds) count as the same window (the controller's countdown jitters by 0.1 s).
    public static let stabilityTolerance: Double = 0.45

    /// The planned transition's length in beats from the controller's plan line ("32-beat EQ blend · ..."); nil when
    /// the line has no such prefix.
    public static func lengthBeats(fromSummary summary: String?) -> Double? {
        guard let summary else { return nil }
        let digits = summary.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3, summary.dropFirst(digits.count).hasPrefix("-beat"),
              let beats = Double(digits), beats >= 4, beats <= 128 else { return nil }
        return beats
    }

    /// The windows of the planned transition (empty when nothing is planned yet). `outgoing` is the deck that is
    /// leaving. Positions are song seconds; the countdown in `phase` is real seconds, so it is scaled by each deck's
    /// own rate.
    /// `entry` is where the coming song is first heard (`AutopilotController.plannedEntry`). With it that song's window
    /// starts exactly there; without it, where the deck stands, which may be a few silent beats earlier.
    public static func planWindows(phase: AutopilotPhase, summary: String?, outgoing: DeckID,
                                   decks: [DeckID: MixDeckSnapshot], fallbackBeats: Double,
                                   entry: (seconds: Double, beat: Double)? = nil) -> [DeckID: LaneMixWindow] {
        let incoming: DeckID = outgoing == .a ? .b : .a
        guard let out = decks[outgoing], let inc = decks[incoming] else { return [:] }
        var beats = lengthBeats(fromSummary: summary) ?? fallbackBeats
        let outStart: Double
        var inStart: Double
        switch phase {
        case .playing(let secondsToMix?):
            outStart = out.position + max(0, secondsToMix) * out.rate
            inStart = inc.position + (inc.isPlaying ? max(0, secondsToMix) * inc.rate : 0)
        case .armed(let secondsToStart):
            outStart = out.position + max(0, secondsToStart) * out.rate
            inStart = inc.position + (inc.isPlaying ? max(0, secondsToStart) * inc.rate : 0)
        case .transitioning(let beat, let lengthBeats):
            beats = lengthBeats
            guard let outBeat = out.secondsPerBeat, let inBeat = inc.secondsPerBeat else { return [:] }
            outStart = out.position - max(0, beat) * outBeat
            inStart = inc.position - max(0, beat) * inBeat
        default:
            return [:]
        }
        guard beats.isFinite else { return [:] }
        beats = min(128, max(4, beats))
        let bars = max(1, Int((beats / beatsPerBar).rounded()))
        var result: [DeckID: LaneMixWindow] = [:]
        if let spb = out.secondsPerBeat {
            result[outgoing] = LaneMixWindow(role: .outgoing, source: .plan, startSeconds: max(0, outStart),
                                             endSeconds: clamp(outStart + beats * spb, duration: out.duration), lengthBars: bars)
        }
        if let spb = inc.secondsPerBeat {
            inStart = max(0, entry?.seconds ?? inStart)
            let heard = max(0, beats - max(0, entry?.beat ?? 0))
            result[incoming] = LaneMixWindow(role: .incoming, source: .plan, startSeconds: inStart,
                                             endSeconds: clamp(inStart + heard * spb, duration: inc.duration), lengthBars: bars)
        }
        return result
    }

    /// The user's own mix points as windows (their start is the point; the length is the usual blend length).
    public static func userWindows(range: SongRange?, duration: Double, bpm: Double?, fallbackBeats: Double) -> [LaneMixWindow] {
        guard let range, !range.isEmpty else { return [] }
        let beats = min(128, max(4, fallbackBeats.isFinite ? fallbackBeats : 32))
        let length: Double = (bpm.flatMap { $0.isFinite && $0 > 0 ? 60 / $0 : nil }).map { $0 * beats } ?? 30
        let bars = max(1, Int((beats / beatsPerBar).rounded()))
        var result: [LaneMixWindow] = []
        if let mixOut = range.mixOutSeconds, mixOut.isFinite, mixOut >= 0 {
            result.append(LaneMixWindow(role: .outgoing, source: .userPoint, startSeconds: mixOut,
                                        endSeconds: clamp(mixOut + length, duration: duration), lengthBars: bars))
        }
        if let mixIn = range.mixInSeconds, mixIn.isFinite, mixIn >= 0 {
            result.append(LaneMixWindow(role: .incoming, source: .userPoint, startSeconds: mixIn,
                                        endSeconds: clamp(mixIn + length, duration: duration), lengthBars: bars))
        }
        return result
    }

    /// The planned window plus the user's points that the plan does not already cover (one window per role). A plan whose
    /// start is more than `staleDistance` seconds from the user's point of the same role has not caught up with a point
    /// that was just moved (the planner honours the point on its next pass), so the user's point is drawn instead.
    public static func merged(plan: LaneMixWindow?, user: [LaneMixWindow]) -> [LaneMixWindow] {
        var current = plan
        if let planned = plan, let same = user.first(where: { $0.role == planned.role }),
           abs(same.startSeconds - planned.startSeconds) > staleDistance {
            current = nil
        }
        var result: [LaneMixWindow] = []
        if let current { result.append(current) }
        for window in user where window.role != current?.role { result.append(window) }
        return result.sorted { $0.startSeconds < $1.startSeconds }
    }

    /// How far (seconds) a planned start may sit from the user's own point and still count as honouring it.
    public static let staleDistance: Double = 1.0

    /// Keeps last time's windows where the new ones differ only by countdown jitter, so a steady plan publishes
    /// nothing.
    public static func stabilised(_ new: [DeckID: LaneMixWindow], previous: [DeckID: LaneMixWindow]) -> [DeckID: LaneMixWindow] {
        var result = new
        for (deck, window) in new {
            guard let old = previous[deck], old.role == window.role, old.source == window.source,
                  old.lengthBars == window.lengthBars,
                  abs(old.startSeconds - window.startSeconds) < stabilityTolerance,
                  abs(old.endSeconds - window.endSeconds) < stabilityTolerance else { continue }
            result[deck] = old
        }
        return result
    }

    // MARK: Tag

    /// The tag on the window: "MIX 16 BARS · IN 0:12" before the leaving song's window, "MIX WINDOW · B BLENDS IN" on the
    /// song that is coming, "MIX OUT · 2:41" / "MIX IN · 0:12" for the user's own points.
    public static func tag(for window: LaneMixWindow, deck: DeckID, position: Double, rate: Double) -> String {
        let rate = rate.isFinite && rate > 0 ? rate : 1
        let running = position >= window.startSeconds && position <= window.endSeconds
        switch (window.source, window.role) {
        case (.plan, .outgoing):
            let bars = window.lengthBars.map { "\($0) BARS" } ?? "WINDOW"
            if running { return "MIXING OUT · \(bars)" }
            let until = max(0, (window.startSeconds - position) / rate)
            return "MIX \(bars) · IN \(WaveformStageMath.clock(until))"
        case (.plan, .incoming):
            return "MIX WINDOW · \(deck.rawValue) BLENDS IN"
        case (.userPoint, .outgoing):
            return "MIX OUT · \(WaveformStageMath.clock(window.startSeconds))"
        case (.userPoint, .incoming):
            return "MIX IN · \(WaveformStageMath.clock(window.startSeconds))"
        }
    }

    // MARK: Dragging

    /// Where a dragged edge lands: the nearest bar line when the song has a grid (hold Option to place it freely),
    /// else the time to a tenth of a second. Clamped to the song.
    public static func snappedEdge(seconds: Double, grid: BeatGrid?, duration: Double, free: Bool) -> Double {
        let upper = duration.isFinite && duration > 0 ? duration : .greatestFiniteMagnitude
        var value = min(max(0, seconds.isFinite ? seconds : 0), upper)
        if free { return value }
        if let grid, grid.bpm > 0, grid.bpm.isFinite {
            let beat = grid.beatIndex(at: value)
            let barBeats = Double(grid.beatsPerBar)
            let firstDownbeat = Double(grid.downbeatPhase)
            let bar = ((beat - firstDownbeat) / barBeats).rounded()
            let snapped = grid.time(ofBeat: firstDownbeat + bar * barBeats)
            if snapped.isFinite, snapped >= 0 { value = min(snapped, upper) }
        } else {
            value = (value * 10).rounded() / 10
        }
        return value
    }

    private static func clamp(_ seconds: Double, duration: Double) -> Double {
        duration.isFinite && duration > 0 ? min(seconds, duration) : seconds
    }
}
