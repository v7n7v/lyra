import Foundation
import LyraWinUI
import LyraWinAppModel

/// the mixer (trim, 3-band EQ + kills, filter, FX, channel faders, crossfader, meters, cue). Placeholder until its region lands.
@MainActor
public final class MixerView: View {
    public let model: StudioViewModel
    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
    }
}
