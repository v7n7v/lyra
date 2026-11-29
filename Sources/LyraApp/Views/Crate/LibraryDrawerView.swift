import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The crate shell: heights, header row, which pane shows. See docs/plans/overhaul-ownership.md.

/// Slim bottom crate dock, expandable drawer, or full-height 2-pane YT Music Crate & Sign-In sheet.
@MainActor
public struct LibraryDrawerView: View {
    @ObservedObject public var viewModel: StudioViewModel
    public var isFullOverlay: Bool = false
    @ObservedObject var queue: QueueModel

    @State var localSearchText = ""
    /// Free crates: the per-tab pane layouts, shared by the inline drawer and the full-height sheet.
    @ObservedObject var crates = CrateLayoutStore.shared
    @State var dropTargetedA = false
    @State var dropTargetedB = false

    public init(viewModel: StudioViewModel, isFullOverlay: Bool = false) {
        self.viewModel = viewModel
        self.isFullOverlay = isFullOverlay
        self.queue = viewModel.queue
    }

    var theme: StudioColorTheme { viewModel.colorTheme }

    public var body: some View {
        VStack(spacing: 10) {
            if isFullOverlay || viewModel.isLibraryExpanded {
                expandedHeader
                GeometryReader { proxy in
                    // Never squeeze the web crate into a sliver (YouTube's own
                    // player bar would overlap its header); offer the full crate instead.
                    if isFullOverlay || proxy.size.height >= Self.minimumCrateHeight {
                        Group {
                            switch viewModel.selectedLibraryTab {
                            case .youtubeMusic: crateTab(.youtubeMusic)
                            case .service(let service): crateTab(service)
                            case .localFiles: localTab
                            case .history: historyTab
                            case .queue:
                                QueuePanelView(
                                    viewModel: viewModel,
                                    nowPlayingA: viewModel.deckA.track?.id,
                                    nowPlayingB: viewModel.deckB.track?.id
                                )
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    } else {
                        notEnoughRoomBar
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: Bool.self) { $0.size.height >= Self.minimumCrateHeight } action: { hasRoom in
                    if !isFullOverlay, viewModel.crateHasRoom != hasRoom { viewModel.crateHasRoom = hasRoom }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                collapsedDock
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isFullOverlay || viewModel.isLibraryExpanded ? 12 : 9)
        .hardwarePanel(
            tint: nil,
            cornerRadius: isFullOverlay ? 26 : 22,
            glowIntensity: 0.08
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: viewModel.isLibraryExpanded)
        .animation(.easeInOut(duration: 0.18), value: viewModel.isDraggingYouTubeTrack)
        .tutorialAnchor(.crate)
    }

    nonisolated static let minimumCrateHeight: CGFloat = 240

    var notEnoughRoomBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.expand.vertical")
                .foregroundStyle(.secondary)
            Text("Make the window taller to browse here, or open the full crate.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    viewModel.showFullLibrarySheet = true
                }
            } label: {
                Label("Open Crate", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 24)
            }
            .buttonStyle(FlatButtonStyle(prominent: true))
        }
        .padding(.horizontal, 4)
        .frame(height: 40)
    }

    // MARK: - Top bar (expanded header and collapsed dock share it)

    /// Collapsed: the same one-row bar as the expanded header, plus a short summary.
    var collapsedDock: some View { topBar(collapsed: true) }

    var expandedHeader: some View { topBar(collapsed: false) }

    /// One row: [⌄/⌃] [Streaming · Local Files · History · Queue] … [one / two panes] [⤢ or Done].
    func topBar(collapsed: Bool) -> some View {
        HStack(spacing: 10) {
            if isFullOverlay {
                Text("Crate")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .padding(.leading, 4)
            } else {
                FlatIconButton(symbol: collapsed ? "chevron.up" : "chevron.down",
                               help: collapsed ? "Show the Library" : "Hide the Library") {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        viewModel.isLibraryExpanded = collapsed
                    }
                }
            }

            LibraryTabBar(viewModel: viewModel, queueLabel: queueTabLabel) { _ in
                guard collapsed else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    viewModel.isLibraryExpanded = true
                }
            }

            Spacer(minLength: 8)

            if collapsed {
                Text(crateSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let tab = viewModel.selectedLibraryTab.streamingService,
                      !(viewModel.showFullLibrarySheet && !isFullOverlay) {
                paneCountToggle(tab)
            }

            if isFullOverlay {
                Button {
                    // Copies the session of every service the crate shows (cookies + storage) to both decks.
                    syncShownLogins()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                } label: {
                    Text("Done")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                }
                .buttonStyle(FlatButtonStyle(prominent: true))
                .help("Close the full crate and copy the logins to both decks")
            } else {
                FlatIconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open the full-height crate") {
                    if viewModel.selectedLibraryTab.streamingService == nil {
                        viewModel.selectedLibraryTab = .youtubeMusic
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = true
                    }
                }
            }
        }
        .frame(height: 28)
    }

    /// One pane or two side by side (one pane keeps the left pane; its service menu picks anything).
    func paneCountToggle(_ tab: StreamingService) -> some View {
        let layout = crateLayout(tab)
        let isSplit = layout.mode == .split
        return FlatIconButton(symbol: isSplit ? "rectangle" : "rectangle.split.2x1",
                              help: isSplit ? "Show one pane" : "Show two panes side by side") {
            crates.update(tab: tab, enabled: enabledServices) { $0.settingMode(isSplit ? .leftOnly : .split) }
        }
        .tutorialAnchor(.cratePaneToggle)
    }

    var crateSummary: String {
        let localCount = viewModel.localLibraryFiles.count
        let historyCount = viewModel.history.count
        return "\(localCount) Local • \(historyCount) History • \(queue.upcoming.count) Queued"
    }

    var queueTabLabel: String {
        let queued = queue.upcoming.count
        return queued > 0 ? "Queue \(queued)" : "Queue"
    }

}
