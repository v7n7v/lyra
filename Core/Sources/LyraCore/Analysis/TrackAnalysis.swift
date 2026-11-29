import Foundation

// Shared analysis contract (orchestrator-owned). Analyzers in LyraDSP produce
// these values; the autopilot planner in LyraCore consumes them; CueStore
// persists them per track. Change only through the implementation plan.

/// Where an analysis came from.
public enum AnalysisSource: String, Codable, Sendable {
    /// Whole decoded file analyzed ahead of time (local tracks).
    case offline
    /// Estimated in real time from the deck's live audio (YouTube tracks).
    case live
    /// Looked up or set by the user.
    case manual
}

/// Tempo and beat/bar positions for a track, in track-time seconds at 1.0×.
public struct BeatGrid: Codable, Sendable, Equatable {
    /// Stable tempo in beats per minute.
    public var bpm: Double
    /// Track time (seconds) of the first detected beat.
    public var firstBeatSeconds: Double
    /// Beats per bar (4 for virtually all dance music).
    public var beatsPerBar: Int
    /// Index (0..<beatsPerBar) of the first downbeat counted from `firstBeatSeconds`.
    public var downbeatPhase: Int
    /// 0...1. Below `BeatGrid.minimumConfidenceForBeatmatch` the autopilot must not
    /// attempt a beat-matched blend.
    public var confidence: Double
    /// Optional per-beat times (seconds) when the tracker followed tempo drift.
    /// When present, beat lookups use these instead of the constant grid.
    public var beatTimes: [Double]?

    public static let minimumConfidenceForBeatmatch: Double = 0.6

    public init(bpm: Double, firstBeatSeconds: Double, beatsPerBar: Int = 4, downbeatPhase: Int = 0,
                confidence: Double, beatTimes: [Double]? = nil) {
        self.bpm = bpm
        self.firstBeatSeconds = firstBeatSeconds
        self.beatsPerBar = max(1, beatsPerBar)
        self.downbeatPhase = max(0, min(self.beatsPerBar - 1, downbeatPhase))
        self.confidence = min(1, max(0, confidence))
        self.beatTimes = beatTimes
    }

    public var secondsPerBeat: Double { bpm > 0 ? 60.0 / bpm : 0 }

    /// Track time of beat `index` (fractional allowed; may be negative before the first beat).
    public func time(ofBeat index: Double) -> Double {
        if let beats = beatTimes, beats.count >= 2 {
            let lower = Int(index.rounded(.down))
            if lower >= 0, lower + 1 < beats.count {
                let frac = index - Double(lower)
                return beats[lower] + (beats[lower + 1] - beats[lower]) * frac
            }
        }
        return firstBeatSeconds + index * secondsPerBeat
    }

    /// Fractional beat index at track time `seconds`.
    public func beatIndex(at seconds: Double) -> Double {
        if let beats = beatTimes, beats.count >= 2, seconds >= beats[0], seconds <= beats[beats.count - 1] {
            var lo = 0, hi = beats.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if beats[mid] <= seconds { lo = mid } else { hi = mid }
            }
            let span = beats[hi] - beats[lo]
            return Double(lo) + (span > 0 ? (seconds - beats[lo]) / span : 0)
        }
        guard secondsPerBeat > 0 else { return 0 }
        return (seconds - firstBeatSeconds) / secondsPerBeat
    }

    /// True when beat `index` (integer) falls on a bar downbeat.
    public func isDownbeat(_ index: Int) -> Bool {
        ((index - downbeatPhase) % beatsPerBar + beatsPerBar) % beatsPerBar == 0
    }

    /// First downbeat index at or after fractional beat `index`.
    public func nextDownbeat(atOrAfter index: Double) -> Int {
        var candidate = Int(index.rounded(.up))
        while !isDownbeat(candidate) { candidate += 1 }
        return candidate
    }
}

/// Phrase structure in beat indices on the track's `BeatGrid`.
public struct PhraseMap: Codable, Sendable, Equatable {
    /// Beat indices (downbeats) where a new phrase starts, ascending. Phrases are
    /// typically 32 beats (8 bars) in dance music.
    public var phraseStartBeats: [Int]
    /// Beat where the intro ends (first big energy rise), if found.
    public var introEndBeat: Int?
    /// Beat where the outro starts (last sustained energy drop), if found.
    public var outroStartBeat: Int?

    public init(phraseStartBeats: [Int], introEndBeat: Int? = nil, outroStartBeat: Int? = nil) {
        self.phraseStartBeats = phraseStartBeats.sorted()
        self.introEndBeat = introEndBeat
        self.outroStartBeat = outroStartBeat
    }
}

/// Musical key with Camelot wheel helpers.
public struct MusicalKey: Codable, Sendable, Equatable, Hashable {
    /// Tonic pitch class: 0 = C, 1 = C♯/D♭, … 11 = B.
    public var pitchClass: Int
    public var isMinor: Bool
    /// 0...1 detector confidence.
    public var confidence: Double

    public init(pitchClass: Int, isMinor: Bool, confidence: Double = 1) {
        self.pitchClass = ((pitchClass % 12) + 12) % 12
        self.isMinor = isMinor
        self.confidence = min(1, max(0, confidence))
    }

    private static let majorCamelot = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]   // C=8B, C#=3B, D=10B …
    private static let minorCamelot = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10]   // Cm=5A, C#m=12A, Dm=7A …
    private static let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    /// Camelot number 1...12.
    public var camelotNumber: Int { isMinor ? Self.minorCamelot[pitchClass] : Self.majorCamelot[pitchClass] }
    /// "A" for minor, "B" for major.
    public var camelotLetter: Character { isMinor ? "A" : "B" }
    /// e.g. "8A".
    public var camelot: String { "\(camelotNumber)\(camelotLetter)" }
    /// e.g. "Am", "C".
    public var displayName: String { Self.names[pitchClass] + (isMinor ? "m" : "") }

    /// The same key transposed by `semitones` (used for key-shift suggestions).
    public func transposed(by semitones: Int) -> MusicalKey {
        MusicalKey(pitchClass: pitchClass + semitones, isMinor: isMinor, confidence: confidence)
    }
}

/// Energy and vocal estimates.
public struct EnergyProfile: Codable, Sendable, Equatable {
    /// Overall energy 1...10.
    public var score: Double
    /// Energy 0...1 per bar (index = bar number from the grid's first downbeat),
    /// or per 2-second window when no grid exists.
    public var curve: [Float]
    /// Vocal presence 0...1 per the same windows as `curve`.
    public var vocalPresence: [Float]
    /// True when `curve`/`vocalPresence` are per bar rather than per 2 s.
    public var curveIsPerBar: Bool

    public init(score: Double, curve: [Float], vocalPresence: [Float], curveIsPerBar: Bool) {
        self.score = min(10, max(1, score))
        self.curve = curve
        self.vocalPresence = vocalPresence
        self.curveIsPerBar = curveIsPerBar
    }
}

/// Loudness per EBU R128 / ITU-R BS.1770.
public struct LoudnessInfo: Codable, Sendable, Equatable {
    /// Integrated loudness in LUFS (gated).
    public var integratedLUFS: Double
    /// Sample peak in dBFS.
    public var peakDBFS: Double
    /// First / last moment the track is above the silence threshold (−60 dBFS), in seconds (M6).
    /// `nil` for analyses made before silence trimming existed and for live measurements.
    public var audibleStartSeconds: Double?
    public var audibleEndSeconds: Double?

    public init(integratedLUFS: Double, peakDBFS: Double,
                audibleStartSeconds: Double? = nil, audibleEndSeconds: Double? = nil) {
        self.integratedLUFS = integratedLUFS
        self.peakDBFS = peakDBFS
        self.audibleStartSeconds = audibleStartSeconds
        self.audibleEndSeconds = audibleEndSeconds
    }

    /// Trim (dB) that brings this track to `targetLUFS`, clamped to ±12 dB.
    public func trimDB(toTarget targetLUFS: Double = -10) -> Float {
        Float(min(12, max(-12, targetLUFS - integratedLUFS)))
    }
}

/// Everything the autopilot knows about one track.
public struct TrackAnalysis: Codable, Sendable, Equatable {
    /// Bump when an analyzer changes in a way that invalidates stored results.
    public static let currentVersion = 1

    public var version: Int
    public var source: AnalysisSource
    public var durationSeconds: Double
    public var grid: BeatGrid?
    public var phrases: PhraseMap?
    public var key: MusicalKey?
    public var energy: EnergyProfile?
    public var loudness: LoudnessInfo?
    /// The user's mix points (M7), filled in on read by `AnalysisService` from the track memory.
    /// Transient: never encoded, so stored analyses never carry it.
    public var songRange: SongRange?

    private enum CodingKeys: String, CodingKey {
        case version, source, durationSeconds, grid, phrases, key, energy, loudness
    }

    public init(version: Int = TrackAnalysis.currentVersion, source: AnalysisSource, durationSeconds: Double,
                grid: BeatGrid? = nil, phrases: PhraseMap? = nil, key: MusicalKey? = nil,
                energy: EnergyProfile? = nil, loudness: LoudnessInfo? = nil) {
        self.version = version
        self.source = source
        self.durationSeconds = durationSeconds
        self.grid = grid
        self.phrases = phrases
        self.key = key
        self.energy = energy
        self.loudness = loudness
    }
}
