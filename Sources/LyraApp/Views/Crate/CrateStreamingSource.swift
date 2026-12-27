import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). A streaming site inside its source (crate plan §3 "The streaming websites"): picking
// "YouTube Music", "Spotify" or "Apple Music" in the sidebar shows that service's own Library / Search pages in the
// centre column. The crate's page scripts keep hiding the site's own player bar while the page is silent
// (`ServicePageScripts`, silent-only); the keys A, B and + are in the page, "Add all to Up next" is in the pane header.
// Web views keep their one host (the stores own them), the sign-in and allow-list code is untouched.
// The old drawer's two panes live on in the header's Page menu: Library and Search side by side.

@MainActor
struct CrateStreamingSource: View {
    @ObservedObject var viewModel: StudioViewModel
    let service: StreamingService
    @ObservedObject private var crates = CrateLayoutStore.shared
    @State private var dropTargetedA = false
    @State private var dropTargetedB = false

    private var layout: CrateLayout { crates.layout }
    private var theme: StudioColorTheme { viewModel.colorTheme }

    /// "Single pane" is the default in the crate: the one-time switch from the old split default (the user's later
    /// choice is kept).
    private static let paneMigrationKey = "lyra.crateShell.singlePaneDefault1"

    var body: some View {
        VStack(spacing: 8) {
            if viewModel.isDraggingYouTubeTrack { dropZoneStrip }
            GeometryReader { geo in
                let sides = layout.visibleSides
                let paneWidth = sides.count == 2 ? max(240, (geo.size.width - 10) * 0.5) : geo.size.width
                HStack(spacing: 10) {
                    // Identified by side, so a pane keeps its web view when the mode or its slot changes.
                    ForEach(sides, id: \.self) { side in
                        pane(side, width: paneWidth)
                            .frame(width: paneWidth, height: geo.size.height)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.isDraggingYouTubeTrack)
        .onAppear {
            migratePaneDefault()
            align()
        }
        .onChange(of: service) { _, _ in align() }
        .onDisappear { syncShownLogins() }
    }

    // MARK: Panes

    private func pane(_ side: CrateSide, width: CGFloat) -> some View {
        let slot = layout.slot(side)
        return VStack(spacing: 6) {
            CratePaneHeader(
                viewModel: viewModel, slot: slot, width: width,
                onPage: { page in crates.update { $0.settingPage(page, on: side, enabled: CrateLayoutStore.sites) } },
                onSite: side == .left ? nil : { site in
                    crates.update { $0.settingService(site, on: side, enabled: CrateLayoutStore.sites) }
                },
                sideBySide: side == .left ? sideBySide : nil
            )
            .padding(.horizontal, 4)

            CratePaneWebView(slot: slot, viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
        }
    }

    /// One pane or two side by side (one keeps the left pane).
    private var sideBySide: Binding<Bool> {
        Binding(get: { layout.mode == .split }, set: { isSplit in
            crates.update { $0.settingMode(isSplit ? .split : .leftOnly) }
        })
    }

    // MARK: Layout bookkeeping

    /// The left pane shows the selected service; a right pane (two panes) shows the same service's other page. An older
    /// Lyra could show the right pane alone: it becomes the left one, which has the keys for all of it.
    private func align() {
        crates.update { current in
            var next = current.mode == .rightOnly
                ? CrateLayout(mode: .leftOnly, left: current.right, right: current.left) : current
            if next.left.service != service { next = next.settingService(service, on: .left, enabled: CrateLayoutStore.sites) }
            if next.right.service != service { next = next.settingService(service, on: .right, enabled: CrateLayoutStore.sites) }
            return next
        }
    }

    private func migratePaneDefault() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.paneMigrationKey) else { return }
        defaults.set(true, forKey: Self.paneMigrationKey)
        // The new one-pane default only applies when the layout was never saved: a stored layout is the user's own
        // choice, so it is left alone.
        guard crates.layouts.stored[CrateLayoutStore.sharedKey] == nil else { return }
        crates.update { $0.settingMode(.leftOnly) }
    }

    /// Leaving a site (another source, or the crate collapsing) copies its login to both decks, like the old crate's
    /// "Done" did.
    private func syncShownLogins() {
        let current = layout
        for shown in current.visibleServices {
            guard let side = current.visibleSide(showing: shown) else { continue }
            CratePaneBridge.syncLogin(current.slot(side), viewModel)
        }
    }

    // MARK: Drop zones (a song dragged out of the page onto a deck)

    private var dropZoneStrip: some View {
        HStack(spacing: 10) {
            deckDropZone(deck: .a, title: "Drop here to play \(viewModel.draggedTrackTitle) on deck A", isTargeted: $dropTargetedA)
            deckDropZone(deck: .b, title: "Drop here to play \(viewModel.draggedTrackTitle) on deck B", isTargeted: $dropTargetedB)
        }
        .frame(height: 40)
    }

    private func deckDropZone(deck: DeckID, title: String, isTargeted: Binding<Bool>) -> some View {
        let accent = theme.accent(for: deck)
        return HStack(spacing: 6) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 11.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isTargeted.wrappedValue ? CrateStyle.primaryText : CrateStyle.secondaryText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isTargeted.wrappedValue ? Color.white.opacity(0.08) : Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(isTargeted.wrappedValue ? accent.opacity(0.9) : Color.white.opacity(0.16),
                          style: StrokeStyle(lineWidth: isTargeted.wrappedValue ? 1.5 : 1, dash: [5, 4])))
        .onDrop(of: [.url, .plainText], isTargeted: isTargeted) { providers in
            handleDrop(providers, deck: deck)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider], deck: DeckID) -> Bool {
        var handled = false
        for provider in providers {
            let type: UTType
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) { type = .url }
            else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) { type = .plainText }
            else { continue }
            handled = true
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                guard let text = Self.text(of: item) else { return }
                Task { @MainActor in
                    _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                }
            }
        }
        return handled
    }

    /// The link or text a drop carries.
    nonisolated private static func text(of item: NSSecureCoding?) -> String? {
        if let url = item as? URL { return url.absoluteString }
        if let text = item as? String { return text }
        if let data = item as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }
}
