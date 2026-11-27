import Foundation
import QuartzCore
import LyraCore
import LyraDSP

// M6: live loudness for streams. The engine measures a streaming deck's loudness while it plays
// (`DualDeckAudioEngine.liveLoudness(for:)`); this file stores it for next time and, on the first play of an
// unmeasured track under Autopilot, eases the deck's trim toward the loudness target.

/// What the live-loudness automation remembers about the track on one deck, for one load.
struct LiveLoudnessDeckState {
    enum Ramp { case waiting, ramping, finished }

    var generation: Int
    var trackID: String
    /// Loudness already handed to the analysis service for this load.
    var recorded = false
    var ramp: Ramp = .waiting
    /// The trim value we last set (or found at the start): a different trim means the user touched it.
    var lastSetTrim: Double = 0
    var lastRampTime: Double?
}

extension StudioViewModel {
    /// One 2 Hz step for both decks. Reads the engine's published snapshot only: no audio-thread work.
    func liveLoudnessTick() {
        let now = CACurrentMediaTime()
        for deck in DeckID.allCases { liveLoudnessTick(deck, now: now) }
    }

    private func liveLoudnessTick(_ deck: DeckID, now: Double) {
        let state = queueAutomation
        let ui = deckState(deck)
        guard !ui.isLocalMode, let track = ui.track, track.source != .empty else {
            state.loudness[deck] = nil
            return
        }
        let generation = deckLoadGeneration[deck] ?? 0
        var current = state.loudness[deck] ?? LiveLoudnessDeckState(generation: generation, trackID: track.id)
        if current.generation != generation || current.trackID != track.id {
            current = LiveLoudnessDeckState(generation: generation, trackID: track.id)
        }
        defer { state.loudness[deck] = current }
        guard let live = engine.liveLoudness(for: deck), live.seconds > 0 else { return }

        // First-play correction. Decided before recording, so the loudness stored at 30 s does not cancel a
        // correction that is already under way.
        if autopilotIsEnabled, current.ramp != .finished {
            stepFirstPlayCorrection(deck, state: &current, live: live, now: now)
        }

        if !current.recorded, live.seconds >= LiveLoudnessTrim.recordAfterSeconds, let item = loadedItem(deck) {
            current.recorded = true
            analysisService.recordLiveLoudness(
                LoudnessInfo(integratedLUFS: live.lufs, peakDBFS: live.peakDBFS), for: item)
        }
    }

    private func stepFirstPlayCorrection(_ deck: DeckID, state: inout LiveLoudnessDeckState,
                                         live: (lufs: Double, peakDBFS: Double, seconds: Double), now: Double) {
        let trim = Double(liveDeckChannelParams(deck).trimDB)
        switch state.ramp {
        case .finished:
            return
        case .waiting:
            guard live.seconds >= LiveLoudnessTrim.startAfterSeconds else { return }
            let known = loadedItem(deck).flatMap { analysisService.cachedAnalysis(for: $0) }?.loudness != nil
            // A trim already on the deck was set by the user (or remembered from when they did): leave it.
            if known || abs(trim) > 0.05 {
                state.ramp = .finished
            } else {
                state.ramp = .ramping
                state.lastSetTrim = trim
                state.lastRampTime = now
            }
        case .ramping:
            // The user moved the trim: this load is theirs from now on.
            if abs(trim - state.lastSetTrim) > 0.05 {
                state.ramp = .finished
                return
            }
            let dt = now - (state.lastRampTime ?? now)
            state.lastRampTime = now
            let target = LiveLoudnessTrim.targetTrim(measuredLUFS: live.lufs, targetLUFS: autopilot.settings.targetLUFS)
            let next = LiveLoudnessTrim.nextTrim(current: trim, target: target, dt: dt)
            guard abs(next - trim) >= 0.05 else { return }
            setTrim(deck, dB: Float(next))
            state.lastSetTrim = Double(liveDeckChannelParams(deck).trimDB)
        }
    }
}
