import Foundation

/// Where a transition happens on the two tracks.
public enum MixPoint: Sendable, Equatable {
    /// Both tracks have a trustworthy grid. `outgoingBeat` is the outgoing phrase start where the incoming
    /// track becomes audible (for blends that is also transition beat 0; for slam kinds the run-up starts
    /// `RecipeLayout.audibleEntryBeat` beats earlier). `incomingBeat` is the incoming phrase start that
    /// lands on it.
    case beatMatched(outgoingBeat: Int, outgoingSeconds: Double, incomingBeat: Int, incomingSeconds: Double)
    /// Missing or low-confidence grid on either track: no beat-matching. Times are track seconds where the
    /// incoming becomes audible on the outgoing, and where the incoming starts.
    case nonBeatmatched(outgoingSeconds: Double, incomingSeconds: Double)

    public var isBeatMatched: Bool {
        if case .beatMatched = self { return true }
        return false
    }
}

public enum MixPointFinder {
    /// Finds the mix point for `layout` (see `RecipeFactory.layout`).
    ///
    /// Outgoing: the first phrase start at or after `outroStartBeat - (length - audibleEntry)` so the blend
    /// ends near the end of the track, constrained so the transition starts at or after beat 0 and the
    /// outgoing audio it needs still exists. Without a phrase map it is the last downbeat at least 32 beats
    /// before the end (snapped to an 8-bar boundary from the first downbeat when one is within 4 bars).
    /// Incoming: the first phrase start (or the first downbeat without a phrase map).
    /// Either grid missing or below `BeatGrid.minimumConfidenceForBeatmatch` returns `.nonBeatmatched`.
    /// `minimumIncomingEntrySeconds` skips incoming phrase starts earlier than that track time, so a streaming
    /// incoming deck can start early, muted, long enough for its live beat tracker and phase lock to settle.
    public static func find(outgoing: TrackAnalysis, incoming: TrackAnalysis, layout: RecipeLayout,
                            minimumConfidence: Double = BeatGrid.minimumConfidenceForBeatmatch,
                            minimumIncomingEntrySeconds: Double = 0) -> MixPoint {
        guard let outGrid = outgoing.grid, let inGrid = incoming.grid,
              outGrid.confidence >= minimumConfidence, inGrid.confidence >= minimumConfidence,
              outGrid.bpm > 0, inGrid.bpm > 0,
              let outBeat = outgoingMixBeat(outgoing, grid: outGrid, layout: layout) else {
            return fallback(outgoing: outgoing, incoming: incoming, layout: layout)
        }
        let inBeat = incomingEntryBeat(incoming, grid: inGrid, minimumSeconds: minimumIncomingEntrySeconds)
        return .beatMatched(outgoingBeat: outBeat, outgoingSeconds: outGrid.time(ofBeat: Double(outBeat)),
                            incomingBeat: inBeat, incomingSeconds: inGrid.time(ofBeat: Double(inBeat)))
    }

    /// Number of whole beats in the track on its grid.
    public static func totalBeats(of analysis: TrackAnalysis, grid: BeatGrid) -> Int {
        max(0, Int(grid.beatIndex(at: analysis.durationSeconds).rounded(.down)))
    }

    // MARK: Outgoing

    static func outgoingMixBeat(_ track: TrackAnalysis, grid: BeatGrid, layout: RecipeLayout) -> Int? {
        let total = totalBeats(of: track, grid: grid)
        let entry = layout.audibleEntryBeat
        let tail = layout.outgoingSourceTailBeats
        // The transition must start at beat >= 0 and the source audio it needs must exist.
        func fits(_ beat: Int) -> Bool { Double(beat) - entry >= 0 && Double(beat) + tail <= Double(total) }

        if let phrases = track.phrases, !phrases.phraseStartBeats.isEmpty {
            let starts = phrases.phraseStartBeats.filter { $0 >= 0 }
            let outro = Double(phrases.outroStartBeat ?? total)
            let target = outro - (layout.lengthBeats - entry)
            if let hit = starts.first(where: { Double($0) >= target && fits($0) }) { return hit }
            if let last = starts.last(where: { fits($0) }) { return last }
        }

        // No usable phrase map: last downbeat at least max(32, tail) beats before the end.
        let limit = total - Int(max(32, tail))
        guard limit >= Int(entry) else { return nil }
        let firstDownbeat = grid.nextDownbeat(atOrAfter: 0)
        var plain = limit
        while plain >= 0, !grid.isDownbeat(plain) { plain -= 1 }
        guard plain >= 0, fits(plain) else { return nil }
        if plain >= firstDownbeat {
            let phraseLength = 32
            let snapped = firstDownbeat + ((plain - firstDownbeat) / phraseLength) * phraseLength
            if plain - snapped <= 16, fits(snapped) { return snapped }
        }
        return plain
    }

    // MARK: Incoming

    static func incomingEntryBeat(_ track: TrackAnalysis, grid: BeatGrid, minimumSeconds: Double = 0) -> Int {
        let starts = track.phrases?.phraseStartBeats.filter { $0 >= 0 } ?? []
        if minimumSeconds > 0 {
            // The first phrase start late enough, as long as a 32-beat blend still fits before the end.
            let latest = track.durationSeconds > 0 ? grid.beatIndex(at: track.durationSeconds) - 32 : .infinity
            if let hit = starts.first(where: { grid.time(ofBeat: Double($0)) >= minimumSeconds && Double($0) <= latest }) {
                return hit
            }
            if starts.isEmpty {
                let beat = grid.nextDownbeat(atOrAfter: grid.beatIndex(at: minimumSeconds))
                if Double(beat) <= latest { return beat }
            }
        }
        if let first = starts.first { return first }
        return grid.nextDownbeat(atOrAfter: 0)
    }

    // MARK: Fallback

    private static func fallback(outgoing: TrackAnalysis, incoming: TrackAnalysis, layout: RecipeLayout) -> MixPoint {
        let spb = (outgoing.grid.map { $0.bpm > 0 ? 60.0 / $0.bpm : 0.5 }) ?? 0.5
        let entrySeconds = layout.audibleEntryBeat * spb
        // Leave the (non-synced) tail or four beats, plus a one second margin, before the end.
        let tailSeconds = max(layout.outgoingSourceTailBeats, 4) * spb
        let outSeconds = max(entrySeconds, outgoing.durationSeconds - tailSeconds - 1.0)
        return .nonBeatmatched(outgoingSeconds: outSeconds, incomingSeconds: 0)
    }
}
