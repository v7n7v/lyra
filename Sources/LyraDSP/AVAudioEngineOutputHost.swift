import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import LyraDSPCore

/// One of `DualDeckAudioEngine`'s outputs on the Mac: an `AVAudioEngine` whose `AVAudioSourceNode` pulls 48 kHz
/// stereo Float32 from the engine's render callback into the main mixer. This is the AVAudioEngine code that lived in
/// `DualDeckAudioEngine` before the portable part moved to Core, unchanged.
public final class AVAudioEngineOutputHost: AudioOutputHost, @unchecked Sendable {
    private static let sampleRate: Double = 48000

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var configurationObserver: NSObjectProtocol?

    public init() {}

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    private static var stereoFormat: AVAudioFormat {
        // Force-unwrap is safe: 48 kHz stereo Float32 is always constructible.
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
    }

    public func install(render: @escaping AudioRenderCallback) {
        guard sourceNode == nil else { return }
        let node = AVAudioSourceNode(format: Self.stereoFormat) { _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData,
                  let right = buffers[1].mData else {
                Self.silence(audioBufferList)
                return noErr
            }
            render(Int(frameCount), left.assumingMemoryBound(to: Float.self), right.assumingMemoryBound(to: Float.self))
            #if DEBUG || LYRA_DEV_HOOKS
            if QASilence.isOn { Self.silence(audioBufferList) }
            #endif
            return noErr
        }
        sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: Self.stereoFormat)
        engine.mainMixerNode.outputVolume = 1
    }

    public var isRunning: Bool { engine.isRunning }

    public func start() throws {
        engine.prepare()
        try engine.start()
    }

    public func stop() {
        if engine.isRunning { engine.stop() }
    }

    /// Points the engine's output unit at `id`. `nil` leaves the routing as it is: an engine that was never given a
    /// device follows the system default output.
    public func setDevice(_ id: UInt32?) throws {
        guard let deviceID = id else { return }
        guard let audioUnit = engine.outputNode.audioUnit else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_Uninitialized), userInfo: [
                NSLocalizedDescriptionKey: "DualDeckAudioEngine: output audio unit unavailable"
            ])
        }
        var device = AudioDeviceID(deviceID)
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "DualDeckAudioEngine: setting output device failed (OSStatus \(status))"
            ])
        }
    }

    /// Delivered on the main queue for `AVAudioEngineConfigurationChange` (AVAudioEngine stops itself on a device
    /// configuration change and expects the client to restart it). The observer is added when this is first set.
    public var onInterrupted: (@Sendable () -> Void)? {
        didSet {
            guard configurationObserver == nil else { return }
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                self?.onInterrupted?()
            }
        }
    }

    private static func silence(_ audioBufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }
}

#if DEBUG || LYRA_DEV_HOOKS
/// LYRA_QA_SILENT=1 (test builds only): Lyra plays, meters and mixes as always, but nothing reaches a speaker. Every
/// unattended test run sets it.
public enum QASilence {
    public static let isOn = ProcessInfo.processInfo.environment["LYRA_QA_SILENT"] == "1"
}
#endif
