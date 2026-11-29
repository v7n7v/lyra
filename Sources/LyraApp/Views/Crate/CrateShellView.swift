import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The open crate: Browse and Full (crate plan §3). One panel: the search row on top,
// then three columns, sources (left), songs (centre), Up next (right, always visible; a rail on narrow windows). The
// panel is flat and opaque: no blur, no glow; nothing in it redraws per frame.

@MainActor
struct CrateShellView: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    let layout: CrateShellLayout
    let windowWidth: Double
    /// Identifies this open crate to the results model (a view still fading out must not detach its successor).
    @State private var ownerID = UUID()

    init(viewModel: StudioViewModel, layout: CrateShellLayout, windowWidth: Double) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.layout = layout
        self.windowWidth = windowWidth
    }

    var body: some View {
        VStack(spacing: 10) {
            CrateSearchHeader(viewModel: viewModel, layout: layout)

            HStack(spacing: 0) {
                CrateSourcesSidebar(viewModel: viewModel)
                    .frame(width: CGFloat(layout.sidebarWidth))
                columnDivider
                CrateCentreColumn(viewModel: viewModel, layout: layout, windowWidth: windowWidth)
                columnDivider
                upNext
            }
            .frame(maxHeight: .infinity)
        }
        .padding(12)
        .background(CratePanelBackground())
        .tutorialAnchor(.crate)
        .onAppear {
            // The crate has room for its list: the lessons need not fall back to a sheet.
            if !viewModel.crateHasRoom { viewModel.crateHasRoom = true }
            shell.results.attach(viewModel, owner: ownerID)
        }
        .onDisappear { shell.results.detach(owner: ownerID) }
    }

    @ViewBuilder
    private var upNext: some View {
        let isRail = layout.upNext == .rail || shell.upNextFolded
        if isRail {
            UpNextRail(viewModel: viewModel, isForced: layout.upNext == .rail)
                .padding(.leading, 14)
        } else {
            UpNextColumn(viewModel: viewModel)
                .frame(width: CGFloat(CrateBrowseRules.upNextWidth) + 14)
        }
    }

    private var columnDivider: some View {
        Rectangle()
            .fill(CrateStyle.divider)
            .frame(width: 0.5)
    }
}
