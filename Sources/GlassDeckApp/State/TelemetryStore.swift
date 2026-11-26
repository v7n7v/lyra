import Foundation
import Combine
import QuartzCore
import GlassDeckCore
import GlassDeckDSP

/// Isolated telemetry store for meters, 120fps circular waveform buffers, and recording timer.
///
/// Native `CADisplayLink` waveform views read `copyRecentSlices(for:count:)`,
/// `sliceGeneration`, and `lastSliceTimestamp` directly without triggering SwiftUI
/// `objectWillChange` diffs on `MainConsoleView` or `LibraryDrawerView`.
@MainActor
public final class TelemetryStore: ObservableObject {
    @Published public var masterPeakLeft: Float = 0
    @Published public var masterPeakRight: Float = 0
    @Published public var meterA = DeckMeterSnapshot()
    @Published public var meterB = DeckMeterSnapshot()
    @Published public var waveformHistoryA: [WaveformSlice] = Array(repeating: WaveformSlice(), count: 240)
    @Published public var waveformHistoryB: [WaveformSlice] = Array(repeating: WaveformSlice(), count: 240)
    @Published public var recordingDuration: Double = 0

    public private(set) var sliceGeneration: UInt64 = 0
    public private(set) var lastSliceTimestamp: CFTimeInterval = CACurrentMediaTime()

    // Fast non-@Published playhead clocks read directly by 120Hz CADisplayLink views
    // (SmoothPlatterView & WaveformStageView) with ZERO SwiftUI objectWillChange churn.
    public private(set) var playheadTimeA: Double = 0
    public private(set) var durationA: Double = 0
    public private(set) var playheadTimeB: Double = 0
    public private(set) var durationB: Double = 0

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
            let hadNonZero = masterPeakLeft > 0
                || masterPeakRight > 0
                || meterA.peakLeft > 0
                || meterA.peakRight > 0
                || meterA.lowEnergy > 0
                || meterB.peakLeft > 0
                || meterB.peakRight > 0
                || meterB.lowEnergy > 0
                || recordingDuration > 0
            guard hadNonZero else { return }

            masterPeakLeft = 0
            masterPeakRight = 0
            meterA = DeckMeterSnapshot(isTapActive: snapshot.deckA.isTapActive)
            meterB = DeckMeterSnapshot(isTapActive: snapshot.deckB.isTapActive)
            recordingDuration = 0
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
        if snapshot.isRecording {
            recordingDuration = snapshot.recordingDuration
        } else if recordingDuration != 0 {
            recordingDuration = 0
        }

        if waveformHistoryA.count >= Self.ringCapacity {
            waveformHistoryA.removeFirst(waveformHistoryA.count - (Self.ringCapacity - 1))
        }
        waveformHistoryA.append(snapshot.latestSliceA)

        if waveformHistoryB.count >= Self.ringCapacity {
            waveformHistoryB.removeFirst(waveformHistoryB.count - (Self.ringCapacity - 1))
        }
        waveformHistoryB.append(snapshot.latestSliceB)
    }
}
