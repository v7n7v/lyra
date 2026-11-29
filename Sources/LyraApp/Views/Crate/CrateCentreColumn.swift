import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The crate's centre column (crate plan §3 "Songs (centre), a table"): the song table
// (U6's `SongTableView`) for every source that lists songs, the streaming site for a streaming source, the crate's
// header with its arrange list, and the quiet empty states.

@MainActor
struct CrateCentreColumn: View {
    let viewModel: StudioViewModel
    @ObservedObject var shell: CrateShellModel
    @ObservedObject var results: CrateResultsModel
    let layout: CrateShellLayout
    let windowWidth: Double

    init(viewModel: StudioViewModel, layout: CrateShellLayout, windowWidth: Double) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
        self.layout = layout
        self.windowWidth = windowWidth
    }

    var body: some View {
        Group {
            if let service = shell.source.streamingService {
                CrateStreamingSource(viewModel: viewModel, service: service)
                    .padding(.horizontal, 14)
            } else if shell.source == .sounds {
                SoundsPane(viewModel: viewModel)
                    .padding(.horizontal, 14)
            } else {
                songs
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Songs

    private var songs: some View {
        VStack(spacing: 0) {
            if case .crate(let id) = shell.source {
                CrateHeaderBar(viewModel: viewModel, shell: shell, crateID: id)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            if case .crate(let id) = shell.source, shell.arrangingCrate == id {
                CrateArrangeList(viewModel: viewModel, crateID: id)
                    .padding(.horizontal, 14)
            } else {
                table
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in handleFileDrop(providers) }
    }

    private var table: some View {
        let columns = CrateShellLayout.tableColumns(centreWidth: layout.centreWidth(windowWidth: windowWidth))
        return ZStack {
            SongTableView(viewModel: viewModel, rows: results.rows, sort: sortBinding,
                          showsWaveform: columns.waveform, showsEnergy: columns.energy)
                .tutorialAnchor(.crateSongTable)
                .tutorialAnchor(.localFiles)
                .tutorialAnchor(.historyList)
            if results.hasRefreshed, results.rows.isEmpty {
                CrateEmptyState(viewModel: viewModel, shell: shell)
                    .allowsHitTesting(true)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

// MARK: - Empty states

/// What the table says when it has no rows: a quiet, plain sentence and the one action that fixes it.
@MainActor
private struct CrateEmptyState: View {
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
            } else if !shell.filters.isEmpty {
                FlatTextButton(title: "Clear Filters", help: "Show songs again") { shell.filters = TrackFilters() }
                    .padding(.top, 4)
            }
        }
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var message: (symbol: String, title: String, detail: String, offersAdd: Bool) {
        let searching = !shell.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searching || !shell.filters.isEmpty {
            return ("magnifyingglass", "No songs match", "Try fewer words, or remove a filter.", false)
        }
        switch shell.source {
        case .library, .searchEverything, .folder:
            return ("music.note.list", "No songs yet",
                    "Add audio files or a folder, or drop them here (MP3, WAV, FLAC, M4A, AIFF, AAC).", true)
        case .history:
            return ("clock.arrow.circlepath", "Nothing played yet", "Songs you play on Deck A or B show up here.", false)
        case .upNext:
            return ("list.number", "Nothing queued", "Press Return on a song, or drag it onto Up next.", false)
        case .aiDJPicks:
            return ("wand.and.stars", "No AI DJ picks waiting", "Songs the AI DJ adds to the queue are listed here.", false)
        case .crate:
            return ("tray", "This crate is empty", "Drag songs onto it in the sidebar, or use Add to Crate on a song.", false)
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

// MARK: - Crate header and arrange list

/// The crate's name and what you can do with it: arrange its songs, queue them all.
@MainActor
private struct CrateHeaderBar: View {
    let viewModel: StudioViewModel
    @ObservedObject var shell: CrateShellModel
    @ObservedObject private var crates: CrateStore
    let crateID: UUID

    init(viewModel: StudioViewModel, shell: CrateShellModel, crateID: UUID) {
        self.viewModel = viewModel
        self.shell = shell
        self.crates = viewModel.trackLibrary.crates
        self.crateID = crateID
    }

    var body: some View {
        let crate = crates.crate(withID: crateID)
        HStack(spacing: 10) {
            Text(crate?.name ?? "Crate")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(CrateStyle.primaryText)
                .lineLimit(1)
            Text("\(crate?.tracks.count ?? 0) song\((crate?.tracks.count ?? 0) == 1 ? "" : "s")")
                .font(.system(size: 11.5))
                .foregroundStyle(CrateStyle.tertiaryText)
            Spacer()
            FlatTextButton(title: shell.arrangingCrate == crateID ? "Done" : "Arrange", symbol: "arrow.up.arrow.down",
                           isOn: shell.arrangingCrate == crateID,
                           help: "Drag songs into the order you want them in") {
                shell.arrangingCrate = shell.arrangingCrate == crateID ? nil : crateID
            }
            .disabled((crate?.tracks.count ?? 0) < 2)
            FlatTextButton(title: "Queue All", symbol: "text.badge.plus", help: "Add every song in this crate to Up next") {
                guard let crate else { return }
                let items = crate.tracks.map {
                    CrateTrackDrag(source: $0.source, title: $0.title, artist: $0.artist, durationSeconds: $0.durationSeconds,
                                   artworkURL: $0.artworkURL).queueItem
                }.filter { CrateStore.isValid($0.source) }
                QueueIntake.add(items, from: crate.name, to: viewModel)
            }
            .disabled((crate?.tracks.isEmpty) ?? true)
        }
        .frame(height: 30)
    }
}

/// The crate's songs as a plain list you can drag into order, and take songs out of.
@MainActor
private struct CrateArrangeList: View {
    let viewModel: StudioViewModel
    @ObservedObject private var crates: CrateStore
    let crateID: UUID

    init(viewModel: StudioViewModel, crateID: UUID) {
        self.viewModel = viewModel
        self.crates = viewModel.trackLibrary.crates
        self.crateID = crateID
    }

    var body: some View {
        let tracks = crates.crate(withID: crateID)?.tracks ?? []
        List {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, ref in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CrateStyle.tertiaryText)
                        .frame(width: 14)
                    Text("\(offset + 1)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CrateStyle.tertiaryText)
                        .monospacedDigit()
                        .frame(width: 24, alignment: .trailing)
                    CrateArtwork(urlString: ref.artworkURL, isLocal: ref.source.isLocal, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ref.title.isEmpty ? "Unknown Track" : ref.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(CrateStyle.primaryText)
                            .lineLimit(1)
                        Text(ref.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(CrateStyle.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    FlatIconButton(symbol: "minus.circle", help: "Take this song out of the crate") {
                        crates.remove([ref.id], from: crateID)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 38)
                .listRowBackground(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CrateStyle.cardFill).padding(.vertical, 1))
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
            }
            .onMove { source, destination in crates.move(in: crateID, fromOffsets: source, toOffset: destination) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
