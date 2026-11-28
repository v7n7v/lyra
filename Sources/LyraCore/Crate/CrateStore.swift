import Foundation
import Combine

// Overhaul ownership: E2 (wave 1). Scaffold placeholder for the crates (playlists) store (crate plan §5 "Crates").
// FROZEN: `CrateStore(storageURL:)`, the `CrateStoring` conformance and `@Published crates`. E2 adds JSON
// persistence (atomic writes, tolerant decoding, caps). The placeholder keeps everything in memory and never
// touches the disk.
// FROZEN meaning: `storageURL == nil` (the default) is memory-only forever. It must never fall back to
// Application Support/Lyra/crates.json: the frozen OverhaulScaffoldTests call `CrateStore()` and would otherwise
// write to the user's real folder. The app passes the real URL explicitly (TrackLibraryModel).

@MainActor
public final class CrateStore: ObservableObject, CrateStoring {
    @Published public private(set) var crates: [Crate] = []
    /// Where the crates file lives (Application Support/Lyra/crates.json in the app; a temp file in tests).
    public let storageURL: URL?

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL
    }

    @discardableResult
    public func create(name: String) -> Crate {
        let crate = Crate(name: name)
        crates.append(crate)
        return crate
    }

    public func rename(_ id: UUID, to name: String) {
        guard let i = crates.firstIndex(where: { $0.id == id }) else { return }
        crates[i] = Crate(id: id, name: name, tracks: crates[i].tracks, createdAt: crates[i].createdAt)
    }

    public func delete(_ id: UUID) {
        crates.removeAll { $0.id == id }
    }

    public func add(_ refs: [CrateTrackRef], to crate: UUID, at index: Int?) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        var tracks = crates[i].tracks
        let existing = Set(tracks.map(\.source))
        let fresh = refs.filter { !existing.contains($0.source) }
        let at = min(max(index ?? tracks.count, 0), tracks.count)
        tracks.insert(contentsOf: fresh, at: at)
        crates[i].tracks = Array(tracks.prefix(Crate.maxTracks))
    }

    public func remove(_ refIDs: Set<UUID>, from crate: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        crates[i].tracks.removeAll { refIDs.contains($0.id) }
    }

    public func move(in crate: UUID, fromOffsets: IndexSet, toOffset: Int) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        var tracks = crates[i].tracks
        let moving = fromOffsets.filter { $0 < tracks.count }.map { tracks[$0] }
        let before = fromOffsets.filter { $0 < toOffset }.count
        for index in fromOffsets.sorted(by: >) where index < tracks.count { tracks.remove(at: index) }
        let target = min(max(toOffset - before, 0), tracks.count)
        tracks.insert(contentsOf: moving, at: target)
        crates[i].tracks = tracks
    }
}
