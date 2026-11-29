import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). The Library (Local Files) and History lists, now the song table (crate plan §3
// Songs table) with the search bar and filter chips above it. U5's drawer calls `localTab` and `historyTab`; this
// file reads only `viewModel` and `localSearchText` from the drawer.
// Moved, never lost: Add Files, Queue All, dropping files to add them, load on Deck A / B (row keycaps, 1 / 2, the
// right-click menu, double-click), add to the queue (the + keycap, Return, the menu). The Learn Lyra anchors
// `localFiles` and `historyList` stay on these two lists; the table inside carries `crateSongTable`.

@MainActor
extension LibraryDrawerView {
    // MARK: - Local Files (the Library source)

    var localTab: some View {
        CrateSongList(
            viewModel: viewModel,
            source: .library,
            searchText: $localSearchText,
            prompt: "Search your library",
            emptyTitle: "No Local Tracks",
            emptyDetail: "Add files or drop audio here (MP3 / WAV / FLAC / M4A / AIFF / AAC)."
        ) { rows in
            HStack(spacing: 6) {
                FlatTextButton(title: "Add Files", symbol: "plus", help: "Add audio files or a folder") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
                    if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
                }
                FlatTextButton(title: "Queue All", symbol: "text.badge.plus",
                               help: "Add every song shown to the end of the queue") {
                    QueueIntake.add(rows.map { $0.result.record.queueItem }, to: viewModel)
                }
                .disabled(rows.isEmpty)
            }
            .frame(height: 32)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers)
        }
        .tutorialAnchor(.localFiles)
    }

    func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in viewModel.addLocalFiles([url]) }
            }
        }
        return handled
    }

    // MARK: - Mix History

    var historyTab: some View {
        CrateSongList(
            viewModel: viewModel,
            source: .history,
            searchText: $localSearchText,
            defaultSort: TrackSort(key: .position),
            prompt: "Search your history",
            showsPlayedTime: true,
            emptyTitle: "No Mix History Yet",
            emptyDetail: "Tracks you play on Deck A or B will appear here."
        )
        .tutorialAnchor(.historyList)
    }
}
