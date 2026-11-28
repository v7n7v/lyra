import Foundation

// Overhaul ownership: E2 (wave 1). Scaffold placeholder for the one searchable index (crate plan §5).
// FROZEN: `TrackIndex()`, `upsert(_:)`, `remove(ids:)`, `records`, `count`, `record(id:)`,
// `search(_:reference:)`. E2 adds the fuzzy title/artist match, filters, best-fit sort and the 10 ms / 10,000
// songs budget (pure value type, no I/O).

public struct TrackIndex: Sendable, Equatable {
    private var byID: [String: TrackRecord] = [:]
    private var order: [String] = []

    public init(records: [TrackRecord] = []) {
        upsert(records)
    }

    public var count: Int { order.count }

    /// Every record in insertion order.
    public var records: [TrackRecord] { order.compactMap { byID[$0] } }

    public func record(id: String) -> TrackRecord? { byID[id] }

    /// Inserts or replaces records (by `id`).
    public mutating func upsert(_ records: [TrackRecord]) {
        for record in records {
            if byID[record.id] == nil { order.append(record.id) }
            byID[record.id] = record
        }
    }

    public mutating func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for id in ids { byID[id] = nil }
        order.removeAll { ids.contains($0) }
    }

    /// Searches the index. `reference` is the playing song (for fit lights and the best-fit sort).
    /// Placeholder: case-insensitive substring match on title and artist, no filters, insertion order.
    public func search(_ query: TrackSearchQuery, reference: MixFitTrack? = nil) -> [TrackSearchResult] {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [TrackSearchResult] = []
        for record in records {
            if !text.isEmpty,
               !record.title.localizedCaseInsensitiveContains(text),
               !record.artist.localizedCaseInsensitiveContains(text) { continue }
            let fit = reference.map { MixFit.evaluate(MixFitTrack(bpm: record.bpm, key: record.key, energy: record.energy), against: $0) }
            results.append(TrackSearchResult(record: record, matchScore: 1, fit: fit))
            if query.limit > 0, results.count >= query.limit { break }
        }
        return results
    }
}
