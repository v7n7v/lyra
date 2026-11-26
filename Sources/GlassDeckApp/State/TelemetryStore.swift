import Foundation
import Combine
import GlassDeckCore
import GlassDeckDSP

/// Isolated 60 Hz telemetry store for meters, waveforms, and recording timer.
///
/// Observing this directly inside leaf meter/waveform views prevents 60 Hz
/// `objectWillChange` broadcasts from re-diffing `MainConsoleView`,
/// `MixerCenterView`, `DeckView`, or `LibraryDrawerView`.
@MainActor
public final class TelemetryStore: ObservableObject {
    @Published public var masterPeakLeft: Float = 0
    @Published public var masterPeakRight: Float = 0
    @Published public var meterA = DeckMeterSnapshot()
    @Published public var meterB = DeckMeterSnapshot()
    @Published public var waveformHistoryA: [WaveformSlice] = Array(repeating: WaveformSlice(), count: 240)
    @Published public var waveformHistoryB: [WaveformSlice] = Array(repeating: WaveformSlice(), count: 240)
    @Published public var recordingDuration: Double = 0

    public init() {}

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

        masterPeakLeft = snapshot.masterPeakLeft
        masterPeakRight = snapshot.masterPeakRight
        meterA = snapshot.deckA
        meterB = snapshot.deckB
        if snapshot.isRecording {
            recordingDuration = snapshot.recordingDuration
        } else if recordingDuration != 0 {
            recordingDuration = 0
        }

        if waveformHistoryA.count >= 240 {
            waveformHistoryA.removeFirst(waveformHistoryA.count - 239)
        }
        waveformHistoryA.append(snapshot.latestSliceA)

        if waveformHistoryB.count >= 240 {
            waveformHistoryB.removeFirst(waveformHistoryB.count - 239)
        }
        waveformHistoryB.append(snapshot.latestSliceB)
    }
}
