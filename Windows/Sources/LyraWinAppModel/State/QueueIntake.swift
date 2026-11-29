import Foundation
import LyraCore
import LyraDSP

// MARK: - Queue intake

/// Adds tracks to the queue from the library (local files) and from the streaming Library bridge.
/// Skips tracks that are already waiting in the queue and keeps the status line informative.
/// (From QueuePanelView.swift on the Mac: the non-UI half.)
@MainActor
public enum QueueIntake {
    /// Upper bound on the whole queue, so a runaway import can't grow it without limit.
    public static let maxQueueSize = 2000

    /// Appends items that are not already upcoming. `source` is an optional playlist / album name.
    public static func add(_ items: [QueueItem], from source: String = "", to viewModel: StudioViewModel) {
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
            ? "Already in the queue"
            : "Queued \(accepted.count) track\(accepted.count == 1 ? "" : "s")"
        if !source.isEmpty, !accepted.isEmpty { message += " from \(source)" }
        if skipped > 0, !accepted.isEmpty { message += " (\(skipped) skipped: already queued or queue full)" }
        viewModel.statusMessage = message
    }

    /// Reads duration from the files (title / artist fall back to the file name) and queues them in order.
    public static func addLocal(_ urls: [URL], to viewModel: StudioViewModel) {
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

    /// Windows: the duration comes from the decoder (`AVAudioFile`); title and artist come from the file name
    /// ("Artist - Title.mp3"). The Mac also reads the ID3 / iTunes tags; LyraDSP's tag reader is not public
    /// on Windows yet, so tags are not consulted here (the deck itself still shows them once loaded).
    public static func localItem(for url: URL) async -> QueueItem {
        let parts = filenameParts(url)
        let seconds: Double? = await Task.detached(priority: .utility) { () -> Double? in
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let rate = file.fileFormat.sampleRate
            guard rate > 0, file.length > 0 else { return nil }
            let value = Double(file.length) / rate
            return value.isFinite && value > 0 ? value : nil
        }.value
        return QueueItem(source: .local(path: url.path), title: parts.title, artist: parts.artist, durationSeconds: seconds)
    }

    /// "Artist - Title.mp3" → (artist, title); anything else → ("", file name).
    public static func filenameParts(_ url: URL) -> (artist: String, title: String) {
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2, let first = parts.first, !first.trimmingCharacters(in: .whitespaces).isEmpty {
            let rest = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (first.trimmingCharacters(in: .whitespaces), rest) }
        }
        return ("", name)
    }

    /// Display name of an energy arc, for status lines ("Smart Order applied (peak then cool)").
    public static func arcName(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "steady"
        case .build: return "build"
        case .peakThenCool: return "peak then cool"
        }
    }
}
