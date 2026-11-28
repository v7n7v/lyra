import Foundation
import LyraCore

// Overhaul ownership: E2 (wave 1). YouTube Music results in the one crate search (crate plan §3 Search), through
// the app's one hidden resolver page (`YouTubeMusicResolver`, also E2's in wave 1): no second web view. Debounced by
// the caller (U5), results appended as they arrive with a YT tag; the rows are untrusted page data, so
// `StreamingCrateSearch` validates IDs, caps text and the count.
// FROZEN: `YouTubeMusicCrateSearch()` and its `StreamingSearchResolving` conformance. `init(resolver:)` is the
// route to the app's resolver (`StudioViewModel` finds it in the AI DJ session's dependencies, section 2.7).

struct YouTubeMusicCrateSearch: StreamingSearchResolving {
    private let resolver: YouTubeMusicResolver?

    /// Frozen no-argument initializer: no resolver, no results.
    init() { resolver = nil }

    init(resolver: YouTubeMusicResolver) { self.resolver = resolver }

    var origin: TrackOrigin { .youTubeMusic }

    /// The songs for `text`. Throws `StreamingSearchUnavailable` when the page could not answer, so the caller
    /// can say "YouTube Music results unavailable" instead of showing an empty list.
    func search(_ text: String, limit: Int) async throws -> [TrackRecord] {
        guard let resolver else { return [] }
        guard let rows = try await resolver.crateSearchRows(for: text) else { throw StreamingSearchUnavailable() }
        return StreamingCrateSearch.records(from: rows, origin: origin, limit: limit)
    }
}
