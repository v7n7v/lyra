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
    /// Shown in the middle of an empty table.
    var emptyTitle: String = "No Songs"
    var emptyDetail: String = ""
    /// When this changes (a new search, another source) the table goes back to the top.
    var scrollResetKey: String = ""

    var body: some View {
        SongTableRepresentable(viewModel: viewModel, rows: rows, sort: $sort, columns: columns,
                               showsPlayedTime: showsPlayedTime, emptyTitle: emptyTitle, emptyDetail: emptyDetail,
                               scrollResetKey: scrollResetKey)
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
    let emptyTitle: String
    let emptyDetail: String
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
        container.setEmptyMessage(title: emptyTitle, detail: emptyDetail)
        container.controller.update(viewModel: viewModel, rows: rows, sort: sort, columns: columns,
                                    showsPlayedTime: showsPlayedTime, scrollResetKey: scrollResetKey)
        container.setHasRows(!rows.isEmpty)
    }
}

/// The scroll view and the "nothing here" message, one view for SwiftUI to size.
@MainActor
final class SongTableContainerView: NSView {
    let controller = SongTableController()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private var hasRows = false

    init() {
        super.init(frame: .zero)
        addSubview(controller.scrollView)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = SongTablePalette.secondary
        titleLabel.alignment = .center
        detailLabel.font = .systemFont(ofSize: 11.5)
        detailLabel.textColor = SongTablePalette.tertiary
        detailLabel.alignment = .center
        addSubview(titleLabel)
        addSubview(detailLabel)
        controller.onRowCountChange = { [weak self] count in self?.setHasRows(count > 0) }
        setHasRows(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func setEmptyMessage(title: String, detail: String) {
        if titleLabel.stringValue != title { titleLabel.stringValue = title; needsLayout = true }
        if detailLabel.stringValue != detail { detailLabel.stringValue = detail; needsLayout = true }
    }

    func setHasRows(_ value: Bool) {
        let changed = value != hasRows
        hasRows = value
        titleLabel.isHidden = value
        detailLabel.isHidden = value || detailLabel.stringValue.isEmpty
        if changed { needsLayout = true }
    }

    override func layout() {
        super.layout()
        controller.scrollView.frame = bounds
        guard !hasRows else { return }
        let width = min(340, max(0, bounds.width - 40))
        let titleSize = titleLabel.sizeThatFits(NSSize(width: width, height: 40))
        detailLabel.preferredMaxLayoutWidth = width
        let detailSize = detailLabel.stringValue.isEmpty ? .zero : detailLabel.sizeThatFits(NSSize(width: width, height: 200))
        let gap: CGFloat = detailSize.height > 0 ? 6 : 0
        let total = titleSize.height + gap + detailSize.height
        let top = max(SongTableMetrics.headerHeight + 8, (bounds.height - total) / 2)
        titleLabel.frame = NSRect(x: (bounds.width - width) / 2, y: top, width: width, height: titleSize.height)
        detailLabel.frame = NSRect(x: (bounds.width - width) / 2, y: top + titleSize.height + gap, width: width, height: detailSize.height)
    }
}
