import Foundation

/// Where the user put a song that waits for its mix: moved on its strip, its waveform or its platter, or paused there. The next
/// mix brings it in at that place, this once. (A place that counts for every mix is a `SongRange`.)
public struct WaitingPlace: Equatable, Sendable {
    /// With less of the song left there, it comes in at its beginning, like a song nobody touched.
    public static let leastLeftSeconds = 30.0
    /// A song on the move has not been put anywhere yet: a place counts once the song stood there this long.
    public static let settlingSeconds = 0.4

    private var seconds: Double
    private var movedAt: Double
    private var settled: Double?

    public init(_ seconds: Double, now: Double) {
        self.seconds = seconds
        movedAt = now
    }

    public mutating func move(to seconds: Double, now: Double) {
        if now - movedAt >= Self.settlingSeconds { settled = self.seconds }
        self.seconds = seconds
        movedAt = now
    }

    /// Where the next mix starts the song: on the bar line nearest to its place, as when the edge of the mix area is dragged.
    /// nil: at its beginning.
    public func start(now: Double, grid: BeatGrid?, duration: Double) -> Double? {
        guard let place = now - movedAt >= Self.settlingSeconds ? seconds : settled, place.isFinite, place >= 0,
              duration <= 0 || duration - place >= Self.leastLeftSeconds else { return nil }
        return MixWindowPlanner.snappedEdge(seconds: place, grid: grid, duration: duration, free: false)
    }
}
