import Foundation

/// A deck gets another song, and a report on the song before is already on its way. It arrives after the change and must not
/// pass for the new song's: its place, its length, whether it plays. The new song's page takes longer to say anything.
public struct LateReport: Sendable {
    private let songBefore: String?
    private let changedAt: Double

    /// - songBefore: the ID of the last report before the change.
    public init(after songBefore: String?, now: Double) {
        self.songBefore = songBefore
        changedAt = now
    }

    /// True when the report that arrives now is still about the song before.
    public func matches(_ reportID: String?, now: Double) -> Bool {
        let age = now - changedAt
        if age < 0.3 { return true }   // the same song may have been loaded again, so the ID alone doesn't tell
        guard let reportID, !reportID.isEmpty else { return false }
        return age < 1 && reportID == songBefore
    }
}
