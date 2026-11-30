import Foundation
import LyraCore

// Overhaul ownership: P1 cue-preview (parked follow-up after wave 3). Frozen in waves 1–3: nobody edits this file.
// FROZEN (consumed by U6's song table in wave 2): `canPreviewCrateTracks`, `previewCrateTrack(_:)`,
// `stopCratePreview()`.
// Space in the song table is a headphone preview: it plays a song that is not on a deck to the cue output only.
// Nothing in the engine can do that today (it needs a third player routed to the cue bus in DualDeckAudioEngine /
// LocalDeckPlayer, and a hidden player for streams), so the feature is parked as its own package (see
// docs/plans/overhaul-ownership.md §3 "Parked"). Scaffold placeholder: preview is unavailable, so U6 binds Space to
// these calls behind `canPreviewCrateTracks` and the key stays inert and unadvertised until P1 fills them in.

extension StudioViewModel {
    /// True only when a cue (headphone) output is set up and the engine can preview a crate song on it.
    /// Placeholder: always false.
    public var canPreviewCrateTracks: Bool { false }

    /// Starts previewing `track` on the cue output, replacing any running preview. Never touches the decks or the
    /// master output. Placeholder: nothing.
    public func previewCrateTrack(_ track: CrateTrackDrag) {}

    /// Stops the running preview, if any. Placeholder: nothing.
    public func stopCratePreview() {}
}
