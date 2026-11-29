import Foundation

// Overhaul ownership: E2 (wave 1). Streaming songs in the one crate search (crate plan §3 Search, §10 Risks). The
// app's resolvers (YouTube Music through the hidden resolver page) return rows read from a web page, so everything
// here treats them as untrusted: IDs are validated against the origin, text is capped by `TrackRecord`, artwork has
// to be https, the count is capped, repeats are dropped, and a failure or a timeout is "unavailable", never an
// error the caller must handle. Pure and testable: tests inject fake resolvers.

/// What the search field's streaming half is doing (U5 shows "YouTube Music results unavailable").
public enum StreamingSearchStatus: Sendable, Equatable {
    case idle
    case searching
    /// Finished with this many songs.
    case ready(count: Int)
    /// The service could not answer (blocked page, no window, timeout): library and history results still show.
    case unavailable
}

public struct StreamingSearchOutcome: Sendable, Equatable {
    public var records: [TrackRecord]
    /// At least one resolver failed or timed out.
    public var unavailable: Bool

    public init(records: [TrackRecord] = [], unavailable: Bool = false) {
        self.records = records
        self.unavailable = unavailable
    }
}

/// A resolver could not answer (the page is blocked, no window is open, ...).
public struct StreamingSearchUnavailable: Error, Equatable, Sendable {
    public init() {}
}

public enum StreamingCrateSearch {
    /// At most this many streaming songs per search.
    public static let maxResults = 30
    /// Queries are capped (the page URL carries them).
    public static let maxQueryLength = 120
    /// A search needs at least this many characters (one letter would load a whole page for nothing).
    public static let minimumQueryLength = 2
    /// Longest a search may take before it counts as unavailable.
    public static let defaultTimeout: Duration = .seconds(25)

    /// The text actually searched: control characters and runs of spaces gone, capped. Empty when too short.
    public static func cleanQuery(_ text: String) -> String {
        let cleaned = ResolverText.cleanField(text, max: maxQueryLength)
        return cleaned.count >= minimumQueryLength ? cleaned : ""
    }

    /// Songs from the rows a search page produced: the Songs shelf first, then the top result, then videos
    /// (the resolver's order); invalid IDs, empty titles and repeats dropped; at most `limit`.
    public static func records(from rows: [SearchRow], origin: TrackOrigin = .youTubeMusic, limit: Int) -> [TrackRecord] {
        func rank(_ shelf: SearchRow.Shelf) -> Int? {
            switch shelf {
            case .songs: return 0
            case .topResult: return 1
            case .videos: return 2
            case .other: return nil
            }
        }
        let cap = min(max(0, limit), maxResults)
        var ordered: [(rank: Int, index: Int, row: SearchRow)] = []
        for (index, row) in rows.enumerated() {
            guard let r = rank(row.shelf) else { continue }
            ordered.append((r, index, row))
        }
        ordered.sort { ($0.rank, $0.index) < ($1.rank, $1.index) }
        var seen = Set<String>()
        var out: [TrackRecord] = []
        for entry in ordered {
            guard out.count < cap else { break }
            let row = entry.row
            guard SearchRow.isValidVideoID(row.videoID), seen.insert(row.videoID).inserted else { continue }
            let title = ResolverText.cleanField(row.title, max: TrackRecord.maxTextLength)
            guard !title.isEmpty else { continue }
            out.append(TrackRecord(source: .youtube(videoID: row.videoID), origin: origin, title: title,
                                   artist: ResolverText.cleanField(row.artist, max: TrackRecord.maxTextLength),
                                   durationSeconds: row.durationSeconds,
                                   artworkURL: "https://i.ytimg.com/vi/\(row.videoID)/hqdefault.jpg"))
        }
        return out
    }

    /// Whatever a resolver returned, made safe: the source has to be a valid one for the resolver's origin, artwork
    /// has to be https, no analysis facts are taken from the page, repeats go, and the count is capped.
    public static func sanitize(_ records: [TrackRecord], origin: TrackOrigin, limit: Int) -> [TrackRecord] {
        let cap = min(max(0, limit), maxResults)
        var seen = Set<String>()
        var out: [TrackRecord] = []
        for record in records {
            guard out.count < cap, isValid(record.source, for: origin), seen.insert(record.id).inserted else { continue }
            let title = ResolverText.cleanField(record.title, max: TrackRecord.maxTextLength)
            guard !title.isEmpty else { continue }
            out.append(TrackRecord(source: record.source, origin: origin, title: title,
                                   artist: ResolverText.cleanField(record.artist, max: TrackRecord.maxTextLength),
                                   durationSeconds: record.durationSeconds,
                                   genreTags: record.genreTags.map { ResolverText.cleanField($0, max: 60) }.filter { !$0.isEmpty },
                                   artworkURL: TrackRecordBuilder.safeArtwork(record.artworkURL)))
        }
        return out
    }

    private static func isValid(_ source: QueueSource, for origin: TrackOrigin) -> Bool {
        guard CrateStore.isValid(source) else { return false }
        switch (origin, source) {
        case (.youTubeMusic, .youtube): return true
        case (.spotify, .stream(.spotify, _)): return true
        case (.appleMusic, .stream(.appleMusic, _)): return true
        default: return false
        }
    }

    /// Runs the resolvers side by side and merges what they return (resolver order, then rank). A resolver that
    /// throws or takes longer than `timeout` makes the outcome `unavailable`; the others' songs still come back.
    /// Cancellation returns what is there without marking anything unavailable.
    public static func run(_ resolvers: [any StreamingSearchResolving], text: String, limit: Int = maxResults,
                           timeout: Duration = defaultTimeout) async -> StreamingSearchOutcome {
        let query = cleanQuery(text)
        guard !query.isEmpty, !resolvers.isEmpty, limit > 0 else { return StreamingSearchOutcome() }

        enum Leg: Sendable { case songs(Int, [TrackRecord]); case failed }
        let results: [Leg] = await withTaskGroup(of: Leg.self) { group in
            for (index, resolver) in resolvers.enumerated() {
                group.addTask {
                    // The resolver races a timer: whichever finishes first wins, the loser is cancelled.
                    await withTaskGroup(of: Leg?.self) { race in
                        race.addTask {
                            do {
                                let found = try await resolver.search(query, limit: limit)
                                return .songs(index, sanitize(found, origin: resolver.origin, limit: limit))
                            } catch is CancellationError {
                                return nil
                            } catch {
                                return .failed
                            }
                        }
                        race.addTask {
                            try? await Task.sleep(for: timeout)
                            return Task.isCancelled ? nil : .failed
                        }
                        for await first in race {
                            if let first { race.cancelAll(); return first }
                            if Task.isCancelled { race.cancelAll(); return .failed }
                        }
                        return .failed
                    }
                }
            }
            var collected: [Leg] = []
            for await result in group { collected.append(result) }
            return collected
        }

        if Task.isCancelled { return StreamingSearchOutcome() }
        var records: [TrackRecord] = []
        var unavailable = false
        var seen = Set<String>()
        let ordered = results.compactMap { result -> (Int, [TrackRecord])? in
            if case .songs(let i, let r) = result { return (i, r) }
            unavailable = true
            return nil
        }.sorted { $0.0 < $1.0 }
        for (_, found) in ordered {
            for record in found where seen.insert(record.id).inserted && records.count < min(limit, maxResults) {
                records.append(record)
            }
        }
        return StreamingSearchOutcome(records: records, unavailable: unavailable)
    }
}
