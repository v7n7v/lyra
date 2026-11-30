import Foundation
import LyraCore
import LyraWinAudio

// Diagnostics for the app host's self-check flags (`LyraWin --autopilot`, `--youtube-a`): read-only views of the
// audio engine that the console never shows. Nothing here changes playback.

/// Output stream health of the master device.
public struct AudioOutputSummary: Equatable, Sendable {
    public var underruns: UInt64
    public var renderedFrames: UInt64
    public var periodFrames: Int
    public var bufferFrames: Int
}

/// Which source feeds a streaming deck's tap ring (in-page capture, process loopback, or none).
@MainActor
public final class TapSourceProbe {
    private final class Box: @unchecked Sendable {
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        var capture: ProcessTapCapture?
        var counts: [String: Int] = [:]
    }
    private let box = Box()
    private let deck: DeckID

    public init(deck: DeckID) { self.deck = deck }

    /// Attaches a second reader to the deck's tap (once the deck's tap is running) and counts the source it sees.
    public func poll(model: StudioViewModel) {
        let engine = model.engine
        if box.capture == nil, engine.isTapActive(for: deck) {
            let pids = engine.tappedPIDs(for: deck)
            let objects = engine.tappedObjectIDs(for: deck)
            if !pids.isEmpty, !objects.isEmpty {
                let capture = ProcessTapCapture(deck: deck, ringBuffer: box.ring)
                try? capture.startTapping(processObjectIDs: objects, pids: pids)
                box.capture = capture
            }
        }
        if let capture = box.capture { box.counts[capture.activeSource.rawValue, default: 0] += 1 }
    }

    /// The source seen most often so far ("inPage", "loopback", ...), nil before anything was seen.
    public var dominantSource: String? { box.counts.max { $0.value < $1.value }?.key }
    public var counts: [String: Int] { box.counts }

    public func stop() {
        box.capture?.stop()
        box.capture = nil
    }
}

extension StudioViewModel {
    /// The master output's underrun count and buffer sizes (`engine.outputStats`).
    public var audioOutputSummary: AudioOutputSummary {
        let s = engine.outputStats
        return AudioOutputSummary(underruns: s.underruns, renderedFrames: s.renderedFrames,
                                  periodFrames: s.periodFrames, bufferFrames: s.bufferFrames)
    }

    /// Whether a streaming deck's tap is running right now.
    public func isTapRunning(_ deck: DeckID) -> Bool { engine.isTapActive(for: deck) }
}
