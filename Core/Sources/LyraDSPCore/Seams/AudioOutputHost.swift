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
}
