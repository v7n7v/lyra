import Foundation
import LyraWinAudio

// The Mac's public Cast types (Sources/LyraDSP/GoogleCastManager.swift), unchanged.

public struct CastDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let model: String
    public let host: String
    public let port: UInt16

    public init(id: String, name: String, model: String, host: String, port: UInt16) {
        self.id = id
        self.name = name
        self.model = model
        self.host = host
        self.port = port
    }
}

public enum CastConnectionState: Equatable, Sendable {
    case idle
    case discovering
    case connecting(String)
    case casting(String)
    case error(String)
}

/// What the cast stream needs from the audio engine (`DualDeckAudioEngine`): the master-mix ring and the switch
/// that feeds it. A protocol so the stream server can be tested against a fake source.
public protocol CastAudioSource: AnyObject {
    func setCastStreaming(active: Bool, muteLocalSpeakers: Bool)
    func flushCastBuffer()
    /// Reads up to `frameCount` interleaved stereo frames of the master mix; returns the frames read.
    @discardableResult
    func readCastInterleaved(into ptr: UnsafeMutablePointer<Float>, frameCount: Int) -> Int
}

extension DualDeckAudioEngine: CastAudioSource {}

/// Discovery of Cast devices on the LAN.
public enum CastDiscoveryEvent: Sendable {
    /// A device appeared or changed (`instance` is the mDNS service instance name).
    case added(instance: String, device: CastDevice)
    case removed(instance: String)
    case failed(String)
}

public protocol CastDiscoveryProviding: AnyObject, Sendable {
    /// Starts browsing; events arrive on any thread. Throws when the OS refuses.
    func start(_ handler: @escaping @Sendable (CastDiscoveryEvent) -> Void) throws
    func stop()
}

/// Finds nothing (tests, and machines without mDNS).
public final class NullCastDiscovery: CastDiscoveryProviding {
    public init() {}
    public func start(_ handler: @escaping @Sendable (CastDiscoveryEvent) -> Void) throws {}
    public func stop() {}
}
