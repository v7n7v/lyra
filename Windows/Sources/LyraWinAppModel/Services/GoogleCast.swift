import Foundation
import LyraCore
import LyraDSP

// Google Cast (phase P4). LyraDSP's GoogleCastManager is Network.framework based and is excluded from the
// Windows build, so this module carries the same public surface as a no-op stand-in. When Cast is ported
// into LyraDSP for Windows, delete this file (the names are deliberately the Mac's).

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

@MainActor
public final class GoogleCastManager: ObservableObject {
    @Published public var devices: [CastDevice] = []
    @Published public var activeDevice: CastDevice? = nil
    @Published public var state: CastConnectionState = .idle
    @Published public var muteLocalSpeakersWhileCasting: Bool = true
    @Published public private(set) var deviceAliases: [String: String] = [:]
    @Published public var lowLatencyTurboMode: Bool = true
    @Published public var localStreamURL: String? = nil

    public init() {}

    public func displayName(for device: CastDevice) -> String {
        let alias = deviceAliases[device.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? device.name : alias
    }

    public func renameDevice(_ device: CastDevice, to name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if trimmed.isEmpty || trimmed == device.name { deviceAliases.removeValue(forKey: device.id) } else { deviceAliases[device.id] = trimmed }
    }

    public func attachEngine(_ engine: DualDeckAudioEngine) {}
    public func startDiscovery() {}
    public func stopDiscovery() {}
    public func startCasting(to device: CastDevice, trackTitle: String = "Lyra Live Mix") {
        state = .error("Casting is not available yet on Windows")
    }
    public func updateNowPlayingMetadata(title: String, artist: String) {}
    public func resyncLiveEdge() {}
    public func stopCasting() {}
}
