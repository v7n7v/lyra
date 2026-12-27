import SwiftUI
import LyraCore
import LyraDSP

// The song list: a search row, the songs, and Up next beside them. It is always on screen. The bigger list adds the
// sources as a sidebar; under the decks they are a menu in the search row. One view in both sizes, so the songs, the
// scroll position and an open streaming site stay when the size changes. Flat and opaque, nothing redraws per frame.

@MainActor
struct SongListPanel: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    private let window: OneConsoleLayout
    private let windowWidth: Double
    /// Identifies this list to the results model (a view that is going away must not detach its successor).
    @State private var ownerID = UUID()

    init(viewModel: StudioViewModel, layout: OneConsoleLayout, windowWidth: Double) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.window = layout
        self.windowWidth = windowWidth
    }

    var body: some View {
        var layout = window
        if shell.upNextFolded { layout.upNext = .rail }
        return VStack(spacing: 10) {
            SongListHeader(viewModel: viewModel, isBig: layout.isListBig)
            HStack(spacing: 0) {
                if layout.showsSidebar {
                    CrateSourcesSidebar(viewModel: viewModel)
                        .frame(width: CGFloat(CrateBrowseRules.sidebarWidth))
                    divider
                }
                CrateCentreColumn(viewModel: viewModel, isBig: layout.isListBig,
                                  songsWidth: layout.songsWidth(windowWidth: windowWidth))
                divider
                if layout.upNext == .rail {
                    UpNextRail(viewModel: viewModel, isForced: window.upNext == .rail)
                        .padding(.leading, 14)
                } else {
                    UpNextColumn(viewModel: viewModel)
                        .frame(width: CGFloat(CrateBrowseRules.upNextWidth) + 14)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding([.horizontal, .top], CGFloat(OneConsoleLayout.listPadding))
        .padding(.bottom, CGFloat(OneConsoleLayout.listBottomPadding))
        .background(CratePanelBackground())
        .tutorialAnchor(.crate)
        .onAppear { shell.results.attach(viewModel, owner: ownerID) }
        .onDisappear { shell.results.detach(owner: ownerID) }
    }

    private var divider: some View {
        Rectangle().fill(CrateStyle.divider).frame(width: 0.5)
    }
}
