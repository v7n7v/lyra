import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// The song table: an NSTableView wrapped for SwiftUI with reused row views. Song (with its A and B keys), BPM, key and
// time; the bigger list adds a small waveform (cached images), energy and where the song comes from. Deck edges, played
// songs dimmed, keys (1 / 2, Return, Shift+Return, Space, Esc), drags onto a deck and Up next, the context menu.
//
// The rows come from the caller (`SongTableRow.make` / `SongTableRows.build`); the table never searches or formats.
// `sort` is the current order: a click on a header writes the new one back through the binding (the caller
// searches again with it). Pass a stable `rows` array (the same storage while nothing changed): the table skips
// an update when it sees the same array.

@MainActor
struct SongTableView: View {
    @ObservedObject var viewModel: StudioViewModel
    var rows: [SongTableRow]
    @Binding var sort: TrackSort
    var columns = OneConsoleLayout.SongColumns()
    /// History: the artist line also says when the song was played ("Hewan K. · 12 min ago").
    var showsPlayedTime: Bool = false
    /// When this changes (a new search, another source) the table goes back to the top.
    var scrollResetKey: String = ""

    var body: some View {
        SongTableRepresentable(viewModel: viewModel, rows: rows, sort: $sort, columns: columns,
                               showsPlayedTime: showsPlayedTime, scrollResetKey: scrollResetKey)
            .tutorialAnchor(.crateSongTable)
    }
}

// MARK: - The AppKit bridge

@MainActor
private struct SongTableRepresentable: NSViewRepresentable {
    let viewModel: StudioViewModel
    let rows: [SongTableRow]
    @Binding var sort: TrackSort
    let columns: OneConsoleLayout.SongColumns
    let showsPlayedTime: Bool
    let scrollResetKey: String

    func makeNSView(context: Context) -> SongTableContainerView {
        let container = SongTableContainerView()
        push(to: container)
        return container
    }

    func updateNSView(_ container: SongTableContainerView, context: Context) {
        push(to: container)
    }

    private func push(to container: SongTableContainerView) {
        let binding = $sort
        container.controller.onSortChange = { binding.wrappedValue = $0 }
        container.controller.update(viewModel: viewModel, rows: rows, sort: sort, columns: columns,
                                    showsPlayedTime: showsPlayedTime, scrollResetKey: scrollResetKey)
    }
}

/// The scroll view with its controller, one view for SwiftUI to size.
@MainActor
final class SongTableContainerView: NSView {
    let controller = SongTableController()

    init() {
        super.init(frame: .zero)
        addSubview(controller.scrollView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        controller.scrollView.frame = bounds
    }
}
