import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). The view-model side of the waveform stage (waveform plan §2 Zoom, §5, §6):
// zoom, hover readout and the waveform settings.
// FROZEN: `WaveformStageModel`, `waveformSettings`, `updateWaveformSettings(_:)`, `setWaveformZoom(_:)`.

/// Stage state (U4 adds members here, never in StudioViewModel.swift).
@MainActor
public final class WaveformStageModel: ObservableObject {
    /// Current lane zoom (both lanes). nil = the default zoom from Settings.
    @Published public internal(set) var zoom: WaveformZoom?
    /// "1:42 · bar 57" under the pointer, nil when not hovering.
    @Published public internal(set) var hoverReadout: String?

    public init() {}
}

extension StudioViewModel {
    public var waveformSettings: WaveformDisplaySettings { settings.waveform }

    public func updateWaveformSettings(_ mutate: (inout WaveformDisplaySettings) -> Void) {
        var updated = settings.waveform
        mutate(&updated)
        guard updated != settings.waveform else { return }
        updateSettings { $0.waveform = updated }
    }

    /// Sets the lane zoom (nil = back to the default, e.g. on double-click).
    public func setWaveformZoom(_ zoom: WaveformZoom?) {
        waveformStage.zoom = zoom
    }
}
