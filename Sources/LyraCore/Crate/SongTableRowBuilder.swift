import Foundation

// Overhaul ownership: U6 (wave 2). The song table's row formatting (crate plan §3 table): every string the table
// draws is made here, once per row, never while scrolling.
// FROZEN signature: `SongTableRow.make(result:position:loadedOn:isPlayed:)`.
//
// Formats (one place, so the table, Lite and the tests agree):
//   BPM       "128.0" ("–" when unknown)
//   delta     "0.0%", "+1.6%", "−0.8%" against the playing deck; "÷2 +0.4%" when half / double time fits better;
//             "" when nothing plays or a tempo is unknown
//   key       Camelot ("8A"), "–" when unknown
//   time      "5:12", "1:02:30" past an hour, "–" when unknown
//   energy    0…5 lit segments (a known energy always lights at least one)

public enum SongTableFormat {
    /// The tempo as the table shows it.
    public static func bpmText(_ bpm: Double?) -> String {
        guard let bpm, bpm.isFinite, bpm > 0 else { return "–" }
        return String(format: "%.1f", bpm)
    }

    /// The difference from the playing deck. Differences below 0.05 % read "0.0%" (never "-0.0%").
    public static func deltaText(_ fit: MixFitResult?) -> String {
        guard let fit, let difference = fit.bpmDifference, difference.isFinite else { return "" }
        let percent = difference * 100
        let magnitude = abs(percent)
        let number: String
        if magnitude < 0.05 {
            number = "0.0%"
        } else {
            number = (percent < 0 ? "−" : "+") + String(format: "%.1f%%", magnitude)
        }
        return fit.usesHalving ? "÷2 \(number)" : number
    }

    /// Minutes and seconds, with hours past an hour.
    public static func timeText(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "–" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Lit segments of the energy bar: 0 when unknown, else 1…5.
    public static func energySegments(_ energy: Double?) -> Int {
        guard let energy, energy.isFinite else { return 0 }
        return min(5, max(1, Int((min(max(energy, 0), 1) * 5).rounded())))
    }

    /// When a song was last played, in words ("just now", "12 min ago", "yesterday", "3 d ago", "2 mo ago").
    public static func playedText(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds.isFinite, seconds >= 60 else { return "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        let days = hours / 24
        if days < 2 { return "yesterday" }
        if days < 30 { return "\(days) d ago" }
        let months = days / 30
        if months < 12 { return "\(months) mo ago" }
        return "\(days / 365) y ago"
    }

    /// The Camelot key, "–" when unknown.
    public static func keyText(_ key: MusicalKey?) -> String {
        key?.camelot ?? "–"
    }
}

extension SongTableRow {
    public static func make(result: TrackSearchResult, position: Int, loadedOn: DeckID?, isPlayed: Bool) -> SongTableRow {
        let record = result.record
        return SongTableRow(result: result, position: position, loadedOn: loadedOn, isPlayed: isPlayed,
                            bpmText: SongTableFormat.bpmText(record.bpm), bpmDeltaText: SongTableFormat.deltaText(result.fit),
                            keyText: SongTableFormat.keyText(record.key), timeText: SongTableFormat.timeText(record.durationSeconds),
                            energySegments: SongTableFormat.energySegments(record.energy))
    }

    /// The hover tooltip of the BPM delta ("1.6 % faster than the playing song").
    public var bpmDeltaHelp: String {
        guard let difference = result.fit?.bpmDifference, difference.isFinite else { return "" }
        let percent = abs(difference * 100)
        let how = percent < 0.05 ? "the same tempo as" : String(format: "%.1f %%", percent) + (difference < 0 ? " slower than" : " faster than")
        let halving = result.fit?.usesHalving == true ? " (at half or double time)" : ""
        return "\(how) the playing song\(halving)"
    }

    /// The hover tooltip of the key light.
    public var keyLightHelp: String {
        switch keyLight {
        case .fits: return "Key fits the playing song"
        case .lifts: return "Key lifts the energy"
        case .clashes: return "Key clashes: mix with Cut or Echo Out"
        case .unknown: return "Key not compared yet"
        }
    }
}

/// What decides which rows are "loaded" and "already played tonight".
public struct SongTableContext: Sendable, Equatable {
    /// How long a play counts as "tonight".
    public static let tonight: TimeInterval = 6 * 3600

    /// Track ID (`QueueSource.trackID`) of the song on each deck.
    public var loadedDecks: [DeckID: String]
    /// Songs already played from the queue.
    public var playedTrackIDs: Set<String>
    public var now: Date

    public init(loadedDecks: [DeckID: String] = [:], playedTrackIDs: Set<String> = [], now: Date = Date()) {
        self.loadedDecks = loadedDecks
        self.playedTrackIDs = playedTrackIDs
        self.now = now
    }

    /// The deck a song is on (the louder one is not asked: the same song on both decks reads as A).
    public func deck(of trackID: String) -> DeckID? {
        DeckID.allCases.first { loadedDecks[$0] == trackID }
    }

    /// Played tonight: played from the queue, or last played within `tonight`. A song on a deck is never dimmed.
    public func isPlayed(_ record: TrackRecord) -> Bool {
        if deck(of: record.id) != nil { return false }
        if playedTrackIDs.contains(record.id) { return true }
        guard let last = record.lastPlayedAt else { return false }
        let age = now.timeIntervalSince(last)
        return age >= 0 && age <= Self.tonight
    }
}

public enum SongTableRows {
    /// Rows for `results`, numbered from 1 in the order given.
    public static func build(_ results: [TrackSearchResult], context: SongTableContext = SongTableContext()) -> [SongTableRow] {
        var rows: [SongTableRow] = []
        rows.reserveCapacity(results.count)
        for (offset, result) in results.enumerated() {
            rows.append(SongTableRow.make(result: result, position: offset + 1,
                                          loadedOn: context.deck(of: result.record.id),
                                          isPlayed: context.isPlayed(result.record)))
        }
        return rows
    }
}
