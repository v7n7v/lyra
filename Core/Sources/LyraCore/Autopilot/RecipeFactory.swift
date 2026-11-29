import Foundation

// MARK: - Request / layout

/// Where a recipe puts its key moments, so the mix-point finder can place it on the outgoing track.
public struct RecipeLayout: Sendable, Equatable {
    public var kind: TransitionKind
    /// Final (normalised) recipe length in beats.
    public var lengthBeats: Double
    /// Transition beat at which the incoming track first becomes audible. 0 for blends;
    /// for "slam" kinds (echo out, loop roll, riser, spinback, quick cut, reverb wash) it is the
    /// drop beat, with the FX run-up occupying beats before it.
    public var audibleEntryBeat: Double
    /// Beats of outgoing *source audio* needed after `audibleEntryBeat` (the whole blend for
    /// blends; 0 for slam kinds, which silence the source at the drop and let only an FX tail ring).
    public var outgoingSourceTailBeats: Double
}

/// Everything the factory needs to build one recipe.
public struct RecipeRequest: Sendable, Equatable {
    public var kind: TransitionKind
    /// Requested length in beats; normalised per kind (see `RecipeFactory.layout`).
    public var lengthBeats: Double
    /// Incoming beat index (a phrase start) that becomes audible at the layout's audible-entry beat.
    public var incomingPhraseStartBeat: Int
    /// Incoming deck rate that matches its tempo to the outgoing (beat-matched kinds only).
    public var incomingRate: Double
    /// Effective BPMs (including any current playback rate); used by `.tempoRampBlend` and the summary.
    public var outgoingBPM: Double?
    public var incomingBPM: Double?
    /// Maximum inaudible pre-roll; reduced to what the incoming track's audio before the phrase start allows.
    public var preRollBeats: Double
    /// Cut the mids on both decks during the overlap (key-clash-safe blend).
    public var midsCut: Bool
    /// Varies FX flavour (delay type, reverb type, ...) so repeated kinds don't sound identical.
    public var variant: Int
    /// Tempo handling (M7): `.syncThenGlide` glides the incoming back to its own tempo after a synced blend
    /// (the default, the pre-M7 behaviour), `.sync` stays at the matched tempo, `.holdNative` never changes a
    /// tempo (the incoming rate is forced to 1.0 and there is no glide).
    public var tempoMode: AutopilotTempoMode
    /// AI DJ (M8): decorates a slam kind (echo out, reverb wash, loop roll, riser build, spinback) with a moment.
    /// Ignored for every other kind (see `RecipeFactory.supports`).
    public var moment: TransitionMoment?
    /// 0...1: scales a moment's wetness, riser length and brake depth.
    public var intensity: Double

    public init(kind: TransitionKind, lengthBeats: Double, incomingPhraseStartBeat: Int = 0, incomingRate: Double = 1.0,
                outgoingBPM: Double? = nil, incomingBPM: Double? = nil, preRollBeats: Double = 8,
                midsCut: Bool = false, variant: Int = 0, tempoMode: AutopilotTempoMode = .syncThenGlide,
                moment: TransitionMoment? = nil, intensity: Double = 0.5) {
        self.moment = moment
        self.intensity = intensity.isFinite ? min(max(intensity, 0), 1) : 0.5
        self.tempoMode = tempoMode
        self.kind = kind
        self.lengthBeats = lengthBeats
        self.incomingPhraseStartBeat = incomingPhraseStartBeat
        self.incomingRate = incomingRate
        self.outgoingBPM = outgoingBPM
        self.incomingBPM = incomingBPM
        self.preRollBeats = preRollBeats
        self.midsCut = midsCut
        self.variant = variant
    }
}

// MARK: - Factory

/// Builds the beat timeline for every `TransitionKind`, the way a club DJ would play it.
///
/// Conventions every template follows:
/// - **Baseline assumption:** the outgoing deck is at unity (fader 1, EQs 1, filter 0, FX wet 0) and
///   the idle incoming deck is muted with neutral EQ/filter. Lanes that start with a ramp carry an
///   explicit unity anchor point so the ramp has a defined start.
/// - **Crossfader** is used with a sharp-cut style curve: parked on the outgoing side while the
///   incoming pre-rolls (0), centred (0.5, both decks at full level) for the overlap, then thrown to the
///   incoming side (1) once the outgoing is silent.
/// - **Bass swaps** are `.step`s on the downbeat; the two basslines never overlap for more than a beat.
/// - **Blends** put the incoming phrase start on transition beat 0. **Slam kinds** run an FX run-up on
///   the outgoing and make the incoming audible at the drop beat `S` (a phrase boundary of both
///   tracks); the recipe's `incomingEntryBeat` is then `phraseStart - S` so that beat 0 still
///   lines up with the incoming grid.
/// - Outgoing EQ/filter/FX are reset at the end, once the outgoing is silent.
public enum RecipeFactory {
    private static let beatsPerBar = 4.0

    // MARK: Layout

    public static func layout(kind: TransitionKind, lengthBeats requested: Double) -> RecipeLayout {
        func bars(_ x: Double) -> Double { max(beatsPerBar, (x / beatsPerBar).rounded() * beatsPerBar) }
        func slam(tail: Double, minLength: Double) -> RecipeLayout {
            let drop = max(beatsPerBar, ((max(requested, minLength) - tail) / beatsPerBar).rounded(.down) * beatsPerBar)
            return RecipeLayout(kind: kind, lengthBeats: drop + tail, audibleEntryBeat: drop, outgoingSourceTailBeats: 0)
        }
        switch kind {
        case .eqBlend, .filterSweep:
            let length = max(8, bars(requested))
            return RecipeLayout(kind: kind, lengthBeats: length, audibleEntryBeat: 0, outgoingSourceTailBeats: length)
        case .crossfade:
            // A plain fade: whole bars, 8...32 beats. The whole length overlaps, so the outgoing source is
            // needed for all of it (tail = length), and the incoming is audible from the first beat.
            let length = min(32, max(8, bars(requested)))
            return RecipeLayout(kind: kind, lengthBeats: length, audibleEntryBeat: 0, outgoingSourceTailBeats: length)
        case .tempoRampBlend:
            let length = max(16, bars(requested))
            return RecipeLayout(kind: kind, lengthBeats: length, audibleEntryBeat: 0, outgoingSourceTailBeats: length)
        case .echoOut, .reverbWash:
            return slam(tail: requested >= 16 ? 8 : 4, minLength: 8)
        case .loopRoll, .riserBuild:
            return slam(tail: 2, minLength: 6)
        case .spinback:
            return slam(tail: 4, minLength: 8)
        case .quickCut:
            return RecipeLayout(kind: kind, lengthBeats: 4, audibleEntryBeat: 0, outgoingSourceTailBeats: 0)
        }
    }

    // MARK: Build

    public static func make(_ request: RecipeRequest) -> TransitionRecipe {
        let layout = layout(kind: request.kind, lengthBeats: request.lengthBeats)
        let phrase = max(0, request.incomingPhraseStartBeat)
        let drop = layout.audibleEntryBeat
        let isBlend = drop == 0 && layout.outgoingSourceTailBeats > 0

        // Inaudible pre-roll: bar aligned, never more than the incoming audio before its phrase start.
        // A crossfade never beat-matches, so there is no phase lock to settle: no inaudible pre-roll either.
        let preCap = request.kind == .crossfade ? 0 : (isBlend ? request.preRollBeats : min(request.preRollBeats, 4))
        let pre = max(0, (min(preCap, Double(phrase)) / beatsPerBar).rounded(.down) * beatsPerBar)
        let startBeat = drop - pre   // when the incoming deck starts playing (muted)

        var lanes = LaneBuilder()
        var events: [FXEvent] = []
        var tempo = TempoPlan(incomingRate: 1.0)
        var requiresBeatMatch = false
        var summary = ""
        let length = layout.lengthBeats

        switch request.kind {
        case .crossfade:
            addCrossfade(&lanes, length: length)
            requiresBeatMatch = false
            tempo = TempoPlan(incomingRate: 1.0)   // native rate, no sync, no glide back
            summary = "\(beats(length))-beat crossfade"

        case .eqBlend:
            addBlend(&lanes, length: length, start: startBeat, midsCut: request.midsCut)
            requiresBeatMatch = true
            tempo = syncTempo(rate: request.incomingRate, mode: request.tempoMode)
            let swap = length / 2
            summary = "\(beats(length))-beat EQ blend\(request.midsCut ? " (mids cut)" : "") · bass swap on beat \(beats(swap) + 1)"

        case .filterSweep:
            addFilterSweep(&lanes, &events, length: length, start: startBeat, midsCut: request.midsCut)
            requiresBeatMatch = true
            tempo = syncTempo(rate: request.incomingRate, mode: request.tempoMode)
            summary = "\(beats(length))-beat filter sweep · bass swap on beat \(beats(length / 2) + 1)"

        case .tempoRampBlend:
            addBlend(&lanes, length: length, start: startBeat, midsCut: request.midsCut)
            requiresBeatMatch = true
            let s = length / 32
            let rateIn0 = request.incomingRate
            let rateOutEnd = (request.outgoingBPM != nil && request.incomingBPM != nil && request.outgoingBPM! > 0)
                ? request.incomingBPM! / request.outgoingBPM!
                : 1.0 / max(0.01, rateIn0)
            // Both decks follow the same tempo trajectory T(b) = from + (to - from) * ease, so they stay
            // beat-locked: outgoing rate = T/from, incoming rate = T/to.
            lanes.add(.playbackRate(.incoming), startBeat, rateIn0, .step)
            lanes.add(.playbackRate(.incoming), 4 * s, rateIn0, .linear)
            lanes.add(.playbackRate(.incoming), 24 * s, 1.0, .easeInOut)
            lanes.add(.playbackRate(.outgoing), 4 * s, 1.0, .linear)
            lanes.add(.playbackRate(.outgoing), 24 * s, rateOutEnd, .easeInOut)
            lanes.add(.playbackRate(.outgoing), length, 1.0, .step)   // reset once silent
            tempo = TempoPlan(incomingRate: rateIn0, returnToNativeBeats: 0, rampOutgoingToRate: rateOutEnd)
            var detail = ""
            if let from = request.outgoingBPM, let to = request.incomingBPM {
                detail = " · \(Int(from.rounded())) → \(Int(to.rounded())) BPM"
            }
            summary = "\(beats(length))-beat tempo ramp blend\(detail) · bass swap on beat \(beats(length / 2) + 1)"

        case .echoOut:
            addEchoOut(&lanes, &events, layout: layout, start: startBeat, variant: request.variant)
            summary = "\(beats(length))-beat echo out · drop on beat \(beats(drop) + 1)"

        case .reverbWash:
            addReverbWash(&lanes, &events, layout: layout, start: startBeat, variant: request.variant)
            summary = "\(beats(length))-beat reverb wash · incoming enters on beat \(beats(drop) + 1)"

        case .loopRoll:
            addLoopRoll(&lanes, &events, layout: layout, start: startBeat)
            summary = "\(beats(length))-beat loop roll 1 → ½ → ¼ · slam on beat \(beats(drop) + 1)"

        case .riserBuild:
            addRiserBuild(&lanes, &events, layout: layout, start: startBeat, variant: request.variant)
            summary = "\(beats(length))-beat riser build · drop on beat \(beats(drop) + 1)"

        case .spinback:
            addSpinback(&lanes, layout: layout, start: startBeat)
            summary = "\(beats(length))-beat spinback · incoming on beat \(beats(drop) + 1)"

        case .quickCut:
            addQuickCut(&lanes, layout: layout, start: startBeat)
            summary = "Quick cut · incoming on the one"
        }

        // AI DJ (M8): a moment replaces the outgoing side of a slam kind; the layout (and so the mix-point
        // placement, the incoming entry and the fallbacks) stays the base kind's.
        var appliedMoment: TransitionMoment?
        if let moment = request.moment, supports(moment, kind: request.kind) {
            lanes = LaneBuilder()
            events = []
            summary = addMoment(moment, &lanes, &events, layout: layout, start: startBeat,
                                intensity: request.intensity, variant: request.variant)
            appliedMoment = moment
        }

        return TransitionRecipe(kind: request.kind, lengthBeats: length,
                                incomingEntryBeat: phrase - Int(drop),
                                incomingStartBeat: startBeat,
                                requiresBeatMatch: requiresBeatMatch,
                                tempo: tempo, lanes: lanes.build(), fxEvents: events, summary: summary,
                                moment: appliedMoment)
    }

    // MARK: Moments (AI DJ, M8)

    /// Base kinds a moment can decorate: the slam kinds, whose layout always leaves at least four beats of run-up
    /// before the drop. Blends overlap two sources and a quick cut has no run-up, so they never get a moment.
    public static func supports(_ moment: TransitionMoment, kind: TransitionKind) -> Bool {
        switch kind {
        case .echoOut, .reverbWash, .loopRoll, .riserBuild, .spinback: return true
        case .eqBlend, .filterSweep, .tempoRampBlend, .quickCut, .crossfade: return false
        }
    }

    /// Builds the outgoing side of a moment on top of the shared slam incoming. Every moment cuts the outgoing
    /// source dead on the drop beat (`drop`), so the recipe ends with a single audible source like any slam.
    private static func addMoment(_ moment: TransitionMoment, _ lanes: inout LaneBuilder, _ events: inout [FXEvent],
                                  layout: RecipeLayout, start: Double, intensity i: Double, variant: Int) -> String {
        let drop = layout.audibleEntryBeat
        let length = layout.lengthBeats
        addSlamIncoming(&lanes, layout: layout, start: start)

        switch moment {
        case .dropSwap:
            // Bass leaves a beat before the entry, a short noise riser runs over the last 4...8 beats, the
            // incoming bass (held back until now, still muted) is fully back on the drop beat.
            let run = min(drop, 4 + (4 * i).rounded())
            let from = drop - run
            events.append(FXEvent(beat: from, role: .outgoing, mode: .noiseSweep, enabled: true))
            events.append(FXEvent(beat: drop, role: .outgoing, mode: nil, enabled: false))
            lanes.add(.fxWet(.outgoing), from, 0, .linear)
            lanes.add(.fxWet(.outgoing), drop - 0.25, 0.5 + 0.4 * i, .exponential)
            lanes.add(.fxWet(.outgoing), drop, 0, .step)
            lanes.add(.eqLow(.outgoing), drop - 1, 0, .step)
            lanes.add(.eqLow(.outgoing), length, 1.0, .step)
            lanes.add(.channelFader(.outgoing), drop, 0, .step)
            lanes.add(.eqLow(.incoming), min(start, drop - 0.5), 0, .step)
            lanes.add(.eqLow(.incoming), drop - 0.5, 0, .linear)
            lanes.add(.eqLow(.incoming), drop, 1.0, .linear)
            return "\(beats(length))-beat drop swap · bass out on beat \(beats(drop - 1) + 1), drop on beat \(beats(drop) + 1)"

        case .echoFreeze:
            // The echo engages on the outgoing's last beat and runs fully wet, the source is killed on the drop
            // and only the frozen echo rings under the incoming.
            let mode: DeckFXMode = abs(variant) % 2 == 0 ? .tapeDelay : .echoOut
            let wet = 0.75 + 0.25 * i
            events.append(FXEvent(beat: drop - 1, role: .outgoing, mode: mode, enabled: true, beatFraction: 0.75))
            events.append(FXEvent(beat: length, role: .outgoing, mode: nil, enabled: false))
            lanes.add(.fxWet(.outgoing), drop - 1, 0, .linear)
            lanes.add(.fxWet(.outgoing), drop - 0.25, wet, .easeInOut)
            lanes.add(.fxWet(.outgoing), length, 0, .step)
            lanes.add(.eqLow(.outgoing), drop - 1, 0, .step)
            lanes.add(.eqLow(.outgoing), length, 1.0, .step)
            lanes.add(.eqMid(.outgoing), drop, 0, .step)
            lanes.add(.eqMid(.outgoing), length, 1.0, .step)
            lanes.add(.eqHigh(.outgoing), drop, 0, .step)
            lanes.add(.eqHigh(.outgoing), length, 1.0, .step)
            lanes.add(.channelFader(.outgoing), drop + (length - drop) / 2, 1.0, .linear)
            lanes.add(.channelFader(.outgoing), length, 0, .easeInOut)
            return "\(beats(length))-beat echo freeze · freeze on beat \(beats(drop - 1) + 1), incoming on beat \(beats(drop) + 1)"

        case .brakeCut:
            // The outgoing brakes over one to two beats (pitch dives), then cuts on the drop. Local outgoing decks only
            // (the Autopilot substitutes an echo freeze for a stream, which can't be braked).
            let brake = 1 + i
            lanes.add(.playbackRate(.outgoing), drop - brake, 1.0, .linear)
            lanes.add(.playbackRate(.outgoing), drop - 0.1, 0.25 - 0.1 * i, .exponential)
            lanes.add(.playbackRate(.outgoing), drop, 1.0, .step)   // reset while muted
            lanes.add(.channelFader(.outgoing), drop - 0.1, 1.0, .linear)
            lanes.add(.channelFader(.outgoing), drop, 0, .linear)
            return "\(beats(length))-beat brake cut · cut on beat \(beats(drop) + 1)"

        case .filterBuild:
            // Outgoing high-pass rises towards +0.8 over up to eight beats under a noise riser, both cut dead on the drop.
            let run = min(drop, 8)
            let from = drop - run
            events.append(FXEvent(beat: from, role: .outgoing, mode: .noiseSweep, enabled: true))
            events.append(FXEvent(beat: drop, role: .outgoing, mode: nil, enabled: false))
            lanes.add(.fxWet(.outgoing), from, 0, .linear)
            lanes.add(.fxWet(.outgoing), drop - 0.25, 0.6 + 0.3 * i, .exponential)
            lanes.add(.fxWet(.outgoing), drop, 0, .step)
            lanes.add(.filter(.outgoing), from, 0, .linear)
            lanes.add(.filter(.outgoing), drop - 0.25, 0.5 + 0.3 * i, .exponential)
            lanes.add(.filter(.outgoing), length, 0, .step)
            lanes.add(.channelFader(.outgoing), drop, 0, .step)
            return "\(beats(length))-beat filter build · \(beats(run)) beats of high-pass, drop on beat \(beats(drop) + 1)"
        }
    }

    /// The reference 32-beat EQ blend exactly as specified in the implementation plan.
    public static func eqBlend32(incomingPhraseStartBeat: Int, incomingRate: Double = 1.0) -> TransitionRecipe {
        make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingPhraseStartBeat: incomingPhraseStartBeat,
                           incomingRate: incomingRate))
    }

    // MARK: Helpers

    private static func beats(_ x: Double) -> Int { Int(x.rounded()) }

    private static func syncTempo(rate: Double, mode: AutopilotTempoMode = .syncThenGlide) -> TempoPlan {
        switch mode {
        case .holdNative: return TempoPlan(incomingRate: 1.0)          // no track ever changes tempo
        case .sync: return TempoPlan(incomingRate: rate)               // stay at the matched tempo
        case .syncThenGlide: break
        }
        let delta = abs(rate - 1)
        let glide: Double = delta < 0.004 ? 0 : (delta <= 0.02 ? 32 : 64)
        return TempoPlan(incomingRate: rate, returnToNativeBeats: glide)
    }

    // MARK: Blend templates

    /// Plain equal-power volume crossfade (M4): the two channel faders cross on the sin/cos law while the
    /// crossfader sits in the middle, EQ/filter neutral, no FX, no bass swap, no tempo change. It overlaps
    /// the two tracks for the whole length, so it is the honest fallback when they cannot be beat-matched.
    private static func addCrossfade(_ lanes: inout LaneBuilder, length: Double) {
        lanes.add(.crossfaderToIncoming, 0, 0.5, .step)
        lanes.add(.crossfaderToIncoming, length, 1.0, .step)
        lanes.add(.channelFader(.outgoing), 0, 1.0, .linear)
        lanes.add(.channelFader(.outgoing), length, 0, .equalPower)
        lanes.add(.channelFader(.incoming), 0, 0, .linear)
        lanes.add(.channelFader(.incoming), length, 1.0, .equalPower)
    }

    /// EQ blend core (also the skeleton of the tempo-ramp blend). Scaled from the 32-beat reference by `length / 32`:
    /// incoming fader 0-8, incoming highs 8-12, outgoing mid dip 12-16, bass swap at 16, outgoing fader 16-28.
    private static func addBlend(_ lanes: inout LaneBuilder, length: Double, start: Double, midsCut: Bool) {
        let s = length / 32
        let swap = 16 * s

        // Crossfader: incoming side of the fader is closed while pre-rolling, centred for the overlap,
        // thrown to the incoming at the end when the outgoing is silent.
        lanes.add(.crossfaderToIncoming, start, 0, .step)
        lanes.add(.crossfaderToIncoming, 0, 0.5, .step)
        lanes.add(.crossfaderToIncoming, length, 1.0, .step)

        // Incoming: fader up first, bass held back until the swap, highs open after the fader.
        lanes.add(.channelFader(.incoming), start, 0, .step)
        lanes.add(.channelFader(.incoming), 0, 0, .linear)
        lanes.add(.channelFader(.incoming), 8 * s, 1.0, .easeInOut)
        lanes.add(.eqLow(.incoming), start, 0, .step)
        lanes.add(.eqLow(.incoming), swap, 1.0, .step)
        lanes.add(.eqHigh(.incoming), start, 0.6, .step)
        lanes.add(.eqHigh(.incoming), 8 * s, 0.6, .linear)
        lanes.add(.eqHigh(.incoming), 12 * s, 1.0, .easeInOut)

        // Outgoing: mids dip to make room, bass leaves on the swap, then fader and highs ease out.
        let midFloor: Float = midsCut ? 0.3 : 0.6
        lanes.add(.eqMid(.outgoing), 12 * s, 1.0, .linear)
        lanes.add(.eqMid(.outgoing), 16 * s, Double(midFloor), .easeInOut)
        lanes.add(.eqLow(.outgoing), swap, 0, .step)
        lanes.add(.channelFader(.outgoing), 16 * s, 1.0, .linear)
        lanes.add(.channelFader(.outgoing), 28 * s, 0, .equalPower)
        lanes.add(.eqHigh(.outgoing), 16 * s, 1.0, .linear)
        lanes.add(.eqHigh(.outgoing), 28 * s, 0.5, .easeInOut)

        if midsCut {
            // Clash-safe: both decks' mids stay thin until the outgoing is gone.
            lanes.add(.eqMid(.incoming), start, 0.3, .step)
            lanes.add(.eqMid(.incoming), 0.75 * length, 0.3, .linear)
            lanes.add(.eqMid(.incoming), length, 1.0, .easeInOut)
        }

        // Reset the outgoing deck once it is silent.
        lanes.add(.eqLow(.outgoing), length, 1.0, .step)
        lanes.add(.eqMid(.outgoing), length, 1.0, .step)
        lanes.add(.eqHigh(.outgoing), length, 1.0, .step)
    }

    /// Filter sweep (16-beat base): outgoing high-pass sweeps up while the incoming low-pass opens; bass swaps mid-way.
    private static func addFilterSweep(_ lanes: inout LaneBuilder, _ events: inout [FXEvent],
                                       length: Double, start: Double, midsCut: Bool) {
        let s = length / 16
        lanes.add(.crossfaderToIncoming, start, 0, .step)
        lanes.add(.crossfaderToIncoming, 0, 0.5, .step)
        lanes.add(.crossfaderToIncoming, length, 1.0, .step)

        // Incoming enters filtered shut (and bass-less), then the low-pass opens.
        lanes.add(.channelFader(.incoming), start, 0, .step)
        lanes.add(.channelFader(.incoming), 0, 0, .linear)
        lanes.add(.channelFader(.incoming), 2 * s, 1.0, .linear)
        lanes.add(.filter(.incoming), start, -1.0, .step)
        lanes.add(.filter(.incoming), 2 * s, -1.0, .linear)
        lanes.add(.filter(.incoming), 12 * s, 0, .exponential)
        lanes.add(.eqLow(.incoming), start, 0, .step)
        lanes.add(.eqLow(.incoming), 8 * s, 1.0, .step)

        // Outgoing thins out under a rising high-pass, bass leaves on the swap, then it fades.
        lanes.add(.filter(.outgoing), 4 * s, 0, .linear)
        lanes.add(.filter(.outgoing), 14 * s, 1.0, .exponential)
        lanes.add(.filter(.outgoing), length, 0, .step)
        lanes.add(.eqLow(.outgoing), 8 * s, 0, .step)
        lanes.add(.eqLow(.outgoing), length, 1.0, .step)
        lanes.add(.channelFader(.outgoing), 11 * s, 1.0, .linear)
        lanes.add(.channelFader(.outgoing), 15 * s, 0, .equalPower)

        if midsCut {
            lanes.add(.eqMid(.incoming), start, 0.35, .step)
            lanes.add(.eqMid(.incoming), 0.75 * length, 0.35, .linear)
            lanes.add(.eqMid(.incoming), length, 1.0, .easeInOut)
        }

        // A wash on the outgoing rides the sweep and is off before the end.
        events.append(FXEvent(beat: 8 * s, role: .outgoing, mode: .hpWash, enabled: true))
        events.append(FXEvent(beat: length - 1, role: .outgoing, mode: nil, enabled: false))
        lanes.add(.fxWet(.outgoing), 8 * s, 0, .linear)
        lanes.add(.fxWet(.outgoing), 12 * s, 0.5, .easeInOut)
        lanes.add(.fxWet(.outgoing), length - 1, 0, .linear)
    }

    // MARK: Slam templates

    /// Incoming side shared by every slam kind: muted pre-roll, then a hard (or soft) entry on the drop beat.
    private static func addSlamIncoming(_ lanes: inout LaneBuilder, layout: RecipeLayout, start: Double, soft: Bool = false) {
        let drop = layout.audibleEntryBeat
        lanes.add(.crossfaderToIncoming, start, 0, .step)
        lanes.add(.crossfaderToIncoming, drop, 0.5, .step)
        lanes.add(.crossfaderToIncoming, layout.lengthBeats, 1.0, .step)
        lanes.add(.channelFader(.incoming), start, 0, .step)
        if soft {
            lanes.add(.channelFader(.incoming), drop, 0, .linear)
            lanes.add(.channelFader(.incoming), drop + 2, 1.0, .easeInOut)
        } else {
            lanes.add(.channelFader(.incoming), drop, 1.0, .step)
        }
    }

    /// Echo out: echo engages four beats before the drop, bass leaves two beats before, the source is
    /// killed on the drop and only the echo tail rings under the incoming.
    private static func addEchoOut(_ lanes: inout LaneBuilder, _ events: inout [FXEvent],
                                   layout: RecipeLayout, start: Double, variant: Int) {
        let drop = layout.audibleEntryBeat
        let length = layout.lengthBeats
        let flavours: [(DeckFXMode, Double)] = [(.echoOut, 0.75), (.tapeDelay, 0.75), (.dubDelay, 0.5)]
        let (mode, fraction) = flavours[abs(variant) % flavours.count]

        addSlamIncoming(&lanes, layout: layout, start: start)
        events.append(FXEvent(beat: drop - 4, role: .outgoing, mode: mode, enabled: true, beatFraction: fraction))
        events.append(FXEvent(beat: length, role: .outgoing, mode: nil, enabled: false))
        lanes.add(.fxWet(.outgoing), drop - 4, 0, .linear)
        lanes.add(.fxWet(.outgoing), drop, 0.7, .easeInOut)
        lanes.add(.fxWet(.outgoing), length, 0, .step)
        killOutgoingSource(&lanes, drop: drop, length: length)
        lanes.add(.channelFader(.outgoing), drop + (length - drop) / 2, 1.0, .linear)
        lanes.add(.channelFader(.outgoing), length, 0, .easeInOut)
    }

    /// Reverb wash: like the echo out but the tail is a long wash and the incoming opens up from under a low-pass.
    private static func addReverbWash(_ lanes: inout LaneBuilder, _ events: inout [FXEvent],
                                      layout: RecipeLayout, start: Double, variant: Int) {
        let drop = layout.audibleEntryBeat
        let length = layout.lengthBeats
        let mode: DeckFXMode = abs(variant) % 2 == 0 ? .darkHall : .reverb

        addSlamIncoming(&lanes, layout: layout, start: start, soft: true)
        lanes.add(.filter(.incoming), start, -0.6, .step)
        lanes.add(.filter(.incoming), drop, -0.6, .linear)
        lanes.add(.filter(.incoming), length, 0, .easeInOut)
        events.append(FXEvent(beat: drop - 4, role: .outgoing, mode: mode, enabled: true))
        events.append(FXEvent(beat: length, role: .outgoing, mode: nil, enabled: false))
        lanes.add(.fxWet(.outgoing), drop - 4, 0, .linear)
        lanes.add(.fxWet(.outgoing), drop, 1.0, .easeInOut)
        lanes.add(.fxWet(.outgoing), length, 0, .step)
        killOutgoingSource(&lanes, drop: drop, length: length)
        lanes.add(.channelFader(.outgoing), drop + (length - drop) / 2, 1.0, .linear)
        lanes.add(.channelFader(.outgoing), length, 0, .easeInOut)
    }

    /// Bass out two beats before the drop (so the tail carries no sub), mids and highs killed on the drop
    /// (EQ sits before the FX, so the delay line keeps ringing), everything reset at the end.
    private static func killOutgoingSource(_ lanes: inout LaneBuilder, drop: Double, length: Double) {
        lanes.add(.eqLow(.outgoing), drop - 2, 0, .step)
        lanes.add(.eqLow(.outgoing), length, 1.0, .step)
        lanes.add(.eqMid(.outgoing), drop, 0, .step)
        lanes.add(.eqMid(.outgoing), length, 1.0, .step)
        lanes.add(.eqHigh(.outgoing), drop, 0, .step)
        lanes.add(.eqHigh(.outgoing), length, 1.0, .step)
    }

    /// Loop roll: a 1-beat repeat for two beats, then ½, then ¼ under a rising high-pass, slam on the one.
    private static func addLoopRoll(_ lanes: inout LaneBuilder, _ events: inout [FXEvent], layout: RecipeLayout, start: Double) {
        let drop = layout.audibleEntryBeat
        addSlamIncoming(&lanes, layout: layout, start: start)
        events.append(FXEvent(beat: drop - 4, role: .outgoing, mode: .beatRepeat, enabled: true, beatFraction: 1.0))
        events.append(FXEvent(beat: drop - 2, role: .outgoing, mode: nil, enabled: true, beatFraction: 0.5))
        events.append(FXEvent(beat: drop - 1, role: .outgoing, mode: nil, enabled: true, beatFraction: 0.25))
        events.append(FXEvent(beat: drop, role: .outgoing, mode: nil, enabled: false))
        lanes.add(.fxWet(.outgoing), drop - 4, 0, .linear)
        lanes.add(.fxWet(.outgoing), drop - 3.75, 1.0, .linear)
        lanes.add(.fxWet(.outgoing), drop, 0, .step)
        lanes.add(.filter(.outgoing), drop - 4, 0, .linear)
        lanes.add(.filter(.outgoing), drop, 0.55, .exponential)
        lanes.add(.filter(.outgoing), layout.lengthBeats, 0, .step)
        lanes.add(.channelFader(.outgoing), drop, 0, .step)
    }

    /// Riser build: white-noise riser and a high-pass build on the outgoing (up to eight beats), both cut dead on the drop.
    private static func addRiserBuild(_ lanes: inout LaneBuilder, _ events: inout [FXEvent],
                                      layout: RecipeLayout, start: Double, variant: Int) {
        let drop = layout.audibleEntryBeat
        let run = min(drop, 8)
        let from = drop - run
        let hpfTop: Double = abs(variant) % 2 == 0 ? 0.6 : 0.75
        addSlamIncoming(&lanes, layout: layout, start: start)
        events.append(FXEvent(beat: from, role: .outgoing, mode: .noiseSweep, enabled: true))
        events.append(FXEvent(beat: drop, role: .outgoing, mode: nil, enabled: false))
        lanes.add(.fxWet(.outgoing), from, 0, .linear)
        lanes.add(.fxWet(.outgoing), drop - 0.25, 0.9, .exponential)
        lanes.add(.fxWet(.outgoing), drop, 0, .step)
        lanes.add(.filter(.outgoing), from, 0, .linear)
        lanes.add(.filter(.outgoing), drop - 0.25, hpfTop, .exponential)
        lanes.add(.filter(.outgoing), layout.lengthBeats, 0, .step)
        lanes.add(.channelFader(.outgoing), drop, 0, .step)
    }

    /// Spinback: the outgoing brakes over the last two beats (pitch dives), fades out in the last half beat,
    /// the incoming lands on the one.
    private static func addSpinback(_ lanes: inout LaneBuilder, layout: RecipeLayout, start: Double) {
        let drop = layout.audibleEntryBeat
        addSlamIncoming(&lanes, layout: layout, start: start)
        lanes.add(.playbackRate(.outgoing), drop - 2, 1.0, .linear)
        lanes.add(.playbackRate(.outgoing), drop - 0.25, 0.12, .exponential)
        lanes.add(.playbackRate(.outgoing), drop, 1.0, .step)   // reset while muted
        lanes.add(.channelFader(.outgoing), drop - 0.5, 1.0, .linear)
        lanes.add(.channelFader(.outgoing), drop, 0, .linear)
    }

    /// Quick cut: hard switch on the downbeat.
    private static func addQuickCut(_ lanes: inout LaneBuilder, layout: RecipeLayout, start: Double) {
        addSlamIncoming(&lanes, layout: layout, start: start)
        lanes.add(.channelFader(.outgoing), 0, 0, .step)
    }
}

// MARK: - Lane builder

/// Collects lane points in insertion order (deterministic output), then sorts and de-duplicates by beat.
struct LaneBuilder {
    private var order: [AutomationTarget] = []
    private var points: [AutomationTarget: [AutomationPoint]] = [:]

    mutating func add(_ target: AutomationTarget, _ beat: Double, _ value: Double, _ curve: AutomationCurve) {
        if points[target] == nil { order.append(target) }
        points[target, default: []].append(AutomationPoint(beat: beat, value: Float(value), curve: curve))
    }

    func build() -> [AutomationLane] {
        order.map { target in
            // Stable sort by beat; when two points share a beat the later-added one wins.
            let indexed = (points[target] ?? []).enumerated().sorted {
                $0.element.beat != $1.element.beat ? $0.element.beat < $1.element.beat : $0.offset < $1.offset
            }
            var result: [AutomationPoint] = []
            for (_, point) in indexed {
                if let last = result.last, last.beat == point.beat { result[result.count - 1] = point } else { result.append(point) }
            }
            return AutomationLane(target: target, points: result)
        }
    }
}
