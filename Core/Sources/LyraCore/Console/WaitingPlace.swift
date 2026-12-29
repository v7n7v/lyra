import Foundation

/// Where the user put a song that waits for its mix: moved on its strip, its waveform or its platter, or paused there. The next
/// mix brings it in at that place, this once. (A place that counts for every mix is a `SongRange`.)
public struct WaitingPlace: Equatable, Sendable {
    /// With less of the song left there, it comes in at its beginning, like a song nobody touched.
    public static let leastLeftSeconds = 30.0
    /// A song on the move has not been put anywhere yet: a place counts once the song stood there this long.
    public static let settlingSeconds = 0.4

    private var seconds: Double
    /// Where the user left the deck: at the place, or a run-up before it.
    private var position: Double
    private var movedAt: Double
    private var settled: Double?

    public init(_ seconds: Double, standingAt position: Double? = nil, now: Double) {
        self.seconds = seconds
        self.position = position ?? seconds
        movedAt = now
    }

    public mutating func move(to seconds: Double, standingAt position: Double? = nil, now: Double) {
        if now - movedAt >= Self.settlingSeconds { settled = self.seconds }
        self.seconds = seconds
        self.position = position ?? seconds
        movedAt = now
    }

    /// The user has hold of the song.
    public func isMoving(now: Double) -> Bool { now - movedAt < Self.settlingSeconds }

    /// How far before its place the song stands, while the deck is where the user left it. nil once it was moved for the mix.
    public func runUp(at current: Double) -> Double? {
        abs(current - position) < 0.5 ? seconds - position : nil
    }

    /// Where the next mix starts the song: on the bar line nearest to its place, as when the edge of the mix area is dragged.
    /// nil: at its beginning.
    public func start(now: Double, grid: BeatGrid?, duration: Double) -> Double? {
        guard let place = isMoving(now: now) ? settled : seconds, place.isFinite, place >= 0,
              duration <= 0 || duration - place >= Self.leastLeftSeconds else { return nil }
        return MixWindowPlanner.snappedEdge(seconds: place, grid: grid, duration: duration, free: false)
    }
}
