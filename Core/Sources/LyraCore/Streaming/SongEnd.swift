import Foundation

/// The end of a song on a deck. A stream is held a fraction before its end, so that the site does not go on to a song of
/// its own: the last half second counts as the end.
public enum SongEnd {
    static let windowSeconds = 0.5

    public static func isReached(at time: Double, of duration: Double) -> Bool {
        duration > 0 && time >= duration - windowSeconds
    }
}
