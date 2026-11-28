import Foundation
import Combine

// Overhaul ownership: E2 (wave 1). The crates (playlists) store (crate plan §5 "Crates"): track references, never
// copies, as JSON in Application Support/Lyra/crates.json, written atomically, read tolerantly, capped.
// FROZEN: `CrateStore(storageURL:)`, the `CrateStoring` conformance and `@Published crates`.
// FROZEN meaning: `storageURL == nil` (the default) is memory-only forever. It never falls back to
// Application Support/Lyra/crates.json: the frozen OverhaulScaffoldTests call `CrateStore()` and would otherwise
// write to the user's real folder. The app passes the real URL explicitly (TrackLibraryModel); tests pass a
// temporary directory.
//
// Persistence: every change schedules one write (about 0.4 s later, so a burst of drops is one write) on a serial
// utility queue; `flush()` writes at once and waits (called when the app quits). The file is the user's work, so a
// file that cannot be read is copied to crates.json.bak before anything is written over it. Loading is
// defensive: a bad crate or a bad song is dropped, text is capped by the initializers, sources are validated
// (an absolute local path, an 11-character video ID, a service ID that passes `isValidTrackID`), and a file larger
// than `maxFileBytes` is ignored.

@MainActor
public final class CrateStore: ObservableObject, CrateStoring {
    @Published public private(set) var crates: [Crate] = []
    /// Where the crates file lives (Application Support/Lyra/crates.json in the app; a temp file in tests).
    public let storageURL: URL?

    public nonisolated static let maxCrates = 500
    public nonisolated static let currentVersion = 1
    public nonisolated static let maxFileBytes = 32 * 1024 * 1024
    /// Pause between the last change and the write.
    nonisolated static let saveDelay: Duration = .milliseconds(400)
    nonisolated private static let ioQueue = DispatchQueue(label: "app.lyra.crates.io", qos: .utility)

    private var saveTask: Task<Void, Never>?
    private var isLoading = false

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        if let storageURL { load(from: storageURL) }
    }

    /// Room for another crate (the cap keeps the file small).
    public var canCreate: Bool { crates.count < Self.maxCrates }

    public func crate(withID id: UUID) -> Crate? { crates.first { $0.id == id } }

    /// The crates that already hold this song (for the "Add to crate" menu's check marks).
    public func crates(containing source: QueueSource) -> [Crate] {
        crates.filter { crate in crate.tracks.contains { $0.source == source } }
    }

    // MARK: CrateStoring

    /// Creates an empty crate at the end. At the cap (`canCreate` is false) the crate is returned but not kept.
    @discardableResult
    public func create(name: String) -> Crate {
        let crate = Crate(name: name)
        guard canCreate else { return crate }
        crates.append(crate)
        didChange()
        return crate
    }

    public func rename(_ id: UUID, to name: String) {
        guard let i = crates.firstIndex(where: { $0.id == id }) else { return }
        let renamed = Crate(id: id, name: name, tracks: crates[i].tracks, createdAt: crates[i].createdAt)
        guard renamed != crates[i] else { return }
        crates[i] = renamed
        didChange()
    }

    public func delete(_ id: UUID) {
        guard crates.contains(where: { $0.id == id }) else { return }
        crates.removeAll { $0.id == id }
        didChange()
    }

    /// Inserts refs at `index` (nil = end), skipping songs the crate already holds (and repeats within `refs`).
    public func add(_ refs: [CrateTrackRef], to crate: UUID, at index: Int?) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        var tracks = crates[i].tracks
        var existing = Set(tracks.map(\.source))
        let room = max(0, Crate.maxTracks - tracks.count)
        var fresh: [CrateTrackRef] = []
        for ref in refs where Self.isValid(ref.source) && existing.insert(ref.source).inserted {
            if fresh.count >= room { break }
            fresh.append(ref)
        }
        guard !fresh.isEmpty else { return }
        let at = min(max(index ?? tracks.count, 0), tracks.count)
        tracks.insert(contentsOf: fresh, at: at)
        crates[i].tracks = tracks
        didChange()
    }

    public func remove(_ refIDs: Set<UUID>, from crate: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == crate }),
              crates[i].tracks.contains(where: { refIDs.contains($0.id) }) else { return }
        crates[i].tracks.removeAll { refIDs.contains($0.id) }
        didChange()
    }

    /// Removes songs by identity (the song table knows songs, not reference IDs).
    public func remove(sources: Set<QueueSource>, from crate: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == crate }),
              crates[i].tracks.contains(where: { sources.contains($0.source) }) else { return }
        crates[i].tracks.removeAll { sources.contains($0.source) }
        didChange()
    }

    /// Reorders with SwiftUI `onMove` semantics: `toOffset` is an index in the list before the move.
    public func move(in crate: UUID, fromOffsets: IndexSet, toOffset: Int) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        var tracks = crates[i].tracks
        let valid = fromOffsets.filter { $0 >= 0 && $0 < tracks.count }.sorted()
        guard !valid.isEmpty else { return }
        let destination = min(max(toOffset, 0), tracks.count)
        let moving = valid.map { tracks[$0] }
        let before = valid.filter { $0 < destination }.count
        for index in valid.reversed() { tracks.remove(at: index) }
        let target = min(max(destination - before, 0), tracks.count)
        tracks.insert(contentsOf: moving, at: target)
        guard tracks != crates[i].tracks else { return }
        crates[i].tracks = tracks
        didChange()
    }

    // MARK: Persistence

    /// Writes any pending change now and waits for it (the app is quitting). A no-op without a storage URL.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard let storageURL, !isLoading else { return }
        let data = Self.encode(crates)
        Self.ioQueue.sync { Self.write(data, to: storageURL) }
    }

    private func didChange() {
        guard storageURL != nil, !isLoading else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled, let self else { return }
            self.writeSnapshot()
        }
    }

    private func writeSnapshot() {
        saveTask = nil
        guard let storageURL else { return }
        let data = Self.encode(crates)
        Self.ioQueue.async { Self.write(data, to: storageURL) }
    }

    nonisolated private static func write(_ data: Data?, to url: URL) {
        guard let data else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            // Crates are a convenience layer over the songs: a failed write is retried by the next change.
        }
    }

    // MARK: File format

    private struct File: Codable {
        var version: Int
        var crates: [Crate]
    }

    nonisolated static func encode(_ crates: [Crate]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(File(version: currentVersion, crates: crates))
    }

    private func load(from url: URL) {
        isLoading = true
        defer { isLoading = false }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size <= Self.maxFileBytes, let data = try? Data(contentsOf: url) else { return }
        guard let decoded = Self.decodeTolerantly(data) else {
            // Unreadable: keep a copy so the next write cannot destroy what the user made.
            let backup = url.appendingPathExtension("bak")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: url, to: backup)
            return
        }
        crates = decoded
    }

    /// Crates from a file's data: bad crates and bad songs are dropped, everything is capped and re-validated
    /// (the stored text is untrusted: the file can be edited by hand). Nil when the data is not a crates file.
    nonisolated static func decodeTolerantly(_ data: Data) -> [Crate]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(LossyFile.self, from: data) else { return nil }
        var seen = Set<UUID>()
        var out: [Crate] = []
        for lossy in file.crates {
            guard let stored = lossy.value, out.count < maxCrates, seen.insert(stored.id).inserted else { continue }
            var tracks: [CrateTrackRef] = []
            var sources = Set<QueueSource>()
            for ref in stored.tracks.compactMap(\.value) {
                guard isValid(ref.source), sources.insert(ref.source).inserted else { continue }
                tracks.append(CrateTrackRef(id: ref.id, source: ref.source, title: ref.title, artist: ref.artist,
                                            durationSeconds: ref.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                                            artworkURL: ref.artworkURL))
            }
            out.append(Crate(id: stored.id, name: stored.name, tracks: tracks, createdAt: stored.createdAt))
        }
        return out
    }

    private struct LossyFile: Decodable {
        var crates: [Lossy<StoredCrate>]
    }

    /// A crate as stored: only the id has to be there; a missing name or date gets a default, a bad song is skipped.
    private struct StoredCrate: Decodable {
        var id: UUID
        var name: String
        var createdAt: Date
        var tracks: [Lossy<CrateTrackRef>]

        private enum CodingKeys: String, CodingKey { case id, name, createdAt, tracks }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
            tracks = (try? c.decode([Lossy<CrateTrackRef>].self, forKey: .tracks)) ?? []
        }
    }

    /// Decodes an element or yields nil, so one bad entry does not lose the rest.
    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// A song reference worth keeping: an absolute local path, a real video ID or a valid service ID.
    public nonisolated static func isValid(_ source: QueueSource) -> Bool {
        switch source {
        case .local(let path):
            return path.hasPrefix("/") && !path.contains("\0") && path.count <= 4096
        case .youtube(let videoID):
            return StreamingService.youtubeMusic.isValidTrackID(videoID)
        case .stream(let service, let trackID):
            return service != .youtubeMusic && service.isValidTrackID(trackID)
        }
    }
}
