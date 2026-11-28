import Foundation

// Overhaul ownership: U6 (wave 2). Scaffold placeholder for the song table row formatting (crate plan §3 table).
// FROZEN signature: `SongTableRow.make(result:position:loadedOn:isPlayed:)`. U6 owns the text formats and tests.

extension SongTableRow {
    public static func make(result: TrackSearchResult, position: Int, loadedOn: DeckID?, isPlayed: Bool) -> SongTableRow {
        let record = result.record
        let bpmText = record.bpm.map { String(format: "%.1f", $0) } ?? "–"
        var delta = ""
        if let fit = result.fit, let d = fit.bpmDifference {
            delta = fit.usesHalving ? "÷2" : String(format: "%+.1f %%", d * 100)
        }
        let timeText: String
        if let seconds = record.durationSeconds {
            timeText = String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        } else {
            timeText = "–"
        }
        return SongTableRow(result: result, position: position, loadedOn: loadedOn, isPlayed: isPlayed,
                            bpmText: bpmText, bpmDeltaText: delta, keyText: record.key?.camelot ?? "–",
                            timeText: timeText, energySegments: Int(((record.energy ?? 0) * 5).rounded()))
    }
}
