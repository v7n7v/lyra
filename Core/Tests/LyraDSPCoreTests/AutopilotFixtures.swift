import XCTest
@testable import LyraCore

// Copies of the small fakes and the analysis builder from LyraCoreTests' AutopilotControllerTests.swift, for the
// engine-backed end-to-end test (test targets cannot share sources). Keep them in step with the originals.

@MainActor
final class FakeAnalysis: AutopilotAnalysisProviding {
    var cache: [String: TrackAnalysis] = [:]
    var computable: [String: TrackAnalysis] = [:]
    var live: [String: TrackAnalysis] = [:]
    var hanging: Set<String> = []
    var analyzeCalls: [String] = []

    func cachedAnalysis(for item: QueueItem) -> TrackAnalysis? { cache[item.trackID] }
    func analyze(_ item: QueueItem) async -> TrackAnalysis? {
        analyzeCalls.append(item.trackID)
        if hanging.contains(item.trackID) {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        }
        if let r = cache[item.trackID] { return r }
        if let r = computable[item.trackID] {
            cache[item.trackID] = r
            return r
        }
        return nil
    }
    func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? {
        live[item.trackID] ?? cache[item.trackID]
    }
}

@MainActor
final class FakeQueue: AutopilotQueueAccess {
    var items: [QueueItem] = []
    var played: [UUID] = []
    func nextUnplayed() -> QueueItem? { items.first { !played.contains($0.id) } }
    func markPlayed(_ id: UUID) { if !played.contains(id) { played.append(id) } }
}

// MARK: - Analysis builders

func gridKey(_ camelot: String) -> MusicalKey {
    let minor = camelot.hasSuffix("A")
    let number = Int(camelot.dropLast())!
    for pc in 0..<12 {
        let k = MusicalKey(pitchClass: pc, isMinor: minor)
        if k.camelotNumber == number && k.isMinor == minor { return k }
    }
    fatalError("bad camelot")
}

func makeAnalysis(bpm: Double = 128, key: String? = "8A", energy: Double = 6, duration: Double = 200,
                  firstBeat: Double = 0.2, firstPhrase: Int = 0, confidence: Double = 0.9,
                  source: AnalysisSource = .offline, loudness: Double? = nil, phrases: Bool = true) -> TrackAnalysis {
    let grid = BeatGrid(bpm: bpm, firstBeatSeconds: firstBeat, beatsPerBar: 4, downbeatPhase: 0, confidence: confidence)
    let total = Int(grid.beatIndex(at: duration).rounded(.down))
    var map: PhraseMap?
    if phrases {
        let starts = Array(stride(from: firstPhrase, through: total - 32, by: 32))
        map = PhraseMap(phraseStartBeats: starts, introEndBeat: firstPhrase + 32,
                        outroStartBeat: max(firstPhrase + 32, (total / 32 - 1) * 32))
    }
    let bars = max(1, Int(duration / (grid.secondsPerBeat * 4)))
    let profile = EnergyProfile(score: energy, curve: [Float](repeating: 0.5, count: bars),
                                vocalPresence: [Float](repeating: 0.1, count: bars), curveIsPerBar: true)
    return TrackAnalysis(source: source, durationSeconds: duration, grid: grid, phrases: map,
                         key: key.map { gridKey($0) }, energy: profile,
                         loudness: loudness.map { LoudnessInfo(integratedLUFS: $0, peakDBFS: -1) })
}
