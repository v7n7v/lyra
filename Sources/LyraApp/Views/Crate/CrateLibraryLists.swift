import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). The Local Files and History lists (replaced by the song table). See docs/plans/overhaul-ownership.md.

@MainActor
extension LibraryDrawerView {
    // MARK: - Local Files

    var localTab: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                FlatTextButton(title: "Add Files", symbol: "plus", help: "Add audio files or a folder") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = true
                    panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
                    if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
                }

                FlatSearchField(prompt: "Search local tracks", text: $localSearchText)
                    .frame(maxWidth: 260)

                FlatTextButton(title: "Queue All", symbol: "text.badge.plus",
                               help: "Add every track shown to the end of the queue") {
                    QueueIntake.addLocal(filteredLocalFiles, to: viewModel)
                }
                .disabled(filteredLocalFiles.isEmpty)
                Spacer()
                Text("\(filteredLocalFiles.count) tracks")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if filteredLocalFiles.isEmpty {
                ContentUnavailableView(
                    "No Local Tracks",
                    systemImage: "music.note.list",
                    description: Text("Add files or drop audio here (MP3 / WAV / FLAC / M4A / AIFF / AAC).")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredLocalFiles, id: \.self) { url in
                    HStack(spacing: 12) {
                        Image(systemName: "waveform")
                            .foregroundStyle(theme.deckA)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(localTitle(url))
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(localSubtitle(url))
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        rowActions(
                            onQueue: { QueueIntake.addLocal([url], to: viewModel) },
                            onLoad: { viewModel.loadLocalFile(deck: $0, url: url) }
                        )
                    }
                    .contextMenu {
                        Button("Add to Queue") { QueueIntake.addLocal([url], to: viewModel) }
                        Divider()
                        Button("Load on Deck A") { viewModel.loadLocalFile(deck: .a, url: url) }
                        Button("Load on Deck B") { viewModel.loadLocalFile(deck: .b, url: url) }
                    }
                    .listRowBackground(Color.white.opacity(0.03))
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers)
        }
        .tutorialAnchor(.localFiles)
    }

    var filteredLocalFiles: [URL] {
        localSearchText.isEmpty
            ? viewModel.localLibraryFiles
            : viewModel.localLibraryFiles.filter {
                $0.lastPathComponent.localizedCaseInsensitiveContains(localSearchText)
                    || localTitle($0).localizedCaseInsensitiveContains(localSearchText)
            }
    }

    /// The per-row actions shared by Local Files and History: optional Queue, then Deck A / Deck B.
    func rowActions(onQueue: (() -> Void)? = nil, onLoad: @escaping (DeckID) -> Void) -> some View {
        HStack(spacing: 2) {
            if let onQueue {
                FlatIconButton(symbol: "text.badge.plus", help: "Add to the end of the queue", action: onQueue)
            }
            ForEach([DeckID.a, .b], id: \.self) { deck in
                FlatTextButton(title: "Deck \(deck.rawValue)", tint: theme.accent(for: deck),
                               help: "Load on Deck \(deck.rawValue)") { onLoad(deck) }
            }
        }
    }

    /// A bundled sample shows its real title; any other file its name without the extension.
    func localTitle(_ url: URL) -> String {
        TutorialSampleLibrary.sample(forFileURL: url)?.title ?? url.deletingPathExtension().lastPathComponent
    }

    /// A bundled sample says what it is (not a path inside Lyra.app); other files show their folder, with
    /// the home folder written as ~.
    func localSubtitle(_ url: URL) -> String {
        if let sample = TutorialSampleLibrary.sample(forFileURL: url) {
            return "Sample song · \(sample.artist) · free to use (CC0)"
        }
        return (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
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
        Group {
            if viewModel.history.isEmpty {
                ContentUnavailableView(
                    "No Mix History Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Tracks you play on Deck A or B will appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(viewModel.history) { entry in
                    HStack(spacing: 12) {
                        FlatTag(text: entry.deck.rawValue, tint: theme.accent(for: entry.deck))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.track.title.isEmpty ? "Unknown Track" : entry.track.title)
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(entry.track.artist)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(entry.playedAt, style: .time)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        rowActions(onQueue: queueAction(for: entry), onLoad: { reload(entry, to: $0) })
                    }
                    .listRowBackground(Color.white.opacity(0.03))
                    .contextMenu {
                        if let queue = queueAction(for: entry) { Button("Add to Queue", action: queue) }
                        Button("Load on Deck A") { reload(entry, to: .a) }
                        Button("Load on Deck B") { reload(entry, to: .b) }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .tutorialAnchor(.historyList)
    }

    /// Adds a song you played before to the end of the queue (nil when the entry has nothing to play).
    func queueAction(for entry: MixHistoryEntry) -> (() -> Void)? {
        let track = entry.track
        let source: QueueSource
        switch track.source {
        case .youtubeMusic(let videoID, _):
            guard !videoID.isEmpty else { return nil }
            source = .youtube(videoID: videoID)
        case .localFile(let path):
            source = .local(path: path)
        case .stream(let service, let trackID, _):
            source = .streaming(service, trackID: trackID)
        case .empty:
            return nil
        }
        return {
            let item = QueueItem(source: source, title: track.title.isEmpty ? "Unknown Track" : track.title,
                                 artist: track.artist, durationSeconds: track.duration > 0 ? track.duration : nil,
                                 artworkURL: track.artworkURL)
            QueueIntake.add([item], from: "History", to: viewModel)
        }
    }

    func reload(_ entry: MixHistoryEntry, to deck: DeckID) {
        switch entry.track.source {
        case .youtubeMusic(let videoID, _):
            viewModel.loadYouTubeTrack(
                deck: deck, videoID: videoID, title: entry.track.title,
                artist: entry.track.artist, artworkURL: entry.track.artworkURL, autoPlay: nil
            )
        case .localFile(let path):
            viewModel.loadLocalFile(deck: deck, url: URL(fileURLWithPath: path), autoPlay: nil)
        case .stream(let service, let trackID, _):
            viewModel.loadStreamTrack(deck: deck, service: service, trackID: trackID, title: entry.track.title,
                                      artist: entry.track.artist, artworkURL: entry.track.artworkURL, autoPlay: nil)
        case .empty:
            break
        }
    }
}
