import SwiftUI
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul U3. What a drop on a deck does, shared by the full deck card and the folded deck line: a file, a link,
// a streaming-site track or a crate song (`CrateDragItem`, validated "lyra-track:" text) loads that deck.

@MainActor
enum DeckDrop {
    /// The types a deck accepts.
    static let types: [UTType] = [.fileURL, .url, .plainText]

    /// Loads the first usable item of `providers` on `deck`. Returns true when something was taken.
    static func handle(_ providers: [NSItemProvider], on deck: DeckID, viewModel: StudioViewModel) -> Bool {
        if let fileProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            fileProvider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else if let str = item as? String { url = URL(string: str) }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in
                    if url.isFileURL {
                        viewModel.loadLocalFile(deck: deck, url: url)
                        viewModel.noteDeckTouched(deck, kind: .load)
                    } else {
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: url.absoluteString)
                    }
                }
            }
            return true
        }

        if let urlProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
            urlProvider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                let text: String?
                if let u = item as? URL {
                    text = u.absoluteString
                } else if let data = item as? Data {
                    text = URL(dataRepresentation: data, relativeTo: nil)?.absoluteString
                        ?? String(data: data, encoding: .utf8)
                } else if let str = item as? String {
                    text = str
                } else {
                    text = nil
                }
                guard let text else { return }
                Task { @MainActor in
                    if let url = URL(string: text), url.isFileURL {
                        viewModel.loadLocalFile(deck: deck, url: url)
                        viewModel.noteDeckTouched(deck, kind: .load)
                    } else {
                        _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
                    }
                }
            }
            return true
        }

        if let textProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }) {
            textProvider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let text: String?
                if let str = item as? String { text = str }
                else if let data = item as? Data { text = String(data: data, encoding: .utf8) }
                else { text = nil }
                guard let text else { return }
                Task { @MainActor in handleText(text, on: deck, viewModel: viewModel) }
            }
            return true
        }

        return false
    }

    /// Dropped text: a song dragged out of the crate's table (validated, then loaded like a click on A / B), or a link.
    @MainActor
    static func handleText(_ text: String, on deck: DeckID, viewModel: StudioViewModel) {
        if let drag = CrateTrackDrag(dragText: text) {
            viewModel.loadCrateTrack(drag, on: deck)
            viewModel.noteDeckTouched(deck, kind: .load)
        } else {
            _ = viewModel.handleDroppedURLOrText(deck: deck, text: text)
        }
    }
}
