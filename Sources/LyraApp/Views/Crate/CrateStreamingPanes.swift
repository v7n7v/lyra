import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). Streaming sites inside their source (web panes, deck drop zones). See docs/plans/overhaul-ownership.md.

@MainActor
extension LibraryDrawerView {
    // MARK: - Free crates (YouTube Music, Apple Music, Spotify)

    var enabledServices: [StreamingService] { viewModel.settings.enabledServices }

    /// The layout of a crate tab: each of its two panes shows any enabled service's Browse or Search page.
    func crateLayout(_ tab: StreamingService) -> CrateLayout {
        crates.layout(for: tab, enabled: enabledServices)
    }

    /// "Done" in the full-height sheet: copies the session of every service the crate shows to both decks.
    func syncShownLogins() {
        guard let tab = viewModel.selectedLibraryTab.streamingService else {
            viewModel.statusMessage = "Synced YouTube Music login to Deck A & Deck B"
            SharedYTMusicWebStore.shared.setViewModel(viewModel)
            SharedYTMusicWebStore.shared.syncCookies()
            return
        }
        let layout = crateLayout(tab)
        for service in layout.visibleServices {
            guard let side = layout.visibleSide(showing: service) else { continue }
            CratePaneBridge.syncLogin(layout.slot(side), viewModel)
        }
        let names = layout.visibleServices.map(\.displayName).joined(separator: " & ")
        viewModel.statusMessage = layout.visibleServices == [.youtubeMusic]
            ? (viewModel.isYouTubeSignedIn ? "YouTube Music crate updated" : "Synced YouTube Music login to Deck A & Deck B")
            : "\(names) crate updated; syncing login to Deck A & Deck B"
    }

    @ViewBuilder
    func crateTab(_ tab: StreamingService) -> some View {
        if !enabledServices.contains(tab) {
            // The service was removed while its tab was selected: fall back to YouTube Music.
            Color.clear.onAppear { viewModel.selectedLibraryTab = .youtubeMusic }
        } else {
            let layout = crateLayout(tab)
            VStack(spacing: 8) {
                if isFullOverlay || viewModel.isDraggingYouTubeTrack {
                    dropZoneStrip
                }

                if !isFullOverlay && viewModel.showFullLibrarySheet {
                    // The web views live in the full-height sheet right now (a web view has one host).
                    VStack(spacing: 8) {
                        Image(systemName: layout.visibleServices.count == 1 ? layout.visibleServices[0].symbolName : "music.note.list")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("\(layout.visibleServices.map(\.displayName).joined(separator: " & ")) is open in the full-height crate sheet")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
                } else {
                    GeometryReader { geo in
                        let sides = layout.visibleSides
                        let paneWidth = sides.count == 2 ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width
                        HStack(spacing: 10) {
                            // Identified by side, so a pane keeps its web view when the mode or its slot changes.
                            ForEach(sides, id: \.self) { side in
                                cratePane(tab, side: side, layout: layout)
                                    .frame(width: paneWidth, height: geo.size.height)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    func cratePane(_ tab: StreamingService, side: CrateSide, layout: CrateLayout) -> some View {
        let slot = layout.slot(side)
        return GeometryReader { geo in
            VStack(spacing: 6) {
                CratePaneHeader(
                    viewModel: viewModel,
                    slot: slot,
                    width: geo.size.width,
                    enabled: enabledServices,
                    onService: { service in
                        crates.update(tab: tab, enabled: enabledServices) {
                            $0.settingService(service, on: side, enabled: enabledServices)
                        }
                    },
                    onPage: { page in
                        crates.update(tab: tab, enabled: enabledServices) {
                            $0.settingPage(page, on: side, enabled: enabledServices)
                        }
                    }
                )
                .padding(.horizontal, 4)

                CratePaneWebView(slot: slot, viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
            }
        }
    }

    var dropZoneStrip: some View {
        let expandedHeight: CGFloat = viewModel.isDraggingYouTubeTrack ? 46 : 34
        return HStack(spacing: 10) {
            deckDropZone(
                deck: .a,
                title: viewModel.isDraggingYouTubeTrack
                    ? "Drop \"\(viewModel.draggedTrackTitle)\" to Load Deck 1 (A)"
                    : "Drop Track Here → Deck 1 (A)",
                isTargeted: $dropTargetedA
            )
            deckDropZone(
                deck: .b,
                title: viewModel.isDraggingYouTubeTrack
                    ? "Drop \"\(viewModel.draggedTrackTitle)\" to Load Deck 2 (B)"
                    : "Drop Track Here → Deck 2 (B)",
                isTargeted: $dropTargetedB
            )
        }
        .frame(height: expandedHeight)
    }

    func deckDropZone(deck: DeckID, title: String, isTargeted: Binding<Bool>) -> some View {
        let accent = theme.accent(for: deck)
        return HStack(spacing: 6) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 11.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isTargeted.wrappedValue ? .primary : .secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isTargeted.wrappedValue ? accent.opacity(0.24) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted.wrappedValue ? accent.opacity(0.85) : Color.white.opacity(0.16),
                    style: StrokeStyle(lineWidth: isTargeted.wrappedValue ? 1.5 : 1, dash: [5, 4])
                )
        )
        .onDrop(of: [.url, .plainText], isTargeted: isTargeted) { providers in
            handleYouTubeDrop(providers, deck: deck)
        }
    }

    func handleYouTubeDrop(_ providers: [NSItemProvider], deck: DeckID) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let text = Self.extractString(from: item)
                    guard let text else { return }
                    Task { @MainActor in
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text = Self.extractString(from: item)
                    guard let text else { return }
                    Task { @MainActor in
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                    }
                }
            }
        }
        return handled
    }

    nonisolated static func extractString(from item: NSSecureCoding?) -> String? {
        if let url = item as? URL { return url.absoluteString }
        if let str = item as? String { return str }
        if let data = item as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }

}
