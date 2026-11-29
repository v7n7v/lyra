import Foundation

// Overhaul ownership: E1 (wave 1). The AI DJ setup as a projection of what is stored (`settings.autopilot` +
// `settings.aiDJ`), and the migration of older settings files into it. Nothing is ever dropped: Style, Bars, Glide,
// Steady and Keep playing keep living in `settings.autopilot` (so every older code path still reads them), and
// the new choice "What to play" lives in `settings.aiDJ.source`.
// FROZEN signatures: `init(settings:)`, `applied(to:)`, `AIDJSetupMigration.migrated(_:)`.

extension AIDJSetup {
    /// Reads the setup from the stored settings.
    public init(settings: StudioSettings) {
        let a = settings.autopilot
        self.init(
            source: settings.aiDJ.source,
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
        s.aiDJ.source = source
        return s
    }
}

extension AIDJMixingSetup {
    /// The blend lengths the setup panel offers (beats).
    public static let blendChoices: [Double] = [8, 16, 32, 64]

    /// The panel choice closest to a stored length. The stored value itself is never rewritten.
    public static func nearestBlendChoice(to beats: Double) -> Double {
        guard beats.isFinite else { return 32 }
        return blendChoices.min { abs($0 - beats) < abs($1 - beats) } ?? 32
    }
}

/// Settings migration for the merge (old "Keep playing" and Autopilot options into the AI DJ setup).
public enum AIDJSetupMigration {
    /// 0 = a file written before the merge. 1 = the merged AI DJ: "What to play" and "When the queue ends".
    public static let currentVersion = 1

    /// Returns `settings` migrated to the AI DJ setup storage.
    ///
    /// Version 0 to 1: the AUTO key's Style, Bars, Glide and Steady and the old "Keep playing when the queue ends"
    /// switch are already stored in `settings.autopilot` under the same keys, so they carry over as they are
    /// (a stored `false` is "stop", `true` or a missing key is "keep going"); "What to play" starts as My queue,
    /// which is what AUTO always did. The migration stamps the version and drops nothing. A file written by a
    /// newer build (a higher version) is returned unchanged.
    public static func migrated(_ settings: StudioSettings) -> StudioSettings {
        guard settings.aiDJ.setupVersion < currentVersion else { return settings }
        var s = settings
        s.aiDJ.setupVersion = currentVersion
        return s
    }
}
