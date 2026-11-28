import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). Scaffold placeholders for the new crate shell pieces (crate plan §3):
// the collapsed strip, the sources sidebar and the Up next column with the AI DJ card.
// FROZEN: `CrateCollapsedStrip(viewModel:)`, `CrateSourcesSidebar(viewModel:)`, `UpNextColumn(viewModel:)`.
// They draw nothing yet; the current drawer is unchanged.

/// One 40 pt line: search (⌘K), Up next with the next song's name, BPM, key and fit light, the AI DJ countdown,
/// the counts.
@MainActor
struct CrateCollapsedStrip: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View { EmptyView() }
}

/// Find (Search everything, Up next, History, AI DJ picks), My music (Library, crates, folders), Streaming.
/// The selected source has an LED dot, nothing else.
@MainActor
struct CrateSourcesSidebar: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View { EmptyView() }
}

/// Always visible: the AI DJ card, the queue rows with BPM, key and fit light, a pin, a drop zone, and
/// "When it ends: keep going · <genre>".
@MainActor
struct UpNextColumn: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View { EmptyView() }
}
