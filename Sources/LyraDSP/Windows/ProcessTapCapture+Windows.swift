#if os(Windows)
import Foundation
import LyraCore

// Windows version of ProcessTapCapture.swift (excluded from the Windows build) with the same public API.
// P2: per-process loopback capture (ActivateAudioInterfaceAsync with AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS)
// feeds `ringBuffer` here; until then taps cannot be started.
public final class ProcessTapCapture: @unchecked Sendable {

    public let deck: DeckID
    public let ringBuffer: SPSCRingBuffer

    public var isRunning: Bool { false }

    public var tappedPIDs: [Int32] { [] }

    public init(deck: DeckID, ringBuffer: SPSCRingBuffer) {
        self.deck = deck
        self.ringBuffer = ringBuffer
    }

    public func startTapping(processObjectIDs: [AudioObjectID], pids newPIDs: [Int32]) throws {
        throw NSError(domain: "LyraProcessTap", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Process taps arrive in phase P2 on Windows"
        ])
    }

    public func stop() {}
}
#endif
