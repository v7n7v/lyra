import CoreAudio
import Foundation
import LyraCore
import LyraDSPCore
import Synchronization

/// The silent scanner's ear: everything one process plays, with the time it was played, and never through the
/// speakers.
///
/// Unlike a deck's tap (`ProcessTapCapture`, `.mutedWhenTapped`), this one mutes the process for as long as it
/// exists, whether or not anyone reads it. Start it before the process makes a sound and stop it only once the
/// process is quiet again.
///
/// `start`, `stop` and `read` belong to one thread; the audio thread only writes to the two rings.
public final class ScanTap: @unchecked Sendable {
    /// One callback of the audio device: `frames` frames, the first played at `host` (Mach ticks).
    private struct Stamp { var host: UInt64; var frames: Int }

    /// Lock-free queue of stamps, one writer (audio thread) and one reader.
    private final class StampQueue: @unchecked Sendable {
        static let capacity = 4096
        let slots = UnsafeMutablePointer<Stamp>.allocate(capacity: capacity)
        let written = Atomic<Int>(0), taken = Atomic<Int>(0)
        init() { slots.initialize(repeating: Stamp(host: 0, frames: 0), count: Self.capacity) }
        deinit { slots.deallocate() }

        var hasRoom: Bool { written.load(ordering: .relaxed) - taken.load(ordering: .acquiring) < Self.capacity }
        func put(_ stamp: Stamp) {
            let w = written.load(ordering: .relaxed)
            slots[w % Self.capacity] = stamp
            written.store(w + 1, ordering: .releasing)
        }
        func take() -> Stamp? {
            let t = taken.load(ordering: .relaxed)
            guard t < written.load(ordering: .acquiring) else { return nil }
            let stamp = slots[t % Self.capacity]
            taken.store(t + 1, ordering: .releasing)
            return stamp
        }
    }

    /// Ten seconds at 48 kHz: the reader comes by many times a second.
    private let ring = SPSCRingBuffer(capacityFrames: 1 << 19)
    private let stamps = StampQueue()
    private static let scratchFrames = 16_384
    private let scratch: UnsafeMutablePointer<Float>
    private var readBuffer = [Float]()

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioDeviceID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    /// Frames per second of what `read` returns.
    public private(set) var sampleRate: Double = 48_000

    public init() {
        scratch = .allocate(capacity: Self.scratchFrames * 2)
        scratch.initialize(repeating: 0, count: Self.scratchFrames * 2)
    }

    deinit {
        stop()
        scratch.deallocate()
    }

    public var isRunning: Bool { ioProc != nil }

    /// Mutes the process at the speakers and starts listening to it.
    public func start(processObject: AudioObjectID) throws {
        stop()
        let description = CATapDescription(stereoMixdownOfProcesses: [processObject])
        description.muteBehavior = .muted
        description.isPrivate = true
        description.isExclusive = false
        description.name = "Lyra Tap Scan"   // devices named "Lyra Tap…" never show in the output pickers
        description.uuid = UUID()
        do {
            try check(AudioHardwareCreateProcessTap(description, &tap), "create the tap")
            var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "read the tap's format")
            guard format.mSampleRate >= 8000 else { throw failure(kAudioHardwareUnspecifiedError, "read the tap's format") }
            sampleRate = format.mSampleRate

            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Lyra Tap Scan",
                kAudioAggregateDeviceUIDKey: "app.lyra.tap.scan.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                   kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "create the capture device")

            let ring = ring, stamps = stamps, scratch = scratch
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, nil) { _, input, time, _, _ in
                Self.capture(input, at: time.pointee.mHostTime, ring: ring, stamps: stamps, scratch: scratch)
            }, "install the callback")
            try check(AudioDeviceStart(device, ioProc), "start the capture device")
        } catch {
            stop()
            throw error
        }
    }

    /// Stops listening. The process can be heard again from here on: silence it first.
    public func stop() {
        if device != kAudioObjectUnknown {
            if let ioProc {
                AudioDeviceStop(device, ioProc)
                AudioDeviceDestroyIOProcID(device, ioProc)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        ioProc = nil
        device = AudioDeviceID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        read { _, _ in }
    }

    /// Hands over what was heard since the last call: interleaved stereo and when its first frame was played
    /// (seconds on `hostSeconds()`'s clock).
    public func read(_ body: (UnsafeBufferPointer<Float>, Double) -> Void) {
        while let stamp = stamps.take() {
            if readBuffer.count < stamp.frames * 2 { readBuffer = [Float](repeating: 0, count: stamp.frames * 2) }
            readBuffer.withUnsafeMutableBufferPointer { buffer in
                let got = ring.readInterleaved(into: buffer.baseAddress!, frameCount: stamp.frames)
                guard got == stamp.frames else { return }
                body(UnsafeBufferPointer(rebasing: buffer[..<(got * 2)]), Self.seconds(stamp.host))
            }
        }
    }

    /// The loudest sample heard since the last `read` (which this replaces).
    public func readPeak() -> Float {
        var peak: Float = 0
        read { samples, _ in for sample in samples { peak = max(peak, abs(sample)) } }
        return peak
    }

    /// Now, in seconds of the clock the stamps use (it stands still while the Mac sleeps).
    public static func hostSeconds() -> Double { seconds(mach_absolute_time()) }

    private static func seconds(_ host: UInt64) -> Double { Double(AudioConvertHostTimeToNanos(host)) / 1e9 }

    // MARK: Audio thread

    private static func capture(_ input: UnsafePointer<AudioBufferList>, at host: UInt64, ring: SPSCRingBuffer, stamps: StampQueue,
                                scratch: UnsafeMutablePointer<Float>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let data = first.mData, first.mNumberChannels > 0 else { return }
        let left = data.assumingMemoryBound(to: Float.self)
        let channels = Int(first.mNumberChannels)
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        // A reader that fell this far behind has lost its place anyway: drop the whole callback, never a part of it.
        guard frames > 0, frames <= scratchFrames, stamps.hasRoom, ring.capacityFrames - ring.availableToReadFrames >= frames else { return }
        if buffers.count == 1, channels == 2 {
            ring.writeInterleaved(left, frameCount: frames)
        } else {
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            for i in 0..<frames {
                scratch[2 * i] = left[i * channels]
                scratch[2 * i + 1] = right?[i] ?? left[i * channels + (channels > 1 ? 1 : 0)]
            }
            ring.writeInterleaved(scratch, frameCount: frames)
        }
        stamps.put(Stamp(host: host, frames: frames))
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw failure(status, step) }
    }

    private func failure(_ status: OSStatus, _ step: String) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "ScanTap: could not \(step) (OSStatus \(status))"])
    }
}
