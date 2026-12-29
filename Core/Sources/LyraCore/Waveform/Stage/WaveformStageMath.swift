import Foundation

// Overhaul ownership: U4 (wave 2). Pure maths of the waveform stage (waveform plan §2 Layout / Zoom, §5 Interaction):
// the shared time scale of the two lanes, drag and hover mapping, the zoom gesture accumulators and the stage's
// metrics. Lives in LyraCore so it is unit-tested; the views only apply it.

/// One deck's tempo as the stage sees it.
public struct StageTempoInput: Equatable, Sendable {
    /// The track's own tempo (grid, else the readout's), at playback rate 1. nil when unknown.
    public var bpm: Double?
    /// Playback rate (the pitch slider), 1 = native.
    public var rate: Double
    public var isPlaying: Bool

    public init(bpm: Double?, rate: Double = 1, isPlaying: Bool = false) {
        self.bpm = bpm
        self.rate = rate
        self.isPlaying = isPlaying
    }

    /// The tempo you hear (native tempo x rate). nil when the tempo is unknown.
    public var effectiveBPM: Double? {
        guard let bpm, bpm.isFinite, bpm > 0, rate.isFinite, rate > 0 else { return nil }
        return bpm * rate
    }
}

public enum WaveformStageMath {
    // MARK: One time scale for both lanes

    /// The tempo both lanes are zoomed to: the deck that is playing (A when both are), else the one with a tempo.
    /// Beats of a synced pair then line up vertically; an unsynced pair shows its drift honestly.
    public static func referenceEffectiveBPM(a: StageTempoInput, b: StageTempoInput) -> Double? {
        if a.isPlaying, let bpm = a.effectiveBPM { return bpm }
        if b.isPlaying, let bpm = b.effectiveBPM { return bpm }
        return a.effectiveBPM ?? b.effectiveBPM
    }

    /// Seconds of SONG TIME across one lane. The lanes share one real-time window (`zoom` bars at the reference
    /// tempo, or the zoom's fixed seconds without a tempo); a deck playing at `rate` covers `rate` song seconds per
    /// real second, so its window is that much longer in song time.
    public static func visibleSongSeconds(zoom: WaveformZoom, referenceEffectiveBPM: Double?, rate: Double) -> Double {
        let rate = rate.isFinite ? min(2, max(0.25, rate)) : 1
        let realSeconds = zoom.visibleSeconds(bpm: referenceEffectiveBPM)
        return max(0.5, realSeconds * rate)
    }

    // MARK: Pointer mapping

    /// Song time under x (points) while the playhead (at `playheadFraction` of the width) is at `currentTime`.
    public static func time(atX x: Double, width: Double, playheadFraction: Double = 0.5,
                            currentTime: Double, visibleSongSeconds: Double) -> Double {
        guard width > 0 else { return currentTime }
        return currentTime + (x - playheadFraction * width) / width * visibleSongSeconds
    }

    /// Where a lane drag lands: dragging the waveform to the right pulls earlier music under the playhead.
    public static func dragTarget(startTime: Double, dx: Double, width: Double, visibleSongSeconds: Double,
                                  duration: Double) -> Double {
        guard width > 0 else { return startTime }
        let target = startTime - dx / width * visibleSongSeconds
        let upper = duration.isFinite && duration > 0 ? duration : .greatestFiniteMagnitude
        return min(max(0, target), upper)
    }

    /// Where a stream drag lands when you let go. A stream's lane keeps scrolling with the live playhead while you
    /// drag (the only seek happens on release), so the offset is taken from the playhead as it is at release, never
    /// from where it was at mouse-down: the time that played during the gesture is already in `currentTime`.
    public static func releaseTarget(currentTime: Double, dx: Double, width: Double, visibleSongSeconds: Double,
                                     duration: Double) -> Double {
        dragTarget(startTime: currentTime, dx: dx, width: width, visibleSongSeconds: visibleSongSeconds, duration: duration)
    }

    /// Where the playhead must be so the song time you grabbed stays under the pointer at `x`. Independent of how
    /// much has played since the grab, so a local deck that keeps playing while it is dragged does not drift.
    public static func grabTarget(grabbedTime: Double, x: Double, width: Double, playheadFraction: Double = 0.5,
                                  visibleSongSeconds: Double, duration: Double) -> Double {
        guard width > 0 else { return grabbedTime }
        let target = grabbedTime - (x - playheadFraction * width) / width * visibleSongSeconds
        let upper = duration.isFinite && duration > 0 ? duration : .greatestFiniteMagnitude
        return min(max(0, target), upper)
    }

    // MARK: Text

    /// "1:42" (m:ss, rounded down). "0:00" for anything unusable.
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let whole = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// The hover readout: "1:42 · bar 57", or just the time without a grid or before the first bar.
    public static func hoverReadout(seconds: Double, grid: BeatGrid?) -> String {
        let time = clock(seconds)
        guard let grid, let bar = StageGridLines.barNumber(atSeconds: seconds, grid: grid) else { return time }
        return "\(time) · bar \(bar)"
    }

    // MARK: Layout metrics

    public enum Size: Sendable, Equatable { case standard, expanded, overviewsOnly }

    public struct Metrics: Equatable, Sendable {
        public var laneHeight: Double
        public var overviewHeight: Double
        public var laneGap: Double
        public var sectionGap: Double
        public var overviewGap: Double
        public var showsLanes: Bool

        /// The whole-song overviews are drawn (the compact stage drops them when its lanes need the room).
        public var showsOverviews: Bool { overviewHeight > 0 }

        /// Total height of the stage content.
        public var totalHeight: Double {
            let overviews = showsOverviews ? overviewHeight * 2 + overviewGap : 0
            guard showsLanes else { return overviews }
            return laneHeight * 2 + laneGap + (showsOverviews ? sectionGap + overviews : 0)
        }
    }

    /// The smallest lane the compact stage draws (below it the stage is not drawn).
    public static let compactMinLaneHeight: Double = 14
    /// The thin overviews come back once the lanes keep this height next to them.
    public static let compactOverviewsFromLaneHeight: Double = 40
    /// The thinnest overview the compact stage draws.
    public static let compactMinOverviewHeight: Double = 8

    /// The compact stage (short windows with the crate collapsed) in `height` points: both lanes first (never taller
    /// than the standard lanes), the thin overviews once the lanes keep `compactOverviewsFromLaneHeight` next to them,
    /// the standard stage once it fits. nil when not even `compactMinLaneHeight` lanes fit. Whole points, so the
    /// stage never draws taller than `height`.
    public static func compactMetrics(height: Double) -> Metrics? {
        guard height.isFinite, height > 0 else { return nil }
        let standard = metrics(for: .standard)
        if height >= standard.totalHeight { return standard }
        let overviewChrome = standard.laneGap + standard.sectionGap + standard.overviewGap
        let lanesBesideThinOverviews = ((height - overviewChrome - 2 * compactMinOverviewHeight) / 2).rounded(.down)
        if lanesBesideThinOverviews >= compactOverviewsFromLaneHeight {
            let lane = min(standard.laneHeight, lanesBesideThinOverviews)
            let overview = min(standard.overviewHeight, ((height - overviewChrome - 2 * lane) / 2).rounded(.down))
            return Metrics(laneHeight: lane, overviewHeight: overview, laneGap: standard.laneGap,
                           sectionGap: standard.sectionGap, overviewGap: standard.overviewGap, showsLanes: true)
        }
        let lane = min(standard.laneHeight, ((height - standard.laneGap) / 2).rounded(.down))
        guard lane >= compactMinLaneHeight else { return nil }
        return Metrics(laneHeight: lane, overviewHeight: 0, laneGap: standard.laneGap, sectionGap: 0, overviewGap: 0,
                       showsLanes: true)
    }

    /// Two lanes and nothing else: the Mac's console draws the whole-song overviews in the decks instead. The console
    /// decides the lane's height (`OneConsoleLayout`).
    public static func lanesOnlyMetrics(laneHeight: Double, laneGap: Double = OneConsoleLayout.laneGap) -> Metrics {
        let lane = laneHeight.isFinite ? max(0, laneHeight) : 0
        return Metrics(laneHeight: lane, overviewHeight: 0, laneGap: laneGap, sectionGap: 0, overviewGap: 0, showsLanes: true)
    }

    /// Heights for each layout. Standard is about what the old two-row stage took (headers and scrubbers are gone,
    /// the lanes take the height); expanded is the tall version for roomy windows; overviews-only is the crate's
    /// Full height. Below 920 pt the collapsed console draws `compactMetrics` instead.
    public static func metrics(for size: Size) -> Metrics {
        switch size {
        case .standard:
            return Metrics(laneHeight: 46, overviewHeight: 18, laneGap: 3, sectionGap: 6, overviewGap: 3, showsLanes: true)
        case .expanded:
            return Metrics(laneHeight: 92, overviewHeight: 24, laneGap: 3, sectionGap: 6, overviewGap: 3, showsLanes: true)
        case .overviewsOnly:
            return Metrics(laneHeight: 0, overviewHeight: 26, laneGap: 0, sectionGap: 0, overviewGap: 3, showsLanes: false)
        }
    }
}

// MARK: - Zoom gestures

/// Turns scroll-wheel and pinch deltas into zoom steps (+1 = zoom in, -1 = zoom out): one step per notch of a wheel,
/// one per about 30 points of a trackpad scroll, one per 18 % of a pinch, and never more than one step per 0.14 s,
/// so a fling does not run through every zoom level.
public struct ZoomGestureAccumulator: Sendable, Equatable {
    public static let trackpadThreshold: Double = 30
    public static let wheelThreshold: Double = 1
    public static let pinchThreshold: Double = 0.18
    public static let minimumInterval: Double = 0.14

    private var scrollTotal: Double = 0
    private var pinchTotal: Double = 0
    private var lastStepAt: Double = -.infinity

    public init() {}

    /// `delta` is the vertical scroll delta (positive = scrolled up = zoom in).
    public mutating func scroll(delta: Double, precise: Bool, now: Double) -> Int {
        guard delta.isFinite else { return 0 }
        scrollTotal += delta
        let threshold = precise ? Self.trackpadThreshold : Self.wheelThreshold
        guard abs(scrollTotal) >= threshold else { return 0 }
        let direction = scrollTotal > 0 ? 1 : -1
        scrollTotal = 0
        return allow(direction, now: now)
    }

    /// `delta` is the pinch's magnification change (positive = fingers apart = zoom in).
    public mutating func magnify(delta: Double, now: Double) -> Int {
        guard delta.isFinite else { return 0 }
        pinchTotal += delta
        guard abs(pinchTotal) >= Self.pinchThreshold else { return 0 }
        let direction = pinchTotal > 0 ? 1 : -1
        pinchTotal = 0
        return allow(direction, now: now)
    }

    /// A gesture ended: forget the leftovers.
    public mutating func endGesture() {
        scrollTotal = 0
        pinchTotal = 0
    }

    private mutating func allow(_ direction: Int, now: Double) -> Int {
        guard now - lastStepAt >= Self.minimumInterval else { return 0 }
        lastStepAt = now
        return direction
    }
}

public extension WaveformZoom {
    /// `self` moved by `steps` (positive = in, negative = out), stopping at the ends.
    func stepped(by steps: Int) -> WaveformZoom {
        var zoom = self
        var remaining = steps
        while remaining > 0 { zoom = zoom.zoomedIn; remaining -= 1 }
        while remaining < 0 { zoom = zoom.zoomedOut; remaining += 1 }
        return zoom
    }
}

// MARK: - Cue colours

/// Hot cue colours on the lanes: the same as the deck's four pad LEDs (blue, green, amber, red) so a flag and its pad match.
public enum StageCuePalette {
    public static func rgb(slot: Int) -> WaveformRGB {
        switch ((slot % 4) + 4) % 4 {
        case 0: return WaveformRGB(r: 0.12, g: 0.65, b: 1.0)
        case 1: return WaveformRGB(r: 0.08, g: 0.92, b: 0.46)
        case 2: return WaveformRGB(r: 1.0, g: 0.56, b: 0.12)
        default: return WaveformRGB(r: 1.0, g: 0.18, b: 0.28)
        }
    }
}

/// A loop on a deck (in and out points, song seconds). The lane tints the band between them.
public struct WaveformLoopRegion: Equatable, Sendable {
    public var startSeconds: Double
    public var endSeconds: Double

    /// nil unless both points are finite, start is not negative and the loop has some length.
    public init?(startSeconds: Double, endSeconds: Double) {
        guard startSeconds.isFinite, endSeconds.isFinite, startSeconds >= 0, endSeconds - startSeconds > 0.01 else { return nil }
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}
