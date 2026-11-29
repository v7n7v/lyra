#if os(Windows)
import Foundation
import CLyraWinAudio
import LyraCore
import LyraDSPCore

/// A snapshot of the helper's in-page capture stream as the app's reader sees it (Windows diagnostics).
public struct DeckAudioStreamStatus: Sendable, Equatable {
    public var attached: Bool
    /// 0 none, 1 in-page capture live, 2 DRM (protected media: element plays directly), 3 tap unavailable.
    public var mode: UInt32
    public var helperReportsPlaying: Bool
    public var directAudioRouted: Bool
    /// The page AudioContext's rate before the helper resampled to 48 kHz (0 until known).
    public var sourceRate: UInt32
    public var detail: UInt32
    public var tapSources: UInt32
    public var millisecondsSinceAdvance: UInt32
    public var framesRead: UInt64
    public var framesDelivered: UInt64
    public var overruns: UInt64

    init(reader: OpaquePointer) {
        var raw = lyra_deckaudio_status()
        lyra_deckaudio_reader_status(reader, &raw)
        attached = raw.attached != 0
        mode = raw.mode
        helperReportsPlaying = raw.flags & 1 != 0
        directAudioRouted = raw.flags & 2 != 0
        sourceRate = raw.source_rate
        detail = raw.detail
        tapSources = raw.tap_sources
        millisecondsSinceAdvance = raw.ms_since_advance
        framesRead = raw.frames_read
        framesDelivered = raw.frames_delivered
        overruns = raw.overruns
    }
}

/// Reads a deck's in-page capture stream (`Local\Lyra-DeckAudio-<A|B>-<appPID>`) into a ring, on its own.
/// `ProcessTapCapture` does this itself; this class exists for tests and diagnostics that want the stream
/// without the loopback fallback.
public final class DeckAudioStreamReader: @unchecked Sendable {
    public let ring: SPSCRingBuffer
    private var reader: OpaquePointer?
    private var ref: Unmanaged<SPSCRingBuffer>?

    public init?(deck: DeckID, appPID: Int32 = ProcessInfo.processInfo.processIdentifier, ring: SPSCRingBuffer) {
        self.ring = ring
        let ref = Unmanaged.passRetained(ring)
        var name = [CChar](repeating: 0, count: 128)
        lyra_deckaudio_mapping_name(deck == .b ? 66 : 65, UInt32(appPID), &name, Int32(name.count))
        guard let reader = lyra_deckaudio_reader_start(name, { context, samples, frames in
            guard let context, let samples else { return }
            _ = Unmanaged<SPSCRingBuffer>.fromOpaque(context).takeUnretainedValue().writeInterleaved(samples, frameCount: Int(frames))
        }, ref.toOpaque()) else {
            ref.release()
            return nil
        }
        self.reader = reader
        self.ref = ref
    }

    deinit { stop() }

    /// Delivery into the ring starts from the newest data; off, the reader only tracks status.
    public func setEnabled(_ enabled: Bool) {
        if let reader { lyra_deckaudio_reader_set_enabled(reader, enabled ? 1 : 0) }
    }

    public var status: DeckAudioStreamStatus? {
        reader.map { DeckAudioStreamStatus(reader: $0) }
    }

    public func stop() {
        if let reader { lyra_deckaudio_reader_stop(reader) }
        reader = nil
        ref?.release()
        ref = nil
    }
}

/// The active render endpoints (diagnostics): friendly names and which one is the default.
public enum RenderEndpoints {
    public static func list() -> [(name: String, isDefault: Bool)] {
        let count = lyra_device_count()
        guard count > 0 else { return [] }
        var out: [(String, Bool)] = []
        for i in 0..<count {
            var id = [CChar](repeating: 0, count: 512)
            var name = [CChar](repeating: 0, count: 256)
            var isDefault: Int32 = 0
            if lyra_device_info(i, &id, Int32(id.count), &name, Int32(name.count), &isDefault) == 0 {
                out.append((String(cString: name), isDefault != 0))
            }
        }
        return out
    }
}

/// A plain WASAPI loopback of the default render endpoint: what the speakers play. Tests use it as the
/// independent witness that a tone does (or does not) reach the speakers.
public final class EndpointLoopbackProbe: @unchecked Sendable {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var peak: Float = 0
        var sumSquares: Double = 0
        var frames: Int = 0
        var crossings = 0
        var previousLeft: Float = 0
        var leftFrames = 0
    }
    private let box = Box()
    private var loopback: OpaquePointer?
    private var ref: Unmanaged<Box>?

    public init?() {
        let ref = Unmanaged.passRetained(box)
        var hr: Int32 = 0
        guard let loopback = lyra_endpoint_loopback_start({ context, samples, frames in
            guard let context, let samples else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            var peak: Float = 0
            var sum = 0.0
            var crossings = 0
            box.lock.lock()
            var previous = box.previousLeft
            box.lock.unlock()
            for f in 0..<Int(frames) {
                let l = samples[f * 2]
                if previous <= 0 && l > 0 { crossings += 1 }
                previous = l
            }
            for i in 0..<Int(frames) * 2 {
                let v = samples[i]
                peak = max(peak, abs(v))
                sum += Double(v) * Double(v)
            }
            box.lock.lock()
            box.peak = max(box.peak, peak)
            box.sumSquares += sum
            box.frames += Int(frames) * 2
            box.crossings += crossings
            box.previousLeft = previous
            box.leftFrames += Int(frames)
            box.lock.unlock()
        }, ref.toOpaque(), &hr) else {
            ref.release()
            return nil
        }
        self.loopback = loopback
        self.ref = ref
    }

    deinit { stop() }

    /// Peak and RMS (over both channels) of everything the endpoint played since the last `reset()`.
    public var level: (peak: Float, rms: Double, hz: Double) {
        box.lock.lock()
        defer { box.lock.unlock() }
        return (box.peak, box.frames > 0 ? (box.sumSquares / Double(box.frames)).squareRoot() : 0,
                box.leftFrames > 0 ? Double(box.crossings) * 48_000 / Double(box.leftFrames) : 0)
    }

    public func reset() {
        box.lock.lock()
        box.peak = 0; box.sumSquares = 0; box.frames = 0; box.crossings = 0; box.leftFrames = 0
        box.lock.unlock()
    }

    public func stop() {
        if let loopback { lyra_loopback_stop(loopback) }
        loopback = nil
        ref?.release()
        ref = nil
    }
}
#endif
