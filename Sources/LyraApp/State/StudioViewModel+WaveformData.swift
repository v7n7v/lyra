import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: E3 (wave 1). The view-model side of the waveform data: stream learning (moved here
// unchanged from StudioViewModel.swift in the scaffold), the hooks the loaders call, and the analysis / cache
// objects. FROZEN: the store name `WaveformLibraryModel` (held as `StudioViewModel.waveforms`) and the hook
// signatures `resetWaveformLearning(for:)`, `restoreLearnedWaveformBuffer(for:saved:)`,
// `recordLearnedWaveformSlice(for:slice:now:)`, `persistLearnedWaveformIfNeeded(for:)`,
// `waveformDidLoadLocalTrack(deck:url:overview:)`. E3 writes `DeckUIState.waveform`.

/// Waveform analysis, cache and learning state (E3 adds members here, never in StudioViewModel.swift).
@MainActor
public final class WaveformLibraryModel: ObservableObject {
    /// The 360-slice learning buffers of the streams on each deck (legacy format until E3 replaces it).
    var learningBuffers: [DeckID: [WaveformSlice]] = [:]
    var learningBufferDirty: [DeckID: Bool] = [.a: false, .b: false]
    var lastLearnedPublishAt: [DeckID: Date] = [:]

    public init() {}
}

extension StudioViewModel {
    /// A new track is about to load on `deck`: forget what was being learned for the previous one.
    func resetWaveformLearning(for deck: DeckID) {
        waveforms.learningBuffers[deck] = nil
        waveforms.learningBufferDirty[deck] = false
        waveforms.lastLearnedPublishAt[deck] = nil
    }

    /// A stored learned waveform was found for the track loaded on `deck`: keep learning on top of it.
    func restoreLearnedWaveformBuffer(for deck: DeckID, saved: [WaveformSlice]?) {
        if let saved, saved.count == 360 {
            waveforms.learningBuffers[deck] = saved
            waveforms.learningBufferDirty[deck] = false
        }
    }

    /// A local file finished loading on `deck` (after its stored memory was applied). Placeholder: nothing yet;
    /// E3 starts the background full-resolution analysis (or reads the cache) and fills `DeckUIState.waveform`.
    func waveformDidLoadLocalTrack(deck: DeckID, url: URL, overview: LocalTrackOverview) {}

    func recordLearnedWaveformSlice(for deck: DeckID, slice: WaveformSlice, now: Date) {
        let (playheadTime, duration) = telemetry.playhead(for: deck)
        guard duration > 5.0, playheadTime >= 0 else { return }

        var buffer = waveforms.learningBuffers[deck] ?? Array(repeating: WaveformSlice(), count: 360)
        if buffer.count != 360 {
            buffer = Array(repeating: WaveformSlice(), count: 360)
        }

        let idx = min(359, max(0, Int((playheadTime / duration) * 360.0)))
        let existing = buffer[idx]
        if existing.peak < 0.005 || slice.peak > existing.peak {
            buffer[idx] = WaveformSlice(
                low: max(existing.low, slice.low),
                mid: max(existing.mid, slice.mid),
                high: max(existing.high, slice.high),
                peak: max(existing.peak, slice.peak)
            )
            waveforms.learningBuffers[deck] = buffer
            waveforms.learningBufferDirty[deck] = true
        }

        if waveforms.learningBufferDirty[deck] == true,
           now.timeIntervalSince(waveforms.lastLearnedPublishAt[deck] ?? .distantPast) >= 2.5 {
            waveforms.lastLearnedPublishAt[deck] = now
            modifyDeck(deck) { state in
                state.learnedWaveform = buffer
            }
        }
    }

    func persistLearnedWaveformIfNeeded(for deck: DeckID) {
        guard waveforms.learningBufferDirty[deck] == true,
              let buffer = waveforms.learningBuffers[deck],
              let track = deckState(deck).track,
              !track.id.isEmpty,
              !deckState(deck).isLocalMode else { return }
        cueStore.setLearnedWaveform(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            slices: buffer
        )
        waveforms.learningBufferDirty[deck] = false
        modifyDeck(deck) { state in
            state.learnedWaveform = buffer
        }
    }
}
