import Foundation
import CoreAudio
import LyraCore

/// Describes a macOS CoreAudio output device for Master or Headphone Cue routing.
public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let outputChannels: Int
    public let sampleRate: Double

    public init(id: AudioDeviceID, uid: String, name: String, outputChannels: Int, sampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.outputChannels = outputChannels
        self.sampleRate = sampleRate
    }
}

public struct AudioProcessInfo: Sendable, Equatable, Hashable {
    public let objectID: AudioObjectID
    public let pid: Int32
    public let bundleID: String
    public let isRunningOutput: Bool

    public init(objectID: AudioObjectID, pid: Int32, bundleID: String, isRunningOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningOutput = isRunningOutput
    }
}

/// CoreAudio hardware enumeration and audio-process object lookup.
///
/// All entry points are synchronous HAL queries intended for control-thread
/// use (device pickers, tap setup), never for a real-time audio thread.
public enum AudioDeviceManager {

    // MARK: - Output devices

    /// All CoreAudio devices with at least one output channel.
    ///
    /// Private aggregate devices created by Lyra itself (their name
    /// starts with `"Lyra Tap"`) are skipped so a tap aggregate can
    /// never be picked as a Master/Cue output and feed back into itself.
    public static func outputDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize
        ) == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs
        ) == noErr else { return [] }

        var result: [AudioDeviceInfo] = []
        result.reserveCapacity(deviceIDs.count)
        for deviceID in deviceIDs where deviceID != kAudioObjectUnknown {
            let channels = outputChannelCount(of: deviceID)
            guard channels > 0 else { continue }
            let name = stringProperty(deviceID, kAudioDevicePropertyDeviceNameCFString) ?? "Unknown Device"
            if name.hasPrefix("Lyra Tap") { continue }
            let uid = stringProperty(deviceID, kAudioDevicePropertyDeviceUID) ?? ""
            let sampleRate = float64Property(deviceID, kAudioDevicePropertyNominalSampleRate) ?? 0
            result.append(AudioDeviceInfo(
                id: deviceID,
                uid: uid,
                name: name,
                outputChannels: channels,
                sampleRate: sampleRate
            ))
        }
        return result
    }

    /// The system default output device, or `nil` if none is set/available.
    public static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    /// The output the system plays through now: what it is, how fast it runs, and how long a sound takes from an app
    /// to the ear (a quarter of a second on Bluetooth headphones, a few milliseconds on wired ones).
    public struct OutputTiming: Equatable, Sendable {
        public var uid: String
        public var sampleRate: Double
        public var latencySeconds: Double
    }

    public static func defaultOutputTiming() -> OutputTiming? {
        defaultOutputDeviceID().flatMap(outputTiming(of:))
    }

    public static func outputTiming(of device: AudioDeviceID) -> OutputTiming? {
        guard let rate = float64Property(device, kAudioDevicePropertyNominalSampleRate), rate > 0 else { return nil }
        let output = kAudioObjectPropertyScopeOutput
        var frames = Double(uint32Property(device, kAudioDevicePropertyLatency, scope: output) ?? 0)
            + Double(uint32Property(device, kAudioDevicePropertySafetyOffset, scope: output) ?? 0)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: output,
                                                 mElement: kAudioObjectPropertyElementMain)
        var stream = AudioStreamID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioStreamID>.size)
        // Only the first stream is asked for: the others of a device have the same delay.
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &stream) == noErr, stream != kAudioObjectUnknown {
            frames += Double(uint32Property(stream, kAudioStreamPropertyLatency) ?? 0)
        }
        return OutputTiming(uid: stringProperty(device, kAudioDevicePropertyDeviceUID) ?? "\(device)", sampleRate: rate,
                            latencySeconds: frames / rate)
    }

    // MARK: - Audio process objects

    /// Maps PIDs to their CoreAudio Process `AudioObjectID`s.
    ///
    /// Queries `kAudioHardwarePropertyProcessObjectList` for every process
    /// object, then reads `kAudioProcessPropertyPID` on each one. Results are
    /// returned in the order of `pids`, with unknown PIDs omitted.
    public static func processObjectIDs(forPIDs pids: [Int32]) -> [AudioObjectID] {
        guard !pids.isEmpty else { return [] }
        var byPID: [Int32: AudioObjectID] = [:]
        for entry in allAudioProcesses(includeBundleID: false) {
            byPID[entry.pid] = entry.objectID
        }
        return pids.compactMap { byPID[$0] }
    }

    /// Diagnostic helper: every CoreAudio audio process with its PID and
    /// bundle ID (empty string when the HAL does not report one).
    public static func allAudioProcessPIDs() -> [(objectID: AudioObjectID, pid: Int32, bundleID: String)] {
        allAudioProcesses(includeBundleID: true).map {
            (objectID: $0.objectID, pid: $0.pid, bundleID: $0.bundleID ?? "")
        }
    }

    /// Queries CoreAudio for all `com.apple.WebKit.GPU` XPC audio processes.
    public static func webKitGPUProcesses() -> [AudioProcessInfo] {
        allAudioProcesses(includeBundleID: true, includeRunningOutput: true).compactMap { entry in
            guard entry.bundleID == "com.apple.WebKit.GPU" else { return nil }
            return AudioProcessInfo(
                objectID: entry.objectID,
                pid: entry.pid,
                bundleID: entry.bundleID ?? "",
                isRunningOutput: entry.isRunningOutput
            )
        }
    }

    /// Queries CoreAudio for `com.apple.WebKit.GPU` audio processes currently
    /// producing audio output (`kAudioProcessPropertyIsRunningOutput != 0`).
    public static func runningWebKitGPUProcesses() -> [AudioProcessInfo] {
        webKitGPUProcesses().filter { $0.isRunningOutput }
    }

    /// Returns `true` if `objectID` is still present in `kAudioHardwarePropertyProcessObjectList`.
    public static func isProcessObjectAlive(_ objectID: AudioObjectID) -> Bool {
        guard objectID != AudioObjectID(kAudioObjectUnknown) else { return false }
        return processObjectList().contains(objectID)
    }

    // MARK: - Process list plumbing

    private struct ProcessEntry {
        var objectID: AudioObjectID
        var pid: Int32
        var bundleID: String?
        var isRunningOutput: Bool
    }

    private static func processObjectList() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize
        ) == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &objectIDs
        ) == noErr else { return [] }
        return objectIDs
    }

    private static func allAudioProcesses(
        includeBundleID: Bool,
        includeRunningOutput: Bool = false
    ) -> [ProcessEntry] {
        let objectIDs = processObjectList()
        var entries: [ProcessEntry] = []
        entries.reserveCapacity(objectIDs.count)
        for objectID in objectIDs where objectID != kAudioObjectUnknown {
            guard let pid = int32Property(objectID, kAudioProcessPropertyPID) else { continue }
            let running = includeRunningOutput
                ? ((uint32Property(objectID, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0)
                : false
            entries.append(ProcessEntry(
                objectID: objectID,
                pid: pid,
                bundleID: includeBundleID
                    ? stringProperty(objectID, kAudioProcessPropertyBundleID)
                    : nil,
                isRunningOutput: running
            ))
        }
        return entries
    }

    // MARK: - Typed property readers

    private static func outputChannelCount(of deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, raw) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self)
        )
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, $0)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    private static func int32Property(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Int32 = 0
        var dataSize = UInt32(MemoryLayout<Int32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func uint32Property(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func float64Property(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Float64 = 0
        var dataSize = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }
}
