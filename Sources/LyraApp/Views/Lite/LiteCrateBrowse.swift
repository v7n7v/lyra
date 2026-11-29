import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: L1 (wave 3). The Lite console's open crate (crate plan §7): one panel with the search row on top
// (a single source menu where the Advanced console has the sidebar, the one search field, the result line, the height
// buttons) and, under it, the song list (no waveform and no energy column) next to Up next. It shares the Advanced
// console's pieces: the song table (`SongTableView`), the results model, Up next (`UpNextColumn`), the streaming source
// and the collapsed strip (`CrateCollapsedStrip`), so the LEDs, the fit lights and the deck edges look the same.
//
// The panel is flat and opaque: no blur, no glow; nothing in it redraws per frame. Every source of the Advanced sidebar
// is in the menu (moved, never lost): Search everything, Up next, History, AI DJ picks, Library, crates, folders and the
// streaming sites.

@MainActor
struct LiteCrateBrowse: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    /// Full: the crate alone under the header (the folded decks are not drawn).
    let isFull: Bool
    /// Identifies this open crate to the results model (a view still fading out must not detach its successor).
    @State private var ownerID = UUID()

    init(viewModel: StudioViewModel, isFull: Bool) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.isFull = isFull
    }

    var body: some View {
        VStack(spacing: 10) {
            LiteCrateHeader(viewModel: viewModel, isFull: isFull)

            HStack(spacing: 0) {
                LiteCrateCentre(viewModel: viewModel)
                Rectangle()
                    .fill(CrateStyle.divider)
                    .frame(width: 0.5)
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
        if shell.upNextFolded {
            UpNextRail(viewModel: viewModel, isForced: false)
                .padding(.leading, 14)
        } else {
            UpNextColumn(viewModel: viewModel)
                .frame(width: CGFloat(CrateBrowseRules.upNextWidth) + 14)
        }
    }
}

// MARK: - Header

/// The source menu, the one search field, the result line and the height buttons.
@MainActor
private struct LiteCrateHeader: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    @ObservedObject private var results: CrateResultsModel
    let isFull: Bool

    init(viewModel: StudioViewModel, isFull: Bool) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
        self.isFull = isFull
    }

    var body: some View {
        HStack(spacing: 10) {
            LiteSourceMenu(viewModel: viewModel)

            CrateSearchField(text: $shell.searchText, focusRequest: $shell.searchFocusRequested)
                .frame(minWidth: 220, idealWidth: 420, maxWidth: 460)
                .tutorialAnchor(.crateSearch)
                .onChange(of: shell.searchText) { _, text in
                    // One field searches everything: typing while a streaming site is open searches the songs instead.
                    if !text.isEmpty, shell.source.streamingService != nil { viewModel.selectCrateSource(.searchEverything) }
                }

            // A filter set in the Advanced console still narrows the list here: it stays visible and one click removes it.
            if !shell.filters.isEmpty {
                FlatTextButton(title: "Clear Filters", symbol: "line.3.horizontal.decrease.circle",
                               help: "Filters from the Advanced console are on: show every song again") {
                    shell.filters = TrackFilters()
                }
            }

            Spacer(minLength: 8)

            if shell.source.showsSongTable {
                Text(results.resultLine)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(CrateStyle.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }

            HStack(spacing: 2) {
                FlatIconButton(
                    symbol: isFull ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: isFull ? "Back to Browse: the decks stay on one line above" : "Full crate: the whole window for the list",
                    isOn: isFull
                ) {
                    viewModel.setCrateHeight(isFull ? .browse : .full)
                }
                FlatIconButton(symbol: "chevron.down", help: "Collapse the crate (Esc)") {
                    withCrateRegionSwap { viewModel.collapseCrate() }
                }
            }
        }
        .frame(height: 34)
    }
}

// MARK: - Source menu

/// The sidebar's rows in one menu: the button names the current source.
@MainActor
private struct LiteSourceMenu: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    @ObservedObject private var results: CrateResultsModel
    @ObservedObject private var crates: CrateStore
    /// The enabled services, kept current from the settings (the menu does not observe the whole view model).
    @State private var services: [StreamingService]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
        self.crates = viewModel.trackLibrary.crates
        self._services = State(initialValue: viewModel.settings.enabledServices)
    }

    private var sections: [CrateSidebarSection] {
        CrateSidebarBuilder.sections(crates: crates.crates, folders: results.folders, counts: results.counts,
                                     enabledServices: services)
    }

    var body: some View {
        let sections = sections
        Menu {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        Button {
                            viewModel.selectCrateSource(row.source)
                        } label: {
                            if shell.source == row.source {
                                Label(LiteCrateSources.menuTitle(for: row), systemImage: "checkmark")
                            } else {
                                Text(LiteCrateSources.menuTitle(for: row))
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Add Files or a Folder…") { addFiles() }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(StudioPalette.ledGreen)
                    .frame(width: 6, height: 6)
                Text(LiteCrateSources.title(for: shell.source, in: sections))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CrateStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(CrateStyle.tertiaryText)
            }
            .padding(.horizontal, 11)
            .frame(width: 190, height: 28)
            .flatChrome()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Where the songs come from: search, Up next, History, your Library, crates and streaming sites")
        .accessibilityLabel("Source")
        .accessibilityValue(LiteCrateSources.title(for: shell.source, in: sections))
        .tutorialAnchor(.crateSources)
        .onReceive(viewModel.crateShell.enabledServicesChanges(for: viewModel)) { services = $0 }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
        if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
    }
}

// MARK: - Centre

/// The song list for every source that lists songs, the streaming site for a streaming source.
@MainActor
private struct LiteCrateCentre: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    @ObservedObject private var results: CrateResultsModel

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
    }

    var body: some View {
        Group {
            if let service = shell.source.streamingService {
                CrateStreamingSource(viewModel: viewModel, service: service)
                    .padding(.horizontal, 14)
            } else {
                table
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var table: some View {
        ZStack {
            // The Lite song list has no waveform and no energy column (crate plan §7).
            SongTableView(viewModel: viewModel, rows: results.rows, sort: sortBinding,
                          showsWaveform: LiteCrateLayout.tableColumns.waveform,
                          showsEnergy: LiteCrateLayout.tableColumns.energy)
                .tutorialAnchor(.crateSongTable)
                .tutorialAnchor(.localFiles)
                .tutorialAnchor(.historyList)
            if results.hasRefreshed, results.rows.isEmpty {
                LiteEmptyState(viewModel: viewModel, shell: shell)
            }
        }
        .padding(.horizontal, 14)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in handleFileDrop(providers) }
    }

    /// The table's sort: the user's choice once made, else the source's own order or best fit.
    private var sortBinding: Binding<TrackSort> {
        Binding(
            get: { CrateSearchRules.effectiveSort(shell.sort, userChose: shell.sortIsUserChosen, source: shell.source) },
            set: { shell.userSorted($0) })
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else { url = nil }
                guard let url, url.isFileURL else { return }
                Task { @MainActor in viewModel.addLocalFiles([url]) }
            }
        }
        return handled
    }
}

// MARK: - Empty state

/// What the list says when it has no rows: a quiet, plain sentence and the one action that fixes it.
@MainActor
private struct LiteEmptyState: View {
    let viewModel: StudioViewModel
    @ObservedObject var shell: CrateShellModel

    var body: some View {
        let content = message
        VStack(spacing: 8) {
            Image(systemName: content.symbol)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(CrateStyle.tertiaryText)
            Text(content.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(CrateStyle.secondaryText)
            Text(content.detail)
                .font(.system(size: 11.5))
                .foregroundStyle(CrateStyle.tertiaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if content.offersAdd {
                FlatTextButton(title: "Add Music", symbol: "plus", help: "Add audio files or a folder") { addFiles() }
                    .padding(.top, 4)
            }
        }
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var message: (symbol: String, title: String, detail: String, offersAdd: Bool) {
        let searching = !shell.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searching || !shell.filters.isEmpty {
            return ("magnifyingglass", "No songs match", "Try fewer words.", false)
        }
        switch shell.source {
        case .library, .searchEverything, .folder:
            return ("music.note.list", "No songs yet",
                    "Add audio files or a folder, or drop them here (MP3, WAV, FLAC, M4A, AIFF, AAC).", true)
        case .history:
            return ("clock.arrow.circlepath", "Nothing played yet", "Songs you play on Deck A or B show up here.", false)
        case .upNext:
            return ("list.number", "Nothing queued", "Press a song's + key, or drag it onto Up next.", false)
        case .aiDJPicks:
            return ("wand.and.stars", "No AI DJ picks waiting", "Songs the AI DJ adds to the queue are listed here.", false)
        case .crate:
            return ("tray", "This crate is empty", "Right-click a song and choose Add to Crate.", false)
        case .streaming, .sounds:
            return ("music.note", "", "", false)
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
        if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
    }
}
