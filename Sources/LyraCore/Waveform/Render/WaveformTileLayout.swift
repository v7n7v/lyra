import Foundation

// Overhaul ownership: E4 (wave 1). The geometry of the tile strip (waveform plan §4): which 512 px tiles a lane
// needs for a playhead time, where they sit, and how the zoom is quantised so a window resize does not re-tile every
// frame. Pure maths in LyraCore so it is unit-tested; `WaveformTileLane` (LyraApp) only applies it to layers.

public struct WaveformTileLayout: Equatable, Sendable {
    /// Zoom quantisation: the tile resolution only changes in steps of 2^(1/16) (about 4.4 %), so a lane that is
    /// being resized, or a tempo that drifts by a fraction of a percent, keeps its tiles. Tiles are placed by time
    /// (never by index), so a tile whose resolution is up to ~2.2 % off is scaled by that much, which is invisible.
    public static let stepsPerOctave: Double = 16

    /// Device pixels per tile.
    public let tileWidthPixels: Int
    /// Device pixels per point (2 on a Retina display).
    public let scale: Double
    /// Lane width in points.
    public let widthPoints: Double
    /// Seconds across the lane width.
    public let visibleSeconds: Double
    /// Where the playhead sits across the lane (0.5 = the middle).
    public let playheadFraction: Double

    public init(widthPoints: Double, visibleSeconds: Double, scale: Double = 2, playheadFraction: Double = 0.5,
                tileWidthPixels: Int = WaveformTileRequest.standardWidth) {
        self.widthPoints = widthPoints.isFinite ? max(1, widthPoints) : 1
        self.visibleSeconds = visibleSeconds.isFinite && visibleSeconds > 0 ? visibleSeconds : 16
        self.scale = scale.isFinite && scale > 0 ? scale : 2
        self.playheadFraction = playheadFraction.isFinite ? min(1, max(0, playheadFraction)) : 0.5
        self.tileWidthPixels = max(1, tileWidthPixels)
    }

    /// Seconds per device pixel at the lane's exact size.
    public var exactSecondsPerPixel: Double { visibleSeconds / (widthPoints * scale) }
    /// Seconds per point.
    public var secondsPerPoint: Double { visibleSeconds / widthPoints }

    /// The tile resolution: `exactSecondsPerPixel` snapped to the quantisation grid.
    public var secondsPerPixel: Double { Self.quantized(exactSecondsPerPixel) }
    /// The grid step (an integer) of `secondsPerPixel`, for epoch comparisons.
    public var zoomStep: Int { Self.step(of: exactSecondsPerPixel) }

    public static func step(of secondsPerPixel: Double) -> Int {
        guard secondsPerPixel.isFinite, secondsPerPixel > 0 else { return 0 }
        return Int((log2(secondsPerPixel) * stepsPerOctave).rounded())
    }

    public static func quantized(_ secondsPerPixel: Double) -> Double {
        guard secondsPerPixel.isFinite, secondsPerPixel > 0 else { return 1.0 / WaveformData.columnsPerSecond }
        return pow(2, Double(step(of: secondsPerPixel)) / stepsPerOctave)
    }

    /// Song time one tile covers.
    public var tileSeconds: Double { Double(tileWidthPixels) * secondsPerPixel }
    /// Width of one tile in points.
    public var tileWidthPoints: Double { Double(tileWidthPixels) / scale }

    public func tileIndex(containing seconds: Double) -> Int {
        Int((seconds / tileSeconds).rounded(.down))
    }

    public func startSeconds(ofTile index: Int) -> Double { Double(index) * tileSeconds }

    /// Song time at the lane's left and right edges while the playhead is at `time`.
    public func visibleRange(at time: Double) -> ClosedRange<Double> {
        let start = time - playheadFraction * visibleSeconds
        return start...(start + visibleSeconds)
    }

    /// The tiles to have ready at `time`: those that touch the visible range plus `behind` and `ahead` tiles of
    /// margin, clipped to the song (`0…songSeconds`). Nil when the song has no length or nothing is in range.
    public func tiles(at time: Double, songSeconds: Double, behind: Int = 1, ahead: Int = 2) -> ClosedRange<Int>? {
        guard songSeconds.isFinite, songSeconds > 0, time.isFinite else { return nil }
        let range = visibleRange(at: time)
        let first = max(0, tileIndex(containing: range.lowerBound) - behind)
        let last = min(tileIndex(containing: songSeconds - 1e-9), tileIndex(containing: range.upperBound) + ahead)
        guard first <= last, range.upperBound > 0, range.lowerBound < songSeconds else { return nil }
        return first...last
    }

    /// The tiles that must be present before older (stale) tiles may be dropped: exactly those touching the visible
    /// range.
    public func requiredTiles(at time: Double, songSeconds: Double) -> ClosedRange<Int>? {
        tiles(at: time, songSeconds: songSeconds, behind: 0, ahead: 0)
    }

    /// Left edge (points, in strip coordinates) of song time `seconds`, with the strip origin at `base` seconds.
    public func stripX(forSeconds seconds: Double, base: Double) -> Double {
        (seconds - base) / secondsPerPoint
    }

    /// The x of the strip's origin in the lane (points) so that `time` sits at the playhead. Snapped to a whole
    /// device pixel so the columns stay crisp (one column per pixel, never resampled).
    public func stripOrigin(atTime time: Double, base: Double) -> Double {
        let x = playheadFraction * widthPoints - (time - base) / secondsPerPoint
        return (x * scale).rounded() / scale
    }

    /// Whether the strip origin should be re-based on `time`: strip coordinates stay small so the render server's
    /// 32-bit floats keep sub-point precision on very long songs.
    public func needsRebase(time: Double, base: Double) -> Bool {
        abs((time - base) / secondsPerPoint) > 12_000
    }
}

/// Extrapolates a playhead between telemetry updates so the strip glides at the display rate instead of stepping
/// at the telemetry rate. Pure state machine: the lane feeds it the observed playhead and the display link's time.
public struct WaveformPlayheadClock: Sendable {
    /// Longest the clock extrapolates without a fresh observation when playback is only inferred.
    public static let inferredExtrapolation: Double = 0.12
    /// The same when the owner says playback is running.
    public static let hintedExtrapolation: Double = 0.25

    private var lastObserved: Double = 0
    private var lastChangeWall: Double = 0
    private var hasObservation = false
    private var consistent = false

    public init() {}

    /// The time to show now. `isMoving` is true while the playhead is advancing at about `rate` x real time.
    /// - Parameters:
    ///   - observed: the telemetry playhead (seconds).
    ///   - now: a monotonic clock in seconds (`CACurrentMediaTime()`).
    ///   - rate: the playback rate (1 = normal).
    ///   - playing: the owner's play state when known; nil to infer from how the observation changes.
    public mutating func sample(observed: Double, now: Double, rate: Double, playing: Bool?) -> (time: Double, isMoving: Bool) {
        let observed = observed.isFinite ? max(0, observed) : 0
        let rate = rate.isFinite ? min(2, max(0, rate)) : 1
        if !hasObservation {
            hasObservation = true
            lastObserved = observed
            lastChangeWall = now
            consistent = false
        } else if abs(observed - lastObserved) > 1e-6 {
            let wall = now - lastChangeWall
            let expected = lastObserved + wall * rate
            let tolerance = max(0.06, 0.5 * wall * rate)
            // A step that matches the wall clock is playback; anything else is a seek or a pause/resume.
            consistent = wall > 0 && wall < 0.5 && abs(observed - expected) <= tolerance
            lastObserved = observed
            lastChangeWall = now
        }
        let age = max(0, now - lastChangeWall)
        switch playing {
        case .some(false):
            return (observed, false)
        case .some(true):
            let dt = min(age, Self.hintedExtrapolation)
            return (observed + dt * rate, true)
        case .none:
            if consistent, age <= Self.inferredExtrapolation {
                return (observed + age * rate, true)
            }
            return (observed, consistent && age <= 0.3)
        }
    }

    /// Forget the history (a new track or an explicit seek).
    public mutating func reset() {
        hasObservation = false
        consistent = false
    }
}
