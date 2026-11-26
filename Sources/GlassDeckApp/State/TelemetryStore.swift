import Foundation
import Combine
import QuartzCore
import GlassDeckCore
import GlassDeckDSP

/// Zero-churn telemetry store for 120Hz `CADisplayLink` / AppKit native views.
///
/// Meter peaks, waveform circular buffers, playhead clocks, and live playback rates
/// are non-`@Published` so normal playback emits **0 `objectWillChange` broadcasts/sec**.
/// Only `recordingDuration` is `@Published`, throttled to 4 Hz while recording.
@MainActor
public final class TelemetryStore: ObservableObject {
    public private(set) var masterPeakLeft: Float = 0
    public private(set) var masterPeakRight: Float = 0
    public private(set) var meterA = DeckMeterSnapshot()
    public private(set) var meterB = DeckMeterSnapshot()

    public var waveformHistoryA: [WaveformSlice] {
        copyRecentSlices(for: .a, count: Self.ringCapacity)
    }

    public var waveformHistoryB: [WaveformSlice] {
        copyRecentSlices(for: .b, count: Self.ringCapacity)
    }

    @Published public var recordingDuration: Double = 0

    public private(set) var sliceGeneration: UInt64 = 0
    public private(set) var lastSliceTimestamp: CFTimeInterval = CACurrentMediaTime()

    // Fast non-@Published playhead and playback-rate clocks read directly by
    // SmoothPlatterView, WaveformStageView, and HardwareVUMeterNSView.
    public private(set) var playheadTimeA: Double = 0
    public private(set) var durationA: Double = 0
    public private(set) var playheadTimeB: Double = 0
    public private(set) var durationB: Double = 0

    public private(set) var playbackRateA: Double = 1.0
    public private(set) var playbackRateB: Double = 1.0

    private static let ringCapacity = 240
    private var ringA: [WaveformSlice] = Array(repeating: WaveformSlice(), count: TelemetryStore.ringCapacity)
    private var ringB: [WaveformSlice] = Array(repeating: WaveformSlice(), count: TelemetryStore.ringCapacity)
    private var writeIndexA: Int = 0
    private var writeIndexB: Int = 0

    public init() {}

    /// Updates a deck's live playhead clock without triggering SwiftUI `objectWillChange`.
    public func updatePlayhead(deck: DeckID, currentTime: Double, duration: Double) {
        let safeTime = currentTime.isFinite ? max(0, currentTime) : 0
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        if deck == .a {
            playheadTimeA = safeTime
            if safeDuration > 0 || safeTime == 0 {
                durationA = safeDuration
            }
        } else {
            playheadTimeB = safeTime
            if safeDuration > 0 || safeTime == 0 {
                durationB = safeDuration
            }
        }
    }

    /// Reads a deck's latest playhead time and duration directly (0 SwiftUI overhead).
    public func playhead(for deck: DeckID) -> (currentTime: Double, duration: Double) {
        if deck == .a {
            return (playheadTimeA, durationA)
        } else {
            return (playheadTimeB, durationB)
        }
    }

    /// Updates a deck's live playback rate without triggering SwiftUI `objectWillChange`.
    public func updatePlaybackRate(deck: DeckID, rate: Double) {
        let clamped = rate.isFinite ? min(1.5, max(0.5, rate)) : 1.0
        if deck == .a {
            playbackRateA = clamped
        } else {
            playbackRateB = clamped
        }
    }

    /// Reads a deck's latest playback rate directly (0 SwiftUI overhead).
    public func playbackRate(for deck: DeckID) -> Double {
        deck == .a ? playbackRateA : playbackRateB
    }

    /// Reads a deck's latest meter snapshot directly (0 SwiftUI overhead).
    public func meter(for deck: DeckID) -> DeckMeterSnapshot {
        deck == .a ? meterA : meterB
    }

    /// Returns up to `count` most recent live slices in chronological order (oldest → newest)
    /// without subscribing to SwiftUI `ObservableObject` updates.
    public func copyRecentSlices(for deck: DeckID, count: Int) -> [WaveformSlice] {
        let clampedCount = min(max(count, 0), Self.ringCapacity)
        guard clampedCount > 0 else { return [] }

        let ring = deck == .a ? ringA : ringB
        let writeIdx = deck == .a ? writeIndexA : writeIndexB
        var result: [WaveformSlice] = []
        result.reserveCapacity(clampedCount)

        let start = (writeIdx - clampedCount + Self.ringCapacity) % Self.ringCapacity
        for offset in 0..<clampedCount {
            result.append(ring[(start + offset) % Self.ringCapacity])
        }
        return result
    }

    public func update(from snapshot: EngineTelemetrySnapshot, isPlayingA: Bool, isPlayingB: Bool) {
        if snapshot.isRecording {
            if abs(snapshot.recordingDuration - recordingDuration) >= 0.25 {
                recordingDuration = snapshot.recordingDuration
            }
        } else if recordingDuration != 0 {
            recordingDuration = 0
        }

        let hasSignal = isPlayingA
            || isPlayingB
            || snapshot.masterPeakLeft > 0.001
            || snapshot.masterPeakRight > 0.001
            || snapshot.deckA.peakLeft > 0.001
            || snapshot.deckA.peakRight > 0.001
            || snapshot.deckB.peakLeft > 0.001
            || snapshot.deckB.peakRight > 0.001
            || snapshot.isRecording

        guard hasSignal else {
            if masterPeakLeft != 0 || masterPeakRight != 0
                || meterA.peakLeft != 0 || meterA.peakRight != 0 || meterA.lowEnergy != 0
                || meterB.peakLeft != 0 || meterB.peakRight != 0 || meterB.lowEnergy != 0 {
                masterPeakLeft = 0
                masterPeakRight = 0
                meterA = DeckMeterSnapshot(isTapActive: snapshot.deckA.isTapActive)
                meterB = DeckMeterSnapshot(isTapActive: snapshot.deckB.isTapActive)
            }
            return
        }

        ringA[writeIndexA] = snapshot.latestSliceA
        writeIndexA = (writeIndexA + 1) % Self.ringCapacity
        ringB[writeIndexB] = snapshot.latestSliceB
        writeIndexB = (writeIndexB + 1) % Self.ringCapacity
        sliceGeneration &+= 1
        lastSliceTimestamp = CACurrentMediaTime()

        masterPeakLeft = snapshot.masterPeakLeft
        masterPeakRight = snapshot.masterPeakRight
        meterA = snapshot.deckA
        meterB = snapshot.deckB
    }
}
