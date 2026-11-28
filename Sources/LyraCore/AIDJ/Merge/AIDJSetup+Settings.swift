import Foundation

// Overhaul ownership: E1 (wave 1). Scaffold placeholder: the AI DJ setup as a projection of what is stored today
// (`settings.autopilot` + `settings.aiDJ`), so nothing is lost. E1 owns the real migration (e.g. storing the
// source and "When the queue ends" while still reading the old "Keep playing" key).
// FROZEN signatures: `init(settings:)`, `applied(to:)`, `AIDJSetupMigration.migrated(_:)`.

extension AIDJSetup {
    /// Reads the setup from the stored settings.
    public init(settings: StudioSettings) {
        let a = settings.autopilot
        self.init(
            source: .yourQueue,
            request: settings.aiDJ.lastRequest,
            mixing: AIDJMixingSetup(style: a.style, blendBeats: a.preferredLengthBeats, tempoMode: a.tempoMode, arc: a.arc),
            whenQueueEnds: a.continueWhenQueueEnds ? .keepGoing : .stop
        )
    }

    /// Writes the setup back into `settings` (only the fields it owns change).
    public func applied(to settings: StudioSettings) -> StudioSettings {
        var s = settings
        s.autopilot.style = mixing.style
        s.autopilot.preferredLengthBeats = mixing.blendBeats
        s.autopilot.tempoMode = mixing.tempoMode
        s.autopilot.arc = mixing.arc
        s.autopilot.continueWhenQueueEnds = whenQueueEnds == .keepGoing
        s.aiDJ.lastRequest = request
        return s
    }
}

/// Settings migration for the merge (old "Keep playing" and Autopilot options into the AI DJ setup).
public enum AIDJSetupMigration {
    /// Version the migrated settings carry once E1 stores one (0 = not migrated yet).
    public static let currentVersion = 0

    /// Returns `settings` migrated to the AI DJ setup storage. Placeholder: unchanged (the projection above
    /// already reads the old keys). Must never drop a stored value.
    public static func migrated(_ settings: StudioSettings) -> StudioSettings { settings }
}
