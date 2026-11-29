import Foundation

// Overhaul ownership: U4 (wave 2). Overview maths (waveform plan §2 Overviews): click and drag to seek (the same
// behaviour as `DeckSeekModifier`: the x position clamps to the bar, a click jumps), the end strip and the blinking
// playhead triangle. Pure, so it is unit-tested.

public enum StageOverviewMath {
    /// The end strip covers the last 30 seconds of a song.
    public static let endStripSeconds: Double = 30
    /// The playhead triangle blinks in the last 15 seconds.
    public static let blinkSeconds: Double = 15

    /// 0...1 for an x position over a bar `width` wide (clamped).
    public static func fraction(x: Double, width: Double) -> Double {
        guard x.isFinite, width.isFinite, width > 0 else { return 0 }
        return min(1, max(0, x / width))
    }

    /// The song time a click or drag at `x` jumps to; nil without a usable duration.
    public static func seekSeconds(x: Double, width: Double, duration: Double) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        return fraction(x: x, width: width) * duration
    }

    /// The end strip as a range of song seconds (the last 30 s, or the last half of a song shorter than a minute);
    /// nil without a duration.
    public static func endStrip(duration: Double) -> ClosedRange<Double>? {
        guard duration.isFinite, duration > 0 else { return nil }
        let length = min(endStripSeconds, duration / 2)
        return (duration - length)...duration
    }

    /// Whether the playhead triangle should blink: playing, inside the last 15 seconds and not past the end.
    public static func isBlinking(position: Double, duration: Double, isPlaying: Bool) -> Bool {
        guard isPlaying, duration.isFinite, duration > blinkSeconds * 2, position.isFinite else { return false }
        let remaining = duration - position
        return remaining > 0 && remaining <= blinkSeconds
    }
}

/// A part of a song as 0...1 fractions of the overview width (nil when there is no usable duration).
public struct StageFractionSpan: Equatable, Sendable {
    public var start: Double
    public var end: Double

    public init?(startSeconds: Double, endSeconds: Double, duration: Double) {
        guard duration.isFinite, duration > 0, startSeconds.isFinite, endSeconds.isFinite else { return nil }
        let s = min(1, max(0, startSeconds / duration))
        let e = min(1, max(0, endSeconds / duration))
        guard e >= s else { return nil }
        self.start = s
        self.end = e
    }
}
