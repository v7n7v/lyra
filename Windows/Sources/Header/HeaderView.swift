import Foundation
import LyraWinUI
import LyraWinAppModel

/// the header (spec §2/§3: brand, status, AI DJ key, A ▸ B bar, record, ⋯ menu). Placeholder until its region lands.
@MainActor
public final class HeaderView: View {
    public let model: StudioViewModel
    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
    }
}
