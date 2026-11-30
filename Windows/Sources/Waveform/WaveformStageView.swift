import Foundation
import LyraWinUI
import LyraWinAppModel

/// the waveform stage (RGB lanes, overviews, playheads, beat grid, zoom). Placeholder until its region lands.
@MainActor
public final class WaveformStageView: View {
    public let model: StudioViewModel
    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
    }
}
