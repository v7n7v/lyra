import Foundation
import LyraWinUI
import LyraWinAppModel

/// the crate (one search, sources, song table with fit lights and mini waveforms, Up next). Placeholder until its region lands.
@MainActor
public final class CrateView: View {
    public let model: StudioViewModel
    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
    }
}
