import Foundation
import LyraCore

/// The real-time render callback an `AudioOutputHost` calls on its audio thread: fill `frames` frames of the two
/// planar Float32 buffers (`left`, `right`) completely. It never allocates, locks or blocks.
public typealias AudioRenderCallback = @Sendable (
    _ frames: Int,
    _ left: UnsafeMutablePointer<Float>,
    _ right: UnsafeMutablePointer<Float>
) -> Void

/// One sound output (the master bus or the headphone cue bus): the platform half of `DualDeckAudioEngine`.
///
/// - Mac: `AVAudioEngineOutputHost` in the Mac package's `LyraDSP` (an `AVAudioEngine` with one
///   `AVAudioSourceNode`).
/// - Windows: the WASAPI host in `Windows/`.
///
/// The engine calls every member from control threads (in practice the main actor), never from the render thread.
public protocol AudioOutputHost: AnyObject {
    /// Installs the render callback. The engine calls this once per host; a host ignores later calls.
    func install(render: @escaping AudioRenderCallback)
    /// True while the output is pulling audio from the callback.
    var isRunning: Bool { get }
    /// Prepares and starts the output on its current device.
    func start() throws
    /// Stops the output when it is running; otherwise does nothing.
    func stop()
    /// Routes the output to a device (an `AudioDeviceID` on the Mac). The engine only ever passes a device it was
    /// given; `nil` means "no explicit device", which a host may treat as "leave the current routing alone".
    func setDevice(_ id: UInt32?) throws
    /// Called on the main queue when the output stopped or reset itself because its device changed (a
    /// configuration change, the device lost, the default output changed). The engine sets it and restarts the output.
    var onInterrupted: (@Sendable () -> Void)? { get set }
}

/// The platform's capture of other apps' audio into the decks' tap rings (`DualDeckAudioEngine.tapRing(for:)`):
/// the Mac's CoreAudio process taps, Windows' loopback capture. The engine keeps it alive for its own lifetime, asks
/// it whether a deck's capture is running (for the telemetry) and stops it when the engine goes away. The capture
/// API itself (`attachProcessTap` and friends) is a platform extension on the engine.
public protocol DeckTapSource: AnyObject, Sendable {
    /// True while the deck's capture is writing into its tap ring.
    func isCapturing(_ deck: DeckID) -> Bool
    /// Stops both decks' captures.
    func stopAll()
    /// Where the deck's stream audio comes from and whether that capture runs. The default derives it from
    /// `isCapturing` as a process tap; a platform with other capture paths (Windows: in-page capture, or a player
    /// that plays outside the mixer) reports its own.
    func captureStatus(_ deck: DeckID) -> DeckCaptureStatus
    /// Real-time seconds from the moment the player reports a position to the moment that audio enters the deck's tap
    /// ring (the capture path upstream of the engine's own backlog). Negative when the player's clock runs behind its
    /// sound, as it does by the delay of the output device on macOS. Default 0.
    func upstreamLatencySeconds(_ deck: DeckID) -> Double
}

public extension DeckTapSource {
    func captureStatus(_ deck: DeckID) -> DeckCaptureStatus {
        isCapturing(deck) ? DeckCaptureStatus(source: .processTap, mode: .active) : .idle
    }

    func upstreamLatencySeconds(_ deck: DeckID) -> Double { 0 }
}

/// Where a deck's stream audio reaches the mixer from.
public enum DeckCaptureSource: String, Sendable, Equatable, CaseIterable {
    /// Nothing is captured (a local file deck, or no stream).
    case none
    /// The operating system's capture of the player process (macOS process tap, Windows process loopback).
    case processTap
    /// Capture inside the player's web page (Windows WebAudio capture).
    case inPage
    /// The player plays straight to the output device, outside the mixer (Windows Spotify / Apple Music).
    case outsideMixer
}

/// Whether the capture is known to run.
public enum DeckCaptureMode: String, Sendable, Equatable, CaseIterable {
    case unknown
    /// Asked for, not yet delivering audio.
    case pending
    case active
}

public struct DeckCaptureStatus: Sendable, Equatable {
    public var source: DeckCaptureSource
    public var mode: DeckCaptureMode

    public init(source: DeckCaptureSource, mode: DeckCaptureMode) {
        self.source = source
        self.mode = mode
    }

    public static let idle = DeckCaptureStatus(source: .none, mode: .unknown)
}
