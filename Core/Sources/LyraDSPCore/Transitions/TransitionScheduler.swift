import Foundation
import Synchronization
import LyraCore

// MARK: - Public status

/// Snapshot of the transition scheduler, polled by the app (~30 Hz).
public struct TransitionStatus: Sendable, Equatable {
    /// True from `startTransition` (armed, possibly still waiting for its
    /// start frame) until the transition finishes or is cancelled.
    public var isActive: Bool
    /// Current transition beat (beat 0 = the `startFrame` passed to
    /// `startTransition`); negative before that frame. After completion it is
    /// the recipe's `lengthBeats`; after a cancel, the beat it stopped at.
    public var beat: Double
    /// True once the transition ran to completion. Stays true until the next
    /// `startTransition`.
    public var finished: Bool
    /// Playback rates the app must forward to tap (YouTube) decks. `nil` for a
    /// local deck (the engine applies those itself) or when no rate is
    /// requested. Keeps updating during the post-transition return-to-native
    /// glide.
    public var requestedRates: (outgoing: Double?, incoming: Double?)
    /// Effective parameters at the moment the transition ended (completion or
    /// cancel), so the app can sync its UI state. `crossfader` is the engine's
    /// crossfader position (-1 = deck A ... +1 = deck B). `nil` until a
    /// transition has ended.
    public var finalParams: (outgoing: DeckChannelParams, incoming: DeckChannelParams, crossfader: Float)?

    public init(
        isActive: Bool = false,
        beat: Double = 0,
        finished: Bool = false,
        requestedRates: (outgoing: Double?, incoming: Double?) = (nil, nil),
        finalParams: (outgoing: DeckChannelParams, incoming: DeckChannelParams, crossfader: Float)? = nil
    ) {
        self.isActive = isActive
        self.beat = beat
        self.finished = finished
        self.requestedRates = requestedRates
        self.finalParams = finalParams
    }

    public static func == (lhs: TransitionStatus, rhs: TransitionStatus) -> Bool {
        guard lhs.isActive == rhs.isActive, lhs.beat == rhs.beat, lhs.finished == rhs.finished,
              lhs.requestedRates.outgoing == rhs.requestedRates.outgoing,
              lhs.requestedRates.incoming == rhs.requestedRates.incoming else { return false }
        switch (lhs.finalParams, rhs.finalParams) {
        case (nil, nil):
            return true
        case let (l?, r?):
            return l.outgoing == r.outgoing && l.incoming == r.incoming && l.crossfader == r.crossfader
        default:
            return false
        }
    }
}

// MARK: - Parameter slots

/// Flat index space for every automatable parameter (17 slots).
/// Slot 0 is the crossfader; slots 1...16 are `1 + kind * 2 + role` with
/// role 0 = outgoing, 1 = incoming.
enum TransitionSlot {
    static let count = 17
    static let crossfader = 0

    // Kinds (the `k` in `1 + 2k + role`).
    static let kFader = 0, kLow = 1, kMid = 2, kHigh = 3, kFilter = 4, kFXWet = 5, kTrim = 6, kRate = 7

    @inline(__always) static func slot(kind: Int, role: Int) -> Int { 1 + kind * 2 + role }
    @inline(__always) static func kind(of slot: Int) -> Int { (slot - 1) >> 1 }
    @inline(__always) static func role(of slot: Int) -> Int { (slot - 1) & 1 }

    static func slot(for target: AutomationTarget) -> Int {
        func r(_ role: TransitionRole) -> Int { role == .outgoing ? 0 : 1 }
        switch target {
        case .crossfaderToIncoming: return crossfader
        case .channelFader(let role): return slot(kind: kFader, role: r(role))
        case .eqLow(let role): return slot(kind: kLow, role: r(role))
        case .eqMid(let role): return slot(kind: kMid, role: r(role))
        case .eqHigh(let role): return slot(kind: kHigh, role: r(role))
        case .filter(let role): return slot(kind: kFilter, role: r(role))
        case .fxWet(let role): return slot(kind: kFXWet, role: r(role))
        case .trimDB(let role): return slot(kind: kTrim, role: r(role))
        case .playbackRate(let role): return slot(kind: kRate, role: r(role))
        }
    }

    /// Gain-like slots: an instantaneous `.step` would click, so steps become
    /// a short linear ramp that ENDS on the step's beat (the new level is fully
    /// in place on the beat, e.g. the downbeat of a cut).
    static func isGainLike(_ slot: Int) -> Bool {
        if slot == crossfader { return true }
        let k = kind(of: slot)
        return k == kFader || k == kFXWet || k == kTrim
    }

    static func clamp(_ slot: Int, _ value: Float) -> Float {
        if slot == crossfader { return min(1, max(0, value)) }
        switch kind(of: slot) {
        case kFader, kFXWet: return min(1, max(0, value))
        case kLow, kMid, kHigh: return min(2, max(0, value))
        case kFilter: return min(1, max(-1, value))
        case kTrim: return min(12, max(-12, value))
        default: return min(1.5, max(0.5, value))   // playback rate (matches LocalDeckPlayer)
        }
    }
}

// MARK: - Compiled timeline

/// One piecewise segment of a lane, in frames relative to the transition's
/// beat-0 frame. Before the first ramp a lane holds the captured baseline; a
/// ramp's value after `f1` holds `v1` until the next ramp begins. `v0 == NaN`
/// means "start from the baseline value" (first ramp of a lane).
struct TransitionRamp {
    var f0: Int64
    var f1: Int64
    var v0: Float
    var v1: Float
    var curve: AutomationCurve
}

struct TransitionLane {
    var slot: Int
    var first: Int      // index of the lane's first ramp
    var count: Int
    var cursor: Int     // render-thread cursor: last ramp whose f0 <= current time (-1 = none)
}

struct TransitionEvent {
    /// 0 = FX change, 1 = incoming deck starts playing.
    var kind: UInt8
    var role: UInt8
    var frame: Int64
    var enabled: Bool
    var hasMode: Bool
    var mode: DeckFXMode
    var hasFraction: Bool
    var fraction: Double
}

/// Flat, pointer-based view of a compiled transition. All storage is owned by
/// `CompiledTransition`; the render thread copies this struct (no ARC, no
/// allocation) and only mutates lane cursors through the pointers.
struct TimelineView {
    var startFrame: Int64        // absolute engine frame of transition beat 0
    var activationRel: Int64     // <= 0: first frame the timeline acts (baseline capture)
    var endRel: Int64            // transition length in frames
    var incomingStartRel: Int64  // frame the incoming deck begins playing
    var framesPerBeat: Double
    var bpmOverride: Double      // FX tempo during the transition
    var outgoingIsA: Bool
    var tailFrames: Int64        // return-to-native glide length after the end (0 = none)
    var laneMask: UInt32
    var ramps: UnsafeMutablePointer<TransitionRamp>
    var lanes: UnsafeMutablePointer<TransitionLane>
    var laneCount: Int
    var slotLane: UnsafeMutablePointer<Int32>   // slot -> lane index or -1
    var events: UnsafeMutablePointer<TransitionEvent>
    var eventCount: Int
    var breaks: UnsafeMutablePointer<Int64>     // sorted unique breakpoints (frames)
    var breakCount: Int
}

/// Owner of a compiled timeline's memory. Created on the control thread; kept
/// alive there until the render thread is provably done with it.
final class CompiledTransition: @unchecked Sendable {
    let view: TimelineView
    let lengthBeats: Double
    let framesPerBeat: Double
    let startFrame: UInt64

    private init(view: TimelineView, lengthBeats: Double, framesPerBeat: Double, startFrame: UInt64) {
        self.view = view
        self.lengthBeats = lengthBeats
        self.framesPerBeat = framesPerBeat
        self.startFrame = startFrame
    }

    deinit {
        view.ramps.deallocate()
        view.lanes.deallocate()
        view.slotLane.deallocate()
        view.events.deallocate()
        view.breaks.deallocate()
    }

    /// Minimum ramp length (5 ms at 48 kHz) used to realize a `.step` on
    /// gain-like targets without a click.
    static let stepRampFrames: Int64 = 240

    /// Compiles `recipe` into flat arrays. Returns nil for an unusable recipe
    /// (non-positive or non-finite length/tempo).
    static func compile(
        _ recipe: TransitionRecipe,
        outgoing: DeckID,
        startFrame: UInt64,
        framesPerBeat: Double,
        sampleRate: Double
    ) -> CompiledTransition? {
        guard framesPerBeat.isFinite, framesPerBeat > 0,
              recipe.lengthBeats.isFinite, recipe.lengthBeats > 0,
              recipe.incomingStartBeat.isFinite else { return nil }

        func frame(_ beat: Double) -> Int64 {
            guard beat.isFinite else { return 0 }
            return Int64((beat * framesPerBeat).rounded())
        }
        let endRel = frame(recipe.lengthBeats)
        guard endRel >= 1 else { return nil }

        // 1. Lanes -> ramps. A later lane for the same target replaces an earlier one.
        var rampsBySlot: [Int: [TransitionRamp]] = [:]
        for lane in recipe.lanes {
            let slot = TransitionSlot.slot(for: lane.target)
            let points = lane.points
                .filter { $0.beat.isFinite && $0.value.isFinite }
                .sorted { $0.beat < $1.beat }
            guard !points.isEmpty else { continue }
            rampsBySlot[slot] = compileLane(points: points, slot: slot, frameOf: frame)
        }

        // 2. Events and the incoming-start frame.
        let incomingStartRel = frame(recipe.incomingStartBeat)
        var events: [TransitionEvent] = []
        for event in recipe.fxEvents where event.beat.isFinite {
            events.append(TransitionEvent(
                kind: 0, role: event.role == .outgoing ? 0 : 1, frame: frame(event.beat),
                enabled: event.enabled, hasMode: event.mode != nil, mode: event.mode ?? .echoOut,
                hasFraction: event.beatFraction != nil, fraction: event.beatFraction ?? 0.75
            ))
        }
        events.append(TransitionEvent(
            kind: 1, role: 1, frame: incomingStartRel, enabled: true,
            hasMode: false, mode: .echoOut, hasFraction: false, fraction: 0
        ))
        events = events.enumerated()
            .sorted { $0.element.frame != $1.element.frame ? $0.element.frame < $1.element.frame : $0.offset < $1.offset }
            .map { $0.element }

        // 3. Timeline start: earliest thing that acts (never later than beat 0).
        var activation: Int64 = 0
        for ramps in rampsBySlot.values { for r in ramps { activation = min(activation, r.f0) } }
        for e in events { activation = min(activation, e.frame) }

        // 4. Tempo plan as synthetic rate lanes (a recipe lane for the slot wins).
        let outRateSlot = TransitionSlot.slot(kind: TransitionSlot.kRate, role: 0)
        let inRateSlot = TransitionSlot.slot(kind: TransitionSlot.kRate, role: 1)
        if rampsBySlot[inRateSlot] == nil {
            let rate = TransitionSlot.clamp(inRateSlot, Float(recipe.tempo.incomingRate.isFinite ? recipe.tempo.incomingRate : 1))
            rampsBySlot[inRateSlot] = [TransitionRamp(f0: activation, f1: activation, v0: .nan, v1: rate, curve: .linear)]
        }
        if rampsBySlot[outRateSlot] == nil, let target = recipe.tempo.rampOutgoingToRate, target.isFinite {
            let rate = TransitionSlot.clamp(outRateSlot, Float(target))
            rampsBySlot[outRateSlot] = [TransitionRamp(f0: 0, f1: endRel, v0: .nan, v1: rate, curve: .linear)]
        }

        // 5. Flatten into pointer storage.
        let orderedSlots = rampsBySlot.keys.sorted()
        let totalRamps = orderedSlots.reduce(0) { $0 + (rampsBySlot[$1]?.count ?? 0) }
        let rampStorage = UnsafeMutablePointer<TransitionRamp>.allocate(capacity: max(1, totalRamps))
        let laneStorage = UnsafeMutablePointer<TransitionLane>.allocate(capacity: max(1, orderedSlots.count))
        let slotLane = UnsafeMutablePointer<Int32>.allocate(capacity: TransitionSlot.count)
        slotLane.initialize(repeating: -1, count: TransitionSlot.count)

        var breakSet: Set<Int64> = [activation, endRel, 0]
        var rampIndex = 0
        var laneMask: UInt32 = 0
        for (laneIndex, slot) in orderedSlots.enumerated() {
            let ramps = rampsBySlot[slot] ?? []
            laneStorage[laneIndex] = TransitionLane(slot: slot, first: rampIndex, count: ramps.count, cursor: -1)
            for r in ramps {
                rampStorage[rampIndex] = r
                rampIndex += 1
                breakSet.insert(r.f0)
                breakSet.insert(r.f1)
            }
            slotLane[slot] = Int32(laneIndex)
            laneMask |= UInt32(1) << UInt32(slot)
        }
        for e in events { breakSet.insert(e.frame) }
        let sortedBreaks = breakSet.sorted()

        let eventStorage = UnsafeMutablePointer<TransitionEvent>.allocate(capacity: max(1, events.count))
        for (i, e) in events.enumerated() { eventStorage[i] = e }
        let breakStorage = UnsafeMutablePointer<Int64>.allocate(capacity: max(1, sortedBreaks.count))
        for (i, b) in sortedBreaks.enumerated() { breakStorage[i] = b }

        let tail = recipe.tempo.returnToNativeBeats
        let view = TimelineView(
            startFrame: Int64(clamping: startFrame),
            activationRel: activation,
            endRel: endRel,
            incomingStartRel: incomingStartRel,
            framesPerBeat: framesPerBeat,
            bpmOverride: sampleRate * 60.0 / framesPerBeat,
            outgoingIsA: outgoing == .a,
            tailFrames: tail.isFinite && tail > 0 ? frame(tail) : 0,
            laneMask: laneMask,
            ramps: rampStorage,
            lanes: laneStorage,
            laneCount: orderedSlots.count,
            slotLane: slotLane,
            events: eventStorage,
            eventCount: events.count,
            breaks: breakStorage,
            breakCount: sortedBreaks.count
        )
        return CompiledTransition(view: view, lengthBeats: recipe.lengthBeats, framesPerBeat: framesPerBeat, startFrame: startFrame)
    }

    /// Points -> ramps. The first point (and every `.step` point) is a jump to
    /// its value; gain-like targets realize jumps as a ramp of up to
    /// `stepRampFrames` ending on the point's frame.
    private static func compileLane(points: [AutomationPoint], slot: Int, frameOf frame: (Double) -> Int64) -> [TransitionRamp] {
        var ramps: [TransitionRamp] = []
        ramps.reserveCapacity(points.count)
        let gainLike = TransitionSlot.isGainLike(slot)
        var prevFrame = Int64.min
        var prevValue = Float.nan
        for (i, point) in points.enumerated() {
            let f = frame(point.beat)
            let v = TransitionSlot.clamp(slot, point.value)
            if i == 0 || point.curve == .step {
                var f0 = f
                if gainLike {
                    f0 = f - stepRampFrames
                    if i > 0 { f0 = max(f0, prevFrame) }
                }
                ramps.append(TransitionRamp(f0: f0, f1: f, v0: i == 0 ? .nan : prevValue, v1: v, curve: .linear))
            } else {
                ramps.append(TransitionRamp(f0: prevFrame, f1: max(prevFrame, f), v0: prevValue, v1: v, curve: point.curve))
            }
            prevFrame = max(prevFrame == Int64.min ? f : prevFrame, f)
            prevValue = v
        }
        return ramps
    }
}

// MARK: - Lane math

enum TransitionMath {
    @inline(__always)
    static func shape(_ curve: AutomationCurve, _ u: Float, rising: Bool) -> Float {
        switch curve {
        case .step, .linear:
            return u
        case .easeInOut:
            return u * u * (3 - 2 * u)
        case .equalPower:
            // Rising gains follow sin, falling gains follow cos, so an outgoing/incoming pair
            // with the same span keeps constant power (sin² + cos² = 1).
            return rising ? sinf(u * (.pi / 2)) : 1 - cosf(u * (.pi / 2))
        case .exponential:
            // Slow start, accelerating sweep (k = 3).
            return (expf(3 * u) - 1) / 19.085537   // e^3 - 1
        }
    }

    /// Value of the ramp at cursor `c` at time `t` (`c < 0` = before any ramp).
    @inline(__always)
    static func value(_ ramps: UnsafeMutablePointer<TransitionRamp>, _ c: Int, _ t: Int64, baseline: Float) -> Float {
        if c < 0 { return baseline }
        let r = ramps[c]
        if t >= r.f1 { return r.v1 }
        let v0 = r.v0.isNaN ? baseline : r.v0
        let u = Float(t - r.f0) / Float(r.f1 - r.f0)
        return v0 + (r.v1 - v0) * shape(r.curve, u, rising: r.v1 >= v0)
    }

    /// Writes one automated value into the matching deck parameter.
    @inline(__always)
    static func set(kind: Int, _ v: Float, _ p: inout DeckChannelParams) {
        switch kind {
        case TransitionSlot.kFader: p.channelFader = v
        case TransitionSlot.kLow: p.eqLow = v; p.killLow = false
        case TransitionSlot.kMid: p.eqMid = v; p.killMid = false
        case TransitionSlot.kHigh: p.eqHigh = v; p.killHigh = false
        case TransitionSlot.kFilter: p.filter = v
        case TransitionSlot.kFXWet: p.fxWet = v
        case TransitionSlot.kTrim: p.trimDB = v
        default: break   // playback rate lives outside DeckChannelParams
        }
    }

    @inline(__always)
    static func read(kind: Int, _ p: DeckChannelParams) -> Float {
        switch kind {
        case TransitionSlot.kFader: return p.channelFader
        case TransitionSlot.kLow: return p.eqLow
        case TransitionSlot.kMid: return p.eqMid
        case TransitionSlot.kHigh: return p.eqHigh
        case TransitionSlot.kFilter: return p.filter
        case TransitionSlot.kFXWet: return p.fxWet
        case TransitionSlot.kTrim: return p.trimDB
        default: return 0
        }
    }

    @inline(__always)
    static func crossfaderPosition(forIncomingShare v: Float, outgoingIsA: Bool) -> Float {
        outgoingIsA ? (-1 + 2 * v) : (1 - 2 * v)
    }

    @inline(__always)
    static func incomingShare(forCrossfader x: Float, outgoingIsA: Bool) -> Float {
        outgoingIsA ? (x + 1) * 0.5 : (1 - x) * 0.5
    }

    /// Applies the values of every slot in `mask` onto the deck/crossfader state.
    @inline(__always)
    static func apply(
        values: UnsafePointer<Float>, mask: UInt32, outgoingIsA: Bool,
        a: inout DeckChannelParams, b: inout DeckChannelParams, crossfader: inout Float
    ) {
        var m = mask
        while m != 0 {
            let s = m.trailingZeroBitCount
            m &= m &- 1
            let v = values[s]
            if v.isNaN { continue }
            if s == TransitionSlot.crossfader {
                crossfader = crossfaderPosition(forIncomingShare: v, outgoingIsA: outgoingIsA)
                continue
            }
            let kind = TransitionSlot.kind(of: s)
            if kind == TransitionSlot.kRate { continue }
            let toA = (TransitionSlot.role(of: s) == 0) == outgoingIsA
            if toA { set(kind: kind, v, &a) } else { set(kind: kind, v, &b) }
        }
    }
}

/// Discrete FX state driven by `FXEvent`s (persists until the transition ends).
struct TransitionFXOverlay {
    var touched = false
    var enabled = false
    var hasMode = false
    var mode: DeckFXMode = .echoOut
    var hasFraction = false
    var fraction: Double = 0.75

    @inline(__always)
    func apply(to p: inout DeckChannelParams) {
        guard touched else { return }
        p.fxEnabled = enabled
        if hasMode { p.fxMode = mode }
        if hasFraction { p.fxBeatFraction = fraction }
    }
}

/// One contiguous stretch of master rendering with constant (per-piece) parameters.
struct TransitionPiece {
    var frames: Int
    var a: DeckChannelParams
    var b: DeckChannelParams
    /// Crossfader position at the first and one-past-last frame of the piece.
    var crossStart: Float
    var crossEnd: Float
    /// Channel-fader value at the end of the piece (the start value is `a/b.channelFader`).
    var faderEndA: Float
    var faderEndB: Float
    /// FX tempo override while a transition runs (0 = use the deck BPM).
    var bpmOverride: Double
}

/// Test probe record (one per rendered piece).
struct TransitionProbeEntry {
    var frame: UInt64
    var frames: Int
    var a: DeckChannelParams
    var b: DeckChannelParams
    var crossStart: Float
    var crossEnd: Float
}

// MARK: - Runtime

/// Transition state shared between the control thread and the render thread.
///
/// Threading contract:
/// - `arm`, `requestCancel`, `status`, `bind` run on a control thread WITH the engine's
///   `stateLock` held.
/// - `adoptPending`, `commitHold` run on the render thread inside the engine's
///   `stateLock.try()` block.
/// - `nextPiece` (and everything it calls) runs only on the render thread, never blocks
///   and never allocates.
/// The phase, rate and cancel words are atomics; the finals record is published with a
/// release store of the phase and read after an acquire load.
final class TransitionRuntime: @unchecked Sendable {

    // Phase values.
    static let idle = 0, armed = 1, running = 2, finished = 3, cancelled = 4

    private struct Finals {
        var a = DeckChannelParams()
        var b = DeckChannelParams()
        var crossfader: Float = 0
        var outgoingIsA = true
        var beat: Double = 0
    }

    // MARK: Cross-thread state
    let phase = Atomic<Int>(0)
    private let cancelFlag = Atomic<Bool>(false)
    private let requestedOutgoing = Atomic<Double>(.nan)
    private let requestedIncoming = Atomic<Double>(.nan)
    private let finals: UnsafeMutablePointer<Finals>

    // MARK: Control-side state (stateLock)
    private var owner: CompiledTransition?
    private var pending: TimelineView?
    private var controlStart: UInt64 = 0
    private var controlFramesPerBeat: Double = 1
    private var controlLengthBeats: Double = 0
    private var playerA: LocalDeckPlayer?
    private var playerB: LocalDeckPlayer?

    // MARK: Render-thread state
    private var tl: TimelineView?
    private var state = 0                         // 0 none, 1 waiting for activation, 2 running
    private var evCursor = 0
    private var brkCursor = 0
    private let baseValues: UnsafeMutablePointer<Float>
    private let values: UnsafeMutablePointer<Float>
    private var fxOutgoing = TransitionFXOverlay()
    private var fxIncoming = TransitionFXOverlay()
    private var incomingStarted = false

    private var holdActive = false
    private var holdMask: UInt32 = 0
    private var holdOutgoingIsA = true
    private let holdValues: UnsafeMutablePointer<Float>
    private var holdFXOutgoing = TransitionFXOverlay()
    private var holdFXIncoming = TransitionFXOverlay()

    private var tailActive = false
    private var tailStart: Int64 = 0
    private var tailFrames: Int64 = 0
    private var tailFrom: Float = 1
    private var tailDeckIsA = false
    private var tailOutgoingIsA = true

    // Test probe (enabled only by tests, before rendering starts).
    private var probe: UnsafeMutablePointer<TransitionProbeEntry>?
    private var probeCapacity = 0
    private var probeCount = 0

    static let maxPieceFrames = 128

    init() {
        finals = .allocate(capacity: 1)
        finals.initialize(to: Finals())
        baseValues = .allocate(capacity: TransitionSlot.count)
        baseValues.initialize(repeating: 0, count: TransitionSlot.count)
        values = .allocate(capacity: TransitionSlot.count)
        values.initialize(repeating: 0, count: TransitionSlot.count)
        holdValues = .allocate(capacity: TransitionSlot.count)
        holdValues.initialize(repeating: 0, count: TransitionSlot.count)
    }

    deinit {
        finals.deallocate()
        baseValues.deallocate()
        values.deallocate()
        holdValues.deallocate()
        probe?.deallocate()
    }

    // MARK: Control side (stateLock held)

    func bind(playerA: LocalDeckPlayer, playerB: LocalDeckPlayer) {
        // Bind once: the render thread reads these references while a transition runs.
        guard self.playerA == nil else { return }
        self.playerA = playerA
        self.playerB = playerB
    }

    /// Arms `compiled`. False if a transition is already armed or running.
    func arm(_ compiled: CompiledTransition) -> Bool {
        let current = phase.load(ordering: .acquiring)
        guard current != Self.armed, current != Self.running else { return false }
        owner = compiled           // the previous timeline is no longer referenced by the render thread
        pending = compiled.view
        controlStart = compiled.startFrame
        controlFramesPerBeat = compiled.framesPerBeat
        controlLengthBeats = compiled.lengthBeats
        cancelFlag.store(false, ordering: .relaxed)
        requestedOutgoing.store(.nan, ordering: .relaxed)
        requestedIncoming.store(.nan, ordering: .relaxed)
        phase.store(Self.armed, ordering: .releasing)
        return true
    }

    func requestCancel() {
        if pending != nil {          // never reached the render thread
            pending = nil
            phase.store(Self.idle, ordering: .releasing)
            return
        }
        cancelFlag.store(true, ordering: .releasing)   // also stops a post-transition rate glide
    }

    func status(engineFrame: UInt64) -> TransitionStatus {
        let p = phase.load(ordering: .acquiring)
        let rOut = requestedOutgoing.load(ordering: .relaxed)
        let rIn = requestedIncoming.load(ordering: .relaxed)
        var status = TransitionStatus()
        status.requestedRates = (rOut.isNaN ? nil : rOut, rIn.isNaN ? nil : rIn)
        switch p {
        case Self.armed, Self.running:
            status.isActive = true
            status.beat = (Double(engineFrame) - Double(controlStart)) / controlFramesPerBeat
        case Self.finished, Self.cancelled:
            let f = finals.pointee
            status.finished = p == Self.finished
            status.beat = f.beat
            status.finalParams = f.outgoingIsA ? (f.a, f.b, f.crossfader) : (f.b, f.a, f.crossfader)
        default:
            break
        }
        return status
    }

    // MARK: Render side, called inside the stateLock.try() block

    func adoptPending() {
        guard let view = pending else { return }
        pending = nil
        tl = view
        state = 1
        evCursor = 0
        brkCursor = 0
        incomingStarted = false
        fxOutgoing = TransitionFXOverlay()
        fxIncoming = TransitionFXOverlay()
        for i in 0..<view.laneCount { view.lanes[i].cursor = -1 }
        tailActive = false
    }

    /// Writes held (finished/cancelled) automation values into the control-side params so
    /// the app's snapshot agrees with what the render thread has been applying.
    func commitHold(a: inout DeckChannelParams, b: inout DeckChannelParams, master: inout MasterMixerParams) {
        guard holdActive else { return }
        var cross = master.crossfader
        applyHold(a: &a, b: &b, crossfader: &cross)
        master.crossfader = cross
        holdActive = false
    }

    // MARK: Render side

    @inline(__always)
    private func applyHold(a: inout DeckChannelParams, b: inout DeckChannelParams, crossfader: inout Float) {
        TransitionMath.apply(values: holdValues, mask: holdMask, outgoingIsA: holdOutgoingIsA,
                             a: &a, b: &b, crossfader: &crossfader)
        if holdOutgoingIsA {
            holdFXOutgoing.apply(to: &a); holdFXIncoming.apply(to: &b)
        } else {
            holdFXOutgoing.apply(to: &b); holdFXIncoming.apply(to: &a)
        }
    }

    /// Plans the next stretch of rendering starting at absolute engine frame `absFrame`
    /// (at most `remaining` frames). Idle fast path: a few loads and branches.
    func nextPiece(
        absFrame: UInt64, remaining: Int,
        a inA: DeckChannelParams, b inB: DeckChannelParams, crossfader inCross: Float,
        isLocalA: Bool, isLocalB: Bool
    ) -> TransitionPiece {
        var a = inA
        var b = inB
        var cross = inCross
        let now = Int64(clamping: absFrame)

        if holdActive { applyHold(a: &a, b: &b, crossfader: &cross) }

        if cancelFlag.load(ordering: .acquiring) {
            cancelFlag.store(false, ordering: .relaxed)
            handleCancel(now: now, a: a, b: b, cross: cross, isLocalA: isLocalA, isLocalB: isLocalB)
            if holdActive { a = inA; b = inB; cross = inCross; applyHold(a: &a, b: &b, crossfader: &cross) }
        }

        var piece = TransitionPiece(
            frames: remaining, a: a, b: b, crossStart: cross, crossEnd: cross,
            faderEndA: a.channelFader, faderEndB: b.channelFader, bpmOverride: 0
        )

        if let view = tl {
            if state == 1 {
                let activationAbs = view.startFrame + view.activationRel
                if now < activationAbs {
                    piece.frames = max(1, min(remaining, Int(min(activationAbs - now, Int64(Int32.max)))))
                } else {
                    activate(view: view, a: a, b: b, cross: cross, isLocalA: isLocalA, isLocalB: isLocalB)
                }
            }
            if state == 2 {
                let t = now - view.startFrame
                if t >= view.endRel {
                    conclude(view: view, t: view.endRel, cancelled: false, now: now,
                             a: a, b: b, cross: cross, isLocalA: isLocalA, isLocalB: isLocalB)
                    if holdActive { a = inA; b = inB; cross = inCross; applyHold(a: &a, b: &b, crossfader: &cross) }
                    piece = TransitionPiece(
                        frames: remaining, a: a, b: b, crossStart: cross, crossEnd: cross,
                        faderEndA: a.channelFader, faderEndB: b.channelFader, bpmOverride: 0
                    )
                } else {
                    runPiece(view: view, t: t, now: now, remaining: remaining, a: a, b: b, cross: cross,
                             isLocalA: isLocalA, isLocalB: isLocalB, piece: &piece)
                    recordProbe(absFrame: absFrame, piece: piece)
                    return piece
                }
            }
        }

        if tailActive {
            advanceTail(now: now, isLocalA: isLocalA, isLocalB: isLocalB)
            if tailActive { piece.frames = max(1, min(piece.frames, Self.maxPieceFrames)) }
        }
        recordProbe(absFrame: absFrame, piece: piece)
        return piece
    }

    // MARK: Activation / running / conclusion

    private func activate(view: TimelineView, a: DeckChannelParams, b: DeckChannelParams, cross: Float,
                          isLocalA: Bool, isLocalB: Bool) {
        tailActive = false
        // Baseline = the deck/master state at the first active frame.
        for s in 0..<TransitionSlot.count {
            if s == TransitionSlot.crossfader {
                baseValues[s] = TransitionMath.incomingShare(forCrossfader: cross, outgoingIsA: view.outgoingIsA)
                continue
            }
            let kind = TransitionSlot.kind(of: s)
            let role = TransitionSlot.role(of: s)
            let deckIsA = (role == 0) == view.outgoingIsA
            if kind == TransitionSlot.kRate {
                let isLocal = deckIsA ? isLocalA : isLocalB
                let player = deckIsA ? playerA : playerB
                baseValues[s] = (isLocal && player != nil) ? Float(player!.playbackRate) : 1
            } else {
                baseValues[s] = TransitionMath.read(kind: kind, deckIsA ? a : b)
            }
        }
        for s in 0..<TransitionSlot.count { values[s] = baseValues[s] }
        state = 2
        phase.store(Self.running, ordering: .releasing)
    }

    /// Evaluates every lane (right-limit) at `t` into `values`.
    @inline(__always)
    private func evaluateLanes(view: TimelineView, t: Int64) {
        for i in 0..<view.laneCount {
            let lanePtr = view.lanes + i
            let slot = lanePtr.pointee.slot
            let ramps = view.ramps + lanePtr.pointee.first
            let count = lanePtr.pointee.count
            var c = lanePtr.pointee.cursor
            while c + 1 < count && ramps[c + 1].f0 <= t { c += 1 }
            lanePtr.pointee.cursor = c
            values[slot] = TransitionMath.value(ramps, c, t, baseline: baseValues[slot])
        }
    }

    /// Left-limit value of the lane for `slot` at `t` (> the time of the last right-limit eval).
    @inline(__always)
    private func leftLimit(view: TimelineView, slot: Int, t: Int64) -> Float? {
        let li = Int(view.slotLane[slot])
        guard li >= 0 else { return nil }
        let lanePtr = view.lanes + li
        let ramps = view.ramps + lanePtr.pointee.first
        let count = lanePtr.pointee.count
        var c = lanePtr.pointee.cursor
        while c + 1 < count && ramps[c + 1].f0 < t { c += 1 }
        return TransitionMath.value(ramps, c, t, baseline: baseValues[slot])
    }

    private func applyEvents(view: TimelineView, upTo t: Int64, isLocalA: Bool, isLocalB: Bool) {
        while evCursor < view.eventCount && view.events[evCursor].frame <= t {
            let e = view.events[evCursor]
            evCursor += 1
            if e.kind == 1 {
                if !incomingStarted {
                    incomingStarted = true
                    let incomingIsA = !view.outgoingIsA
                    if (incomingIsA ? isLocalA : isLocalB), let player = incomingIsA ? playerA : playerB, !player.isPlaying {
                        player.isPlaying = true
                    }
                }
                continue
            }
            var ov = e.role == 0 ? fxOutgoing : fxIncoming
            ov.touched = true
            ov.enabled = e.enabled
            if e.hasMode { ov.hasMode = true; ov.mode = e.mode }
            if e.hasFraction { ov.hasFraction = true; ov.fraction = e.fraction }
            if e.role == 0 { fxOutgoing = ov } else { fxIncoming = ov }
        }
    }

    @inline(__always)
    private func applyOverlays(view: TimelineView, a: inout DeckChannelParams, b: inout DeckChannelParams) {
        if view.outgoingIsA {
            fxOutgoing.apply(to: &a); fxIncoming.apply(to: &b)
        } else {
            fxOutgoing.apply(to: &b); fxIncoming.apply(to: &a)
        }
    }

    /// Drives playback rates: local decks directly, tap decks through the requested-rate atomics.
    @inline(__always)
    private func applyRates(view: TimelineView, isLocalA: Bool, isLocalB: Bool) {
        for role in 0..<2 {
            let slot = TransitionSlot.slot(kind: TransitionSlot.kRate, role: role)
            guard view.slotLane[slot] >= 0 else { continue }
            let v = values[slot]
            if v.isNaN { continue }
            let deckIsA = (role == 0) == view.outgoingIsA
            setRate(Double(v), role: role, deckIsA: deckIsA, isLocal: deckIsA ? isLocalA : isLocalB)
        }
    }

    @inline(__always)
    private func setRate(_ rate: Double, role: Int, deckIsA: Bool, isLocal: Bool) {
        if isLocal {
            (deckIsA ? playerA : playerB)?.playbackRate = rate
        } else if role == 0 {
            requestedOutgoing.store(rate, ordering: .relaxed)
        } else {
            requestedIncoming.store(rate, ordering: .relaxed)
        }
    }

    private func runPiece(
        view: TimelineView, t: Int64, now: Int64, remaining: Int,
        a inA: DeckChannelParams, b inB: DeckChannelParams, cross inCross: Float,
        isLocalA: Bool, isLocalB: Bool, piece: inout TransitionPiece
    ) {
        applyEvents(view: view, upTo: t, isLocalA: isLocalA, isLocalB: isLocalB)

        while brkCursor < view.breakCount && view.breaks[brkCursor] <= t { brkCursor += 1 }
        var n = min(Self.maxPieceFrames, remaining, Int(min(view.endRel - t, Int64(Int32.max))))
        if brkCursor < view.breakCount {
            n = min(n, Int(min(view.breaks[brkCursor] - t, Int64(Int32.max))))
        }
        n = max(1, n)

        evaluateLanes(view: view, t: t)

        var a = inA
        var b = inB
        var cross = inCross
        TransitionMath.apply(values: values, mask: view.laneMask, outgoingIsA: view.outgoingIsA,
                             a: &a, b: &b, crossfader: &cross)
        applyOverlays(view: view, a: &a, b: &b)

        // Per-sample interpolation endpoints (left limit at the piece end).
        let t1 = t + Int64(n)
        var crossEnd = cross
        if let v = leftLimit(view: view, slot: TransitionSlot.crossfader, t: t1) {
            crossEnd = TransitionMath.crossfaderPosition(forIncomingShare: v, outgoingIsA: view.outgoingIsA)
        }
        var faderEndOut = view.outgoingIsA ? a.channelFader : b.channelFader
        var faderEndIn = view.outgoingIsA ? b.channelFader : a.channelFader
        if let v = leftLimit(view: view, slot: TransitionSlot.slot(kind: TransitionSlot.kFader, role: 0), t: t1) { faderEndOut = v }
        if let v = leftLimit(view: view, slot: TransitionSlot.slot(kind: TransitionSlot.kFader, role: 1), t: t1) { faderEndIn = v }

        applyRates(view: view, isLocalA: isLocalA, isLocalB: isLocalB)

        piece = TransitionPiece(
            frames: n, a: a, b: b, crossStart: cross, crossEnd: crossEnd,
            faderEndA: view.outgoingIsA ? faderEndOut : faderEndIn,
            faderEndB: view.outgoingIsA ? faderEndIn : faderEndOut,
            bpmOverride: view.bpmOverride
        )
    }

    private func handleCancel(now: Int64, a: DeckChannelParams, b: DeckChannelParams, cross: Float,
                              isLocalA: Bool, isLocalB: Bool) {
        tailActive = false
        guard let view = tl else { return }
        if state == 2 {
            let t = min(now - view.startFrame, view.endRel)
            conclude(view: view, t: t, cancelled: true, now: now, a: a, b: b, cross: cross,
                     isLocalA: isLocalA, isLocalB: isLocalB)
        } else {                     // still waiting: nothing was captured, nothing to freeze
            tl = nil
            state = 0
            phase.store(Self.idle, ordering: .releasing)
        }
    }

    /// Ends the running transition at transition time `t`: publishes the final parameters,
    /// starts holding them until the control-side params agree, and arms the rate glide.
    private func conclude(view: TimelineView, t: Int64, cancelled: Bool, now: Int64,
                          a inA: DeckChannelParams, b inB: DeckChannelParams, cross inCross: Float,
                          isLocalA: Bool, isLocalB: Bool) {
        applyEvents(view: view, upTo: t, isLocalA: isLocalA, isLocalB: isLocalB)
        evaluateLanes(view: view, t: t)
        var a = inA
        var b = inB
        var cross = inCross
        TransitionMath.apply(values: values, mask: view.laneMask, outgoingIsA: view.outgoingIsA,
                             a: &a, b: &b, crossfader: &cross)
        applyOverlays(view: view, a: &a, b: &b)
        if !cancelled { applyRates(view: view, isLocalA: isLocalA, isLocalB: isLocalB) }

        // Hold: merge with any still-uncommitted hold from a previous transition.
        if holdActive {
            // The new values take precedence for slots the new timeline automates.
            for s in 0..<TransitionSlot.count where (view.laneMask >> UInt32(s)) & 1 == 1 { holdValues[s] = values[s] }
            holdMask |= view.laneMask
        } else {
            for s in 0..<TransitionSlot.count { holdValues[s] = values[s] }
            holdMask = view.laneMask
        }
        holdOutgoingIsA = view.outgoingIsA
        if fxOutgoing.touched || !holdActive { holdFXOutgoing = fxOutgoing }
        if fxIncoming.touched || !holdActive { holdFXIncoming = fxIncoming }
        holdActive = true

        finals.pointee = Finals(
            a: a, b: b, crossfader: cross, outgoingIsA: view.outgoingIsA,
            beat: Double(t) / view.framesPerBeat
        )

        // Return-to-native glide of the incoming deck after a completed transition.
        let inRateSlot = TransitionSlot.slot(kind: TransitionSlot.kRate, role: 1)
        if !cancelled, view.tailFrames > 0, !values[inRateSlot].isNaN {
            tailActive = true
            tailStart = now
            tailFrames = view.tailFrames
            tailFrom = values[inRateSlot]
            tailDeckIsA = !view.outgoingIsA
            tailOutgoingIsA = view.outgoingIsA
        }

        tl = nil
        state = 0
        phase.store(cancelled ? Self.cancelled : Self.finished, ordering: .releasing)
    }

    private func advanceTail(now: Int64, isLocalA: Bool, isLocalB: Bool) {
        let elapsed = now - tailStart
        let u: Float = elapsed >= tailFrames ? 1 : Float(elapsed) / Float(tailFrames)
        let rate = Double(tailFrom + (1 - tailFrom) * u)
        setRate(rate, role: 1, deckIsA: tailDeckIsA, isLocal: tailDeckIsA ? isLocalA : isLocalB)
        if u >= 1 { tailActive = false }
    }

    // MARK: Test probe

    /// Allocates the probe ring. Call from the test thread before rendering.
    func enableProbe(capacity: Int) {
        probe?.deallocate()
        probe = UnsafeMutablePointer<TransitionProbeEntry>.allocate(capacity: max(1, capacity))
        probeCapacity = capacity
        probeCount = 0
    }

    func probeEntries() -> [TransitionProbeEntry] {
        guard let probe else { return [] }
        return Array(UnsafeBufferPointer(start: probe, count: probeCount))
    }

    @inline(__always)
    private func recordProbe(absFrame: UInt64, piece: TransitionPiece) {
        guard probeCapacity > 0, probeCount < probeCapacity, let probe else { return }
        probe[probeCount] = TransitionProbeEntry(
            frame: absFrame, frames: piece.frames, a: piece.a, b: piece.b,
            crossStart: piece.crossStart, crossEnd: piece.crossEnd
        )
        probeCount += 1
    }
}
