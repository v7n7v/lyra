import Foundation

// Phase D shared contract (orchestrator scaffold). Owner of the implementation: S2. Consumer: S3.

extension QueueImportParser {
    /// Validates a "queueItems" payload from a non-YouTube service's Library page (see ServicePageScripts):
    /// IDs checked with `service.isValidTrackID`, text cleaned, durations bounded, artwork limited to the
    /// service's artwork hosts, de-duplicated, at most `maxItems`. YouTube keeps `youtubeItems`.
    public static func streamItems(service: StreamingService, from raw: [Any]) -> [QueueItem] {
        []   // S2
    }
}
