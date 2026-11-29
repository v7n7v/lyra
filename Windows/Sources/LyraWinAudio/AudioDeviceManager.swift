#if os(Windows)
import Foundation
import WinSDK
import CLyraWinAudio
import LyraCore
import LyraDSPCore

// The Windows `AudioDeviceManager`: the same public API as the Mac package's. Output devices come from the WASAPI
// endpoint list in the C audio layer, each with a stable number (`AudioDeviceRegistry`) because Core's engine routes
// to devices by a `UInt32` (an `AudioDeviceID` on the Mac, the registry number here).

/// A CoreAudio-shaped alias, so the Windows app reads like the Mac app: the number the engine routes by.
public typealias AudioDeviceID = UInt32
/// On Windows a process "object" is its PID (a loopback tap is keyed by PID).
public typealias AudioObjectID = UInt32
public let kAudioObjectUnknown: AudioObjectID = 0

/// An output device as the settings list shows it (the Mac package declares the same shape).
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

/// Process-wide map between WASAPI endpoint ID strings and the numeric `AudioDeviceID`s the engine API uses.
/// A number is derived from the endpoint ID (FNV-1a, probing on a collision), so it is the same on every run.
final class AudioDeviceRegistry: @unchecked Sendable {
    static let shared = AudioDeviceRegistry()

    private let lock = NSLock()
    private var idForEndpoint: [String: AudioDeviceID] = [:]
    private var endpointForID: [AudioDeviceID: String] = [:]

    func deviceID(forEndpoint endpoint: String) -> AudioDeviceID {
        lock.lock()
        defer { lock.unlock() }
        if let existing = idForEndpoint[endpoint] { return existing }
        var hash: UInt32 = 2_166_136_261
        for byte in endpoint.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        var candidate = hash
        while candidate == 0 || endpointForID[candidate] != nil { candidate &+= 1 }
        idForEndpoint[endpoint] = candidate
        endpointForID[candidate] = endpoint
        return candidate
    }

    func endpoint(forDeviceID id: AudioDeviceID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return endpointForID[id]
    }
}

public enum AudioDeviceManager {

    // MARK: - Output devices

    private struct Endpoint {
        var id: String
        var name: String
        var isDefault: Bool
        /// The endpoint's shared-mode mix format (stereo at 48 kHz when it could not be read).
        var channels: Int
        var sampleRate: Double
    }

    private static func endpoints() -> [Endpoint] {
        let count = lyra_device_count()
        guard count > 0 else { return [] }
        var result: [Endpoint] = []
        for index in 0..<count {
            var idBuffer = [CChar](repeating: 0, count: 512)
            var nameBuffer = [CChar](repeating: 0, count: 512)
            var isDefault: Int32 = 0
            guard lyra_device_info(index, &idBuffer, 512, &nameBuffer, 512, &isDefault) == 0 else { continue }
            let id = idBuffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            let name = nameBuffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            var channels: Int32 = 0
            var rate: Int32 = 0
            let known = lyra_device_format(index, &channels, &rate) == 0 && channels > 0 && rate > 0
            result.append(Endpoint(id: id, name: name, isDefault: isDefault != 0,
                                   channels: known ? Int(channels) : 2, sampleRate: known ? Double(rate) : 48_000))
        }
        return result
    }

    /// All active render endpoints (WASAPI), each with a stable `AudioDeviceID` from the registry.
    public static func outputDevices() -> [AudioDeviceInfo] {
        endpoints().map { endpoint in
            AudioDeviceInfo(
                id: AudioDeviceRegistry.shared.deviceID(forEndpoint: endpoint.id),
                uid: endpoint.id,
                name: endpoint.name.isEmpty ? "Unknown Device" : endpoint.name,
                outputChannels: endpoint.channels,
                sampleRate: endpoint.sampleRate
            )
        }
    }

    /// The default console render endpoint, or `nil` if there is none.
    public static func defaultOutputDeviceID() -> AudioDeviceID? {
        guard let endpoint = endpoints().first(where: { $0.isDefault }) else { return nil }
        return AudioDeviceRegistry.shared.deviceID(forEndpoint: endpoint.id)
    }

    /// The endpoint ID string behind an `AudioDeviceID` handed out by `outputDevices()` (what the output
    /// engine passes to the C layer); `nil` for an unknown number.
    static func endpointID(for deviceID: AudioDeviceID) -> String? {
        AudioDeviceRegistry.shared.endpoint(forDeviceID: deviceID)
    }

    // MARK: - Audio process objects (P2)

    // P2: on Windows a loopback tap targets a PID, so a process "object ID" is just the PID.

    /// PIDs as `AudioObjectID`s, in order (a Windows loopback tap is keyed by PID).
    public static func processObjectIDs(forPIDs pids: [Int32]) -> [AudioObjectID] {
        pids.compactMap { $0 > 0 ? AudioObjectID($0) : nil }
    }

    // P2: enumerating audio sessions per process arrives with the loopback capture.
    public static func allAudioProcessPIDs() -> [(objectID: AudioObjectID, pid: Int32, bundleID: String)] { [] }

    // P2: WebKit does not exist on Windows; the WebView2 helper's process tree is found by PID instead.
    public static func webKitGPUProcesses() -> [AudioProcessInfo] { [] }

    public static func runningWebKitGPUProcesses() -> [AudioProcessInfo] { [] }

    /// `true` while the process with this PID (`objectID`) is still running.
    public static func isProcessObjectAlive(_ objectID: AudioObjectID) -> Bool {
        guard objectID != kAudioObjectUnknown else { return false }
        // A process that cannot be opened because access is denied (a protected or elevated process) still
        // exists; one that has exited but is still referenced reports its exit code.
        guard objectID <= AudioObjectID(Int32.max) else { return false }
        return ProcessTree.isProcessAlive(Int32(objectID))
    }
}
#endif
