import Foundation
import AVFoundation
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2); E1 may read it (maxQueueSize, filenameParts) but not edit it. Adds tracks to the queue. See docs/plans/overhaul-ownership.md.

// MARK: - Queue intake

/// Adds tracks to the queue from the library (local files) and from the YouTube Music bridge.
/// Skips tracks that are already waiting in the queue and keeps the status line informative.
@MainActor
enum QueueIntake {
    /// Upper bound on the whole queue, so a runaway import can't grow it without limit.
    static let maxQueueSize = 2000

    /// Appends items that are not already upcoming. `source` is an optional playlist / album name.
    static func add(_ items: [QueueItem], from source: String = "", to viewModel: StudioViewModel) {
        guard !items.isEmpty else {
            viewModel.statusMessage = "No playable tracks found on this page. Open a playlist or album first."
            return
        }
        let queue = viewModel.queue
        var waiting = Set(queue.upcoming.map(\.trackID))
        var fresh: [QueueItem] = []
        for item in items where waiting.insert(item.trackID).inserted { fresh.append(item) }
        let room = max(0, maxQueueSize - queue.items.count)
        let accepted = Array(fresh.prefix(room))
        queue.append(accepted)
        if !accepted.isEmpty { viewModel.reportTutorial(.queued) }

        let skipped = items.count - accepted.count
        var message = accepted.isEmpty
            ? "Already in Up next"
            : "Added \(accepted.count) song\(accepted.count == 1 ? "" : "s") to Up next"
        if !source.isEmpty, !accepted.isEmpty { message += " from \(source)" }
        if skipped > 0, !accepted.isEmpty { message += " (\(skipped) left out: already there, or the list is full)" }
        viewModel.statusMessage = message
    }

    /// Reads title / artist / duration from the files (falling back to the file name) and queues them in order.
    static func addLocal(_ urls: [URL], to viewModel: StudioViewModel) {
        guard !urls.isEmpty else { return }
        if urls.count > 8 { viewModel.statusMessage = "Reading \(urls.count) files…" }
        Task { @MainActor in
            var items: [QueueItem] = []
            for url in urls {
                items.append(await localItem(for: url))
            }
            add(items, to: viewModel)
        }
    }

    static func localItem(for url: URL) async -> QueueItem {
        let fallback = filenameParts(url)
        var title = fallback.title
        var artist = fallback.artist
        var seconds: Double?

        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) {
            let value = duration.seconds
            if value.isFinite, value > 0 { seconds = value }
        }
        if let metadata = try? await asset.load(.commonMetadata) {
            if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle).first,
               let value = try? await item.load(.stringValue), !value.isEmpty {
                title = value
            }
            if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtist).first,
               let value = try? await item.load(.stringValue), !value.isEmpty {
                artist = value
            }
        }
        return QueueItem(source: .local(path: url.path), title: title, artist: artist, durationSeconds: seconds)
    }

    /// "Artist - Title.mp3" → (artist, title); anything else → ("", file name).
    static func filenameParts(_ url: URL) -> (artist: String, title: String) {
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2, let first = parts.first, !first.trimmingCharacters(in: .whitespaces).isEmpty {
            let rest = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (first.trimmingCharacters(in: .whitespaces), rest) }
        }
        return ("", name)
    }
}
