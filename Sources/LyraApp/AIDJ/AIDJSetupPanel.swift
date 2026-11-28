import SwiftUI
import LyraCore

// Overhaul ownership: U1 (wave 2). The AI DJ setup panel (plan §3 Controls): What to play (My queue / Pick for
// me: genre, vibe, length, era, mode), Mixing (style, blend length, tempo handling, glide), When the queue ends
// (keep going / stop) and the connection line. Opened by the header's AI DJ key (U2) as popover content.
// FROZEN: `AIDJSetupPanel(viewModel:dismiss:)`. Scaffold placeholder: today's AI DJ popover content.

struct AIDJSetupPanel: View {
    @ObservedObject var viewModel: StudioViewModel
    let dismiss: () -> Void

    var body: some View {
        AIDJPopoverContent(viewModel: viewModel, session: viewModel.aiDJSession, dismiss: dismiss)
    }
}
