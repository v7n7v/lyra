import Foundation

// Overhaul ownership: E2 (wave 1). The one searchable index (crate plan §3 Search, §5 Track index): local files,
// history, crates and streaming songs in one in-memory value type (no I/O). FROZEN: `TrackIndex()`, `upsert(_:)`,
// `remove(ids:)`, `records`, `count`, `record(id:)`, `search(_:reference:)`.
//
// Search: fuzzy title / artist match (`TrackSearchText`), the filter chips, and the sorts, including "best fit"
// (`MixFit`, the AI DJ ranker's terms). Built for 10,000 songs in under 10 ms: a character mask rejects non-matches
// before any word is compared, fits are only worked out for the songs that need them, numeric sorts run on packed
// integers, and results are built only for the rows that are returned.

public struct TrackIndex: Sendable, Equatable {
    private var store: [TrackRecord] = []
    private var keys: [TrackSearchKey] = []
    private var masks: [UInt64] = []
    private var translitMasks: [UInt64] = []
    /// Folded genre words per song (for the genre chip).
    private var genreKeys: [[String]] = []
    private var sortTitles: [String] = []
    private var sortArtists: [String] = []
    private var slotByID: [String: Int] = [:]

    public init(records: [TrackRecord] = []) {
        upsert(records)
    }

    public var count: Int { store.count }

    /// Every record in insertion order.
    public var records: [TrackRecord] { store }

    public func record(id: String) -> TrackRecord? {
        slotByID[id].map { store[$0] }
    }

    public func contains(id: String) -> Bool { slotByID[id] != nil }

    /// Inserts or replaces records (by `id`). A replaced record keeps its place.
    public mutating func upsert(_ records: [TrackRecord]) {
        for record in records {
            let built = TrackSearchText.key(title: record.title, artist: record.artist)
            let genres = record.genreTags.map(TrackSearchText.sortKey)
            let title = TrackSearchText.sortKey(record.title), artist = TrackSearchText.sortKey(record.artist)
            if let slot = slotByID[record.id] {
                store[slot] = record
                keys[slot] = built.key
                masks[slot] = built.mask
                translitMasks[slot] = built.translitMask
                genreKeys[slot] = genres
                sortTitles[slot] = title
                sortArtists[slot] = artist
            } else {
                slotByID[record.id] = store.count
                store.append(record)
                keys.append(built.key)
                masks.append(built.mask)
                translitMasks.append(built.translitMask)
                genreKeys.append(genres)
                sortTitles.append(title)
                sortArtists.append(artist)
            }
        }
    }

    public mutating func remove(ids: Set<String>) {
        guard !ids.isEmpty, ids.contains(where: { slotByID[$0] != nil }) else { return }
        var keep: [Int] = []
        keep.reserveCapacity(store.count)
        for (slot, record) in store.enumerated() where !ids.contains(record.id) { keep.append(slot) }
        store = keep.map { store[$0] }
        keys = keep.map { keys[$0] }
        masks = keep.map { masks[$0] }
        translitMasks = keep.map { translitMasks[$0] }
        genreKeys = keep.map { genreKeys[$0] }
        sortTitles = keep.map { sortTitles[$0] }
        sortArtists = keep.map { sortArtists[$0] }
        slotByID = Dictionary(uniqueKeysWithValues: store.enumerated().map { ($1.id, $0) })
    }

    // MARK: Facts for the chips and the sidebar

    /// How many songs each origin has (the sidebar counts).
    public func countsByOrigin() -> [TrackOrigin: Int] {
        var counts: [TrackOrigin: Int] = [:]
        for record in store { counts[record.origin, default: 0] += 1 }
        return counts
    }

    /// The most common genre words (most songs first, ties by name), for the genre chip's menu.
    public func topGenres(limit: Int = 12) -> [String] {
        var counts: [String: (name: String, count: Int)] = [:]
        for (slot, record) in store.enumerated() {
            for (i, tag) in record.genreTags.enumerated() where !tag.isEmpty {
                let folded = genreKeys[slot][i]
                counts[folded, default: (tag, 0)].count += 1
            }
        }
        return counts.values
            .sorted { ($1.count, $0.name.lowercased()) < ($0.count, $1.name.lowercased()) }
            .prefix(max(0, limit)).map(\.name)
    }

    // MARK: Search

    /// Searches the index. `reference` is the playing song (for fit lights, the "fits" chip and the best-fit sort).
    public func search(_ query: TrackSearchQuery, reference: MixFitTrack? = nil) -> [TrackSearchResult] {
        search(query, reference: reference, within: nil)
    }

    /// The same search over an ordered subset (a crate, Up next, a folder): `ids` order is the "position" sort,
    /// unknown IDs are skipped.
    public func search(_ query: TrackSearchQuery, reference: MixFitTrack?, within ids: [String]?) -> [TrackSearchResult] {
        let candidates: [Int]
        if let ids {
            var seen = Set<Int>()
            candidates = ids.compactMap { slotByID[$0] }.filter { seen.insert($0).inserted }
        } else {
            candidates = Array(0..<store.count)
        }

        var matcher = TrackQueryPlan(text: query.text).map { TrackMatcher(plan: $0) }
        let filters = query.filters
        let needle = filters.genre.map { TrackSearchText.sortKey($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let reference = reference.flatMap { $0.bpm == nil && $0.key == nil && $0.energy == nil ? nil : $0 }
        let fitsFilter = filters.fitsDeck != nil && reference != nil

        struct Hit {
            var slot: Int32
            var position: Int32
            var match: Double
            var fit: Double
        }
        var hits: [Hit] = []
        hits.reserveCapacity(min(candidates.count, 4096))
        let needsFitScore = query.sort.key == .bestFit && reference != nil

        for (position, slot) in candidates.enumerated() {
            var match = 1.0
            if matcher != nil {
                guard let m = matcher!.score(key: keys[slot], mask: masks[slot], translitMask: translitMasks[slot]) else { continue }
                match = m
            }
            if !filters.isEmpty || needsFitScore {
                let record = store[slot]
                if !filters.origins.isEmpty, !filters.origins.contains(record.origin) { continue }
                if let range = filters.bpmRange {
                    guard let bpm = record.bpm, range.contains(bpm) else { continue }
                }
                if let range = filters.energyRange {
                    guard let energy = record.energy, range.contains(energy) else { continue }
                }
                if let needle, !genreKeys[slot].contains(where: { $0.contains(needle) }) { continue }
                if fitsFilter || needsFitScore, let reference {
                    let fit = MixFit.evaluate(MixFitTrack(bpm: record.bpm, key: record.key, energy: record.energy), against: reference)
                    if fitsFilter, !MixFit.fits(fit) { continue }
                    hits.append(Hit(slot: Int32(slot), position: Int32(position), match: match, fit: fit.score))
                    continue
                }
            }
            hits.append(Hit(slot: Int32(slot), position: Int32(position), match: match, fit: 0))
        }

        let order = sortedOrder(hits.count, sort: query.sort, hasReference: reference != nil, hasText: matcher != nil) { i, key in
            let hit = hits[i]
            let record = store[Int(hit.slot)]
            switch key {
            case .bestFit: return Self.bestFitValue(match: hit.match, fit: hit.fit, hasText: matcher != nil, hasFit: needsFitScore)
            case .position: return Double(hit.position)
            case .bpm: return record.bpm
            case .key: return record.key.map { Double($0.camelotNumber * 2 + ($0.isMinor ? 0 : 1)) }
            case .time: return record.durationSeconds
            case .energy: return record.energy
            case .source: return Double(Self.originRank(record.origin))
            case .title, .artist: return nil
            }
        } stringOrder: { a, b, key in
            let sa = Int(hits[a].slot), sb = Int(hits[b].slot)
            let (xa, xb) = key == .title ? (sortTitles[sa], sortTitles[sb]) : (sortArtists[sa], sortArtists[sb])
            if xa != xb { return xa < xb ? -1 : 1 }
            let (ya, yb) = key == .title ? (sortArtists[sa], sortArtists[sb]) : (sortTitles[sa], sortTitles[sb])
            if ya != yb { return ya < yb ? -1 : 1 }
            return 0
        }

        let take = query.limit > 0 ? min(query.limit, order.count) : order.count
        var results: [TrackSearchResult] = []
        results.reserveCapacity(take)
        for i in order.prefix(take) {
            let hit = hits[i]
            let record = store[Int(hit.slot)]
            let fit = reference.map {
                MixFit.evaluate(MixFitTrack(bpm: record.bpm, key: record.key, energy: record.energy), against: $0)
            }
            results.append(TrackSearchResult(record: record, matchScore: hit.match, fit: fit))
        }
        return results
    }

    // MARK: Sorting

    /// With text the match quality leads; the fit breaks the closeness between equally good matches.
    private static func bestFitValue(match: Double, fit: Double, hasText: Bool, hasFit: Bool) -> Double {
        switch (hasText, hasFit) {
        case (true, true): return 0.65 * match + 0.35 * fit
        case (false, true): return fit
        default: return match
        }
    }

    private static func originRank(_ origin: TrackOrigin) -> Int {
        switch origin {
        case .library: return 0
        case .history: return 1
        case .youTubeMusic: return 2
        case .spotify: return 3
        case .appleMusic: return 4
        }
    }

    /// Hit indices in the order of `sort`. Songs with no value for the column always come last; ties keep their
    /// original position. Numeric columns sort packed 64-bit keys (value in the top 40 bits, position below).
    private func sortedOrder(_ count: Int, sort: TrackSort, hasReference: Bool, hasText: Bool,
                             value: (Int, TrackSortKey) -> Double?,
                             stringOrder: (Int, Int, TrackSortKey) -> Int) -> [Int] {
        guard count > 1 else { return Array(0..<count) }
        var key = sort.key
        var ascending = sort.ascending
        if key == .bestFit, !hasReference, !hasText { key = .position; ascending = true }

        if key == .title || key == .artist {
            let order = Array(0..<count).sorted { a, b in
                let c = stringOrder(a, b, key)
                if c != 0 { return ascending ? c < 0 : c > 0 }
                return a < b
            }
            return order
        }

        // bestFit is "best first" when ascending; every other column reads low to high when ascending.
        let wantsHighFirst = key == .bestFit ? ascending : !ascending
        var values = [Double?](repeating: nil, count: count)
        var lo = Double.infinity, hi = -Double.infinity
        for i in 0..<count {
            let v = value(i, key)
            values[i] = v
            if let v, v.isFinite { lo = min(lo, v); hi = max(hi, v) }
        }
        let span = hi > lo ? hi - lo : 1
        let quantum = Double((1 << 40) - 2)
        let missing = UInt64((1 << 40) - 1)
        var packed = [UInt64](repeating: 0, count: count)
        for i in 0..<count {
            var q = missing
            if let v = values[i], v.isFinite {
                var norm = (v - lo) / span
                if wantsHighFirst { norm = 1 - norm }
                q = UInt64(norm * quantum)
            }
            packed[i] = (q << 24) | UInt64(min(i, 0xFF_FFFF))
        }
        packed.sort()
        return packed.map { Int($0 & 0xFF_FFFF) }
    }
}

// MARK: - Chip helpers

extension TrackFilters {
    /// The default BPM chip: ±`tolerance` (4 % unless said otherwise) around the playing tempo. Nil without a tempo.
    public static func tempoWindow(around bpm: Double?, tolerance: Double = 0.04) -> ClosedRange<Double>? {
        guard let bpm, bpm.isFinite, bpm > 0, tolerance.isFinite, tolerance >= 0 else { return nil }
        return (bpm * (1 - tolerance))...(bpm * (1 + tolerance))
    }
}
