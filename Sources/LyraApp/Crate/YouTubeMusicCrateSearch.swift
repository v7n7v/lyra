import Foundation
import LyraCore

// Overhaul ownership: E2 (wave 1). YouTube Music results in the one crate search (crate plan §3 Search), through
// the existing hidden resolver page (`YouTubeMusicResolver`, also E2's in wave 1). Debounced by the caller,
// results appended as they arrive with a YT tag; untrusted page data (validate IDs, cap text).
// FROZEN: `YouTubeMusicCrateSearch()` and its `StreamingSearchResolving` conformance.
// Scaffold placeholder: no results.

struct YouTubeMusicCrateSearch: StreamingSearchResolving {
    var origin: TrackOrigin { .youTubeMusic }

    func search(_ text: String, limit: Int) async throws -> [TrackRecord] { [] }
}
