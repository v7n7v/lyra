import Foundation

// Shared transition contract (orchestrator-owned). The planner (LyraCore)
// builds `TransitionRecipe`s; the scheduler (LyraDSP) executes them on the
// audio clock. All times are in BEATS relative to the transition start
// (beat 0 = the outgoing deck's downbeat where the transition begins).

/// Professional transition types.
public enum TransitionKind: String, Codable, Sendable, CaseIterable {
    /// Long phrase-aligned overlap; basslines swap on a downbeat; highs blend.
    case eqBlend
    /// Outgoing high-pass sweeps out while incoming low-pass opens.
    case filterSweep
    /// Echo on the outgoing's last beat(s), clean drop into the incoming.
    case echoOut
    /// Outgoing dissolves into a reverb tail under the incoming.
    case reverbWash
    /// 1 → ½ → ¼-beat repeat on the outgoing, then slam into the incoming.
    case loopRoll
    /// Noise riser + high-pass build on the outgoing, drop on the one.
    case riserBuild
    /// Long blend while the tempo glides between the two tracks.
    case tempoRampBlend
    /// Hard switch on the downbeat.
    case quickCut
    /// Vinyl spinback / brake on the outgoing, incoming on the one.
    case spinback
    /// Plain equal-power volume crossfade, no beat-matching and no EQ/FX (M4): the honest fallback
    /// when tempos are far apart or a track has no confident beat.
    case crossfade
}

/// Which deck a lane or event acts on, relative to the transition.
public enum TransitionRole: String, Codable, Sendable {
    case outgoing
    case incoming
}

/// A mixer parameter the scheduler can automate.
public enum AutomationTarget: Codable, Sendable, Hashable {
    /// Master crossfader, expressed so that 0 = fully outgoing, 1 = fully incoming
    /// (the scheduler maps this onto -1...+1 depending on which deck is outgoing).
    case crossfaderToIncoming
    case channelFader(TransitionRole)   // 0...1
    case eqLow(TransitionRole)          // 0...2 (1 = unity)
    case eqMid(TransitionRole)          // 0...2
    case eqHigh(TransitionRole)         // 0...2
    case filter(TransitionRole)         // -1 (LPF) ... 0 (off) ... +1 (HPF)
    case fxWet(TransitionRole)          // 0...1
    case trimDB(TransitionRole)         // dB
    case playbackRate(TransitionRole)   // multiplier, e.g. 1.03
}

/// How a lane moves from the previous point to this one.
public enum AutomationCurve: String, Codable, Sendable {
    /// Jump at the point's beat (on-beat cut).
    case step
    case linear
    /// Smoothstep: slow start, slow end.
    case easeInOut
    /// sin/cos law, for gains crossing each other at constant power.
    case equalPower
    /// Exponential-feeling sweep, for filters.
    case exponential
}

public struct AutomationPoint: Codable, Sendable, Equatable {
    public var beat: Double
    public var value: Float
    public var curve: AutomationCurve

    public init(beat: Double, value: Float, curve: AutomationCurve = .linear) {
        self.beat = beat
        self.value = value
        self.curve = curve
    }
}

public struct AutomationLane: Codable, Sendable, Equatable {
    public var target: AutomationTarget
    /// Ascending by `beat`. Before the first point the parameter keeps its
    /// pre-transition value; after the last point it holds the last value.
    public var points: [AutomationPoint]

    public init(target: AutomationTarget, points: [AutomationPoint]) {
        self.target = target
        self.points = points.sorted { $0.beat < $1.beat }
    }
}

/// A discrete effect change at a beat (applied exactly on that beat).
public struct FXEvent: Codable, Sendable, Equatable {
    public var beat: Double
    public var role: TransitionRole
    /// nil keeps the deck's current mode.
    public var mode: DeckFXMode?
    public var enabled: Bool
    /// Beat fraction for time-based FX (echo, repeat, gate), e.g. 0.75.
    public var beatFraction: Double?

    public init(beat: Double, role: TransitionRole, mode: DeckFXMode? = nil, enabled: Bool, beatFraction: Double? = nil) {
        self.beat = beat
        self.role = role
        self.mode = mode
        self.enabled = enabled
        self.beatFraction = beatFraction
    }
}

/// Tempo handling for the transition.
public struct TempoPlan: Codable, Sendable, Equatable {
    /// Incoming deck rate so its BPM matches the outgoing (1.0 = native).
    public var incomingRate: Double
    /// If > 0, after the transition the (now playing) incoming deck glides back
    /// to its native tempo over this many beats. 0 = stay at the matched tempo.
    public var returnToNativeBeats: Double
    /// For `.tempoRampBlend`: glide the outgoing deck's rate toward the incoming
    /// tempo over the blend instead of jumping the incoming.
    public var rampOutgoingToRate: Double?
    /// Incoming beats per transition beat: 1 normally, 2 when the incoming track is
    /// matched at double time, 0.5 at half time (review decision 1).
    public var incomingBeatRatio: Double

    public init(incomingRate: Double, returnToNativeBeats: Double = 0, rampOutgoingToRate: Double? = nil,
                incomingBeatRatio: Double = 1) {
        self.incomingRate = incomingRate
        self.returnToNativeBeats = returnToNativeBeats
        self.rampOutgoingToRate = rampOutgoingToRate
        self.incomingBeatRatio = incomingBeatRatio
    }
}

/// A complete, executable transition.
public struct TransitionRecipe: Codable, Sendable, Equatable {
    public var kind: TransitionKind
    /// Total length in outgoing-deck beats.
    public var lengthBeats: Double
    /// Incoming track beat index that must coincide with transition beat 0
    /// (normally a phrase-start downbeat in the incoming track's intro).
    public var incomingEntryBeat: Int
    /// Beat (in transition beats) at which the incoming deck starts playing.
    /// Negative values = start early, inaudible (pre-roll to settle phase lock).
    public var incomingStartBeat: Double
    /// Whether the scheduler must hold beat/phase lock during the overlap.
    public var requiresBeatMatch: Bool
    public var tempo: TempoPlan
    public var lanes: [AutomationLane]
    public var fxEvents: [FXEvent]
    /// Human-readable summary for the UI, e.g. "32-beat EQ blend · bass swap on 17".
    public var summary: String
    /// AI DJ (M8): the special moment this recipe decorates its base kind with (nil for every ordinary recipe).
    public var moment: TransitionMoment?

    public init(kind: TransitionKind, lengthBeats: Double, incomingEntryBeat: Int, incomingStartBeat: Double,
                requiresBeatMatch: Bool, tempo: TempoPlan, lanes: [AutomationLane], fxEvents: [FXEvent], summary: String,
                moment: TransitionMoment? = nil) {
        self.moment = moment
        self.kind = kind
        self.lengthBeats = lengthBeats
        self.incomingEntryBeat = incomingEntryBeat
        self.incomingStartBeat = incomingStartBeat
        self.requiresBeatMatch = requiresBeatMatch
        self.tempo = tempo
        self.lanes = lanes
        self.fxEvents = fxEvents.sorted { $0.beat < $1.beat }
        self.summary = summary
    }
}
