import Foundation
import LyraWinUI
import LyraWinAppModel

/// the AI DJ panel (Setup/Live tabs) and live strip. Placeholder until its region lands.
@MainActor
public final class AIDJPanelView: View {
    public let model: StudioViewModel
    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
    }
}
