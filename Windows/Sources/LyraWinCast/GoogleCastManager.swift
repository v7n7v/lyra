import Foundation
import LyraCore
import LyraWinAudio

// Ported from Sources/LyraDSP/GoogleCastManager.swift (Mac), commit 1e54d79. Same public surface and behaviour;
// Bonjour (NWBrowser) is DnsServiceBrowse, NWListener/NWConnection are WinSock + Schannel (see CLyraWinCast).
// Not ported: the DEBUG-only dev hooks (LYRA_CAST_TO auto-cast, LYRA_CAST_LOG).

/// Discovers local Google Cast / Chromecast / Google Home devices via mDNS (`_googlecast._tcp`) and streams the
/// mixed Master Bus over LAN HTTP WAV.
@MainActor
public final class GoogleCastManager: ObservableObject {
    @Published public var devices: [CastDevice] = []
    @Published public var activeDevice: CastDevice? = nil
    @Published public var state: CastConnectionState = .idle
    @Published public var muteLocalSpeakersWhileCasting: Bool = true {
        didSet { applyLocalMute() }
    }
    /// User-chosen names for Cast devices (device ID -> name), kept on this PC only.
    @Published public private(set) var deviceAliases: [String: String] = [:]
    @Published public var lowLatencyTurboMode: Bool = true {
        didSet {
            httpServer?.setTurboMode(lowLatencyTurboMode)
            castSession?.setTurboMode(lowLatencyTurboMode)
        }
    }
    @Published public var localStreamURL: String? = nil

    private weak var engine: (any CastAudioSource)?
    private let discovery: any CastDiscoveryProviding
    private let defaults: UserDefaults
    private var browsing = false
    /// mDNS instance name -> device id, so a goodbye removes the right device.
    private var instanceIDs: [String: String] = [:]
    private var httpServer: CastAudioHTTPServer?
    private var castSession: CastV2Session?
    /// The TV opened Lyra's audio stream / reported PLAYING. Local speakers are muted (if the user
    /// wants that) only once both are true, so a cast that never starts never silences the PC.
    private var streamConnected = false
    private var receiverPlaying = false
    private var watchdog: Task<Void, Never>?
    private var sessionGeneration = 0
    private static let aliasesKey = "lyra.cast.deviceAliases"
    /// Seconds the TV gets to open the stream after the load, and to start playing after opening it.
    private static let connectTimeout: Double = 15
    private static let startTimeout: Double = 15

    /// `defaults`: where device names are kept (the app's "Lyra" preferences suite when nil).
    /// `discovery`: nil = the real mDNS browser.
    public init(defaults: UserDefaults? = nil, discovery: (any CastDiscoveryProviding)? = nil) {
        let store = defaults ?? UserDefaults(suiteName: "Lyra") ?? .standard
        self.defaults = store
        self.discovery = discovery ?? NativeCastDiscovery()
        self.deviceAliases = (store.dictionary(forKey: Self.aliasesKey) as? [String: String]) ?? [:]
    }

    // MARK: - Device names

    /// The name shown for `device`: the user's alias, else the name the device advertises.
    public func displayName(for device: CastDevice) -> String {
        let alias = deviceAliases[device.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? device.name : alias
    }

    /// Renames `device` in Lyra (not on the device itself). An empty name restores the advertised one.
    public func renameDevice(_ device: CastDevice, to name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        var aliases = deviceAliases
        if trimmed.isEmpty || trimmed == device.name { aliases.removeValue(forKey: device.id) } else { aliases[device.id] = trimmed }
        deviceAliases = aliases
        defaults.set(aliases, forKey: Self.aliasesKey)
        if activeDevice?.id == device.id {
            switch state {
            case .casting: state = .casting(displayName(for: device))
            case .connecting: state = .connecting(displayName(for: device))
            default: break
            }
        }
    }

    private func applyLocalMute() {
        guard activeDevice != nil else { return }
        let confirmed = streamConnected && receiverPlaying
        engine?.setCastStreaming(active: true, muteLocalSpeakers: confirmed && muteLocalSpeakersWhileCasting)
    }

    public func attachEngine(_ engine: DualDeckAudioEngine) {
        self.engine = engine
    }

    /// Attaches any audio source (tests use a fake).
    public func attachAudioSource(_ source: any CastAudioSource) {
        self.engine = source
    }

    public func startDiscovery() {
        stopDiscovery()
        if activeDevice == nil {
            state = .discovering
        }
        do {
            try discovery.start { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handleDiscovery(event)
                }
            }
            browsing = true
        } catch {
            if activeDevice == nil {
                state = .error("Cast discovery failed: \(error.localizedDescription)")
            }
        }
    }

    public func stopDiscovery() {
        discovery.stop()
        browsing = false
        instanceIDs.removeAll()
        if activeDevice == nil, case .discovering = state {
            state = .idle
        }
    }

    public func startCasting(to device: CastDevice, trackTitle: String = "Lyra Live Mix") {
        guard let engine else {
            state = .error("Audio engine is not attached.")
            return
        }
        guard let lanIP = Self.localLANIPv4Address() else {
            state = .error("No active Wi-Fi or Ethernet LAN IPv4 address found.")
            return
        }
        startCasting(to: device, trackTitle: trackTitle, source: engine, lanIP: lanIP, sessionFactory: nil)
    }

    /// The body of `startCasting`, with the LAN address and control session injectable for tests.
    func startCasting(
        to device: CastDevice,
        trackTitle: String,
        source engine: any CastAudioSource,
        lanIP: String,
        sessionFactory: ((String) -> CastV2Session)?
    ) {
        stopCasting(preserveDiscoveryState: true)
        let name = displayName(for: device)
        state = .connecting(name)
        activeDevice = device
        streamConnected = false
        receiverPlaying = false
        sessionGeneration += 1
        let generation = sessionGeneration

        // Feed the stream, but keep the PC audible until the TV is confirmed playing (applyLocalMute).
        engine.setCastStreaming(active: true, muteLocalSpeakers: false)

        // Unguessable per-session path: only the Cast device we hand this URL to
        // can open the stream; any other request on the LAN gets a 404.
        let tokenBytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let streamPath = "/\(tokenBytes.map { String(format: "%02x", $0) }.joined())/lyra-live.wav"
        let server = CastAudioHTTPServer(source: engine, lowLatencyTurboMode: lowLatencyTurboMode, streamPath: streamPath)
        server.onStreamOpened = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == generation else { return }
                self.streamConnected = true
                self.updateConfirmedState()
            }
        }
        httpServer = server
        do {
            let port = try server.start(bindAddress: lanIP)
            let urlString = "http://\(lanIP):\(port)\(streamPath)"
            localStreamURL = urlString
            launchCastSession(to: device, streamURL: urlString, trackTitle: trackTitle, sessionFactory: sessionFactory)
        } catch {
            stopCasting()
            state = .error("Cast HTTP stream failed: \(error.localizedDescription)")
        }
    }

    /// Track changes no longer reach the TV: the Default Media Receiver can only change a live stream's
    /// title by re-loading it, which makes the TV reopen the stream (a gap, and with a second
    /// connection briefly reading the same buffer, the TV starved and stuck). The TV keeps showing
    /// the title it was given when casting started.
    public func updateNowPlayingMetadata(title: String, artist: String) {}

    public func resyncLiveEdge() {
        guard activeDevice != nil else { return }
        engine?.flushCastBuffer()
        castSession?.triggerLiveEdgeCatchUp()
    }

    public func stopCasting() {
        stopCasting(preserveDiscoveryState: false)
    }

    private func stopCasting(preserveDiscoveryState: Bool) {
        watchdog?.cancel()
        watchdog = nil
        streamConnected = false
        receiverPlaying = false
        castSession?.stop()
        castSession = nil
        httpServer?.stop()
        httpServer = nil
        engine?.setCastStreaming(active: false, muteLocalSpeakers: false)
        activeDevice = nil
        localStreamURL = nil
        if !preserveDiscoveryState {
            state = browsing ? .discovering : .idle
        }
    }

    private func launchCastSession(
        to device: CastDevice,
        streamURL: String,
        trackTitle: String,
        sessionFactory: ((String) -> CastV2Session)?
    ) {
        let title = trackTitle.isEmpty ? "Lyra Live Mix" : trackTitle
        let session = sessionFactory?(streamURL) ?? CastV2Session(
            host: device.host,
            port: device.port,
            streamURL: streamURL,
            title: title,
            artist: "Lyra",
            lowLatencyTurboMode: lowLatencyTurboMode,
            source: engine
        )
        let generation = sessionGeneration
        session.onStateChange = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.activeDevice?.id == device.id, self.sessionGeneration == generation else { return }
                let name = self.displayName(for: device)
                switch newState {
                case .loaded:
                    self.state = .connecting(name)
                case .playing:
                    self.receiverPlaying = true
                    self.updateConfirmedState()
                case .failed(let message):
                    self.stopCasting()
                    self.state = .error(message)
                case .ended(let message):
                    self.stopCasting()
                    self.state = .error(message.replacingOccurrences(of: "{device}", with: name))
                case .closed:
                    self.stopCasting()
                }
            }
        }
        castSession = session
        if sessionFactory == nil { session.start() }
        armWatchdog(device: device, generation: generation)
    }

    /// Both halves confirmed (the TV opened the stream and reports PLAYING): now it is really casting.
    private func updateConfirmedState() {
        guard let device = activeDevice else { return }
        applyLocalMute()
        if streamConnected && receiverPlaying {
            state = .casting(displayName(for: device))
        }
    }

    /// Fails the cast with a clear reason when the TV never opens the stream or never starts playing it,
    /// instead of leaving the TV stuck and the PC muted.
    private func armWatchdog(device: CastDevice, generation: Int) {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.connectTimeout))
            guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return }
            let name = self.displayName(for: device)
            if !self.streamConnected {
                self.stopCasting()
                self.state = .error("\(name) didn't connect to Lyra's audio stream. Make sure the TV and this PC are on the same network, then try again.")
                return
            }
            try? await Task.sleep(for: .seconds(Self.startTimeout))
            guard !Task.isCancelled, self.sessionGeneration == generation else { return }
            if !self.receiverPlaying {
                self.stopCasting()
                self.state = .error("\(name) received Lyra's stream but didn't start playing. Try casting again.")
            }
        }
    }

    // MARK: - Discovery events

    func handleDiscovery(_ event: CastDiscoveryEvent) {
        guard browsing else { return }
        switch event {
        case .added(let instance, let device):
            instanceIDs[instance] = device.id
            if let idx = devices.firstIndex(where: { $0.id == device.id }) {
                if devices[idx] != device { devices[idx] = device }
            } else {
                devices.append(device)
                devices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        case .removed(let instance):
            guard let id = instanceIDs.removeValue(forKey: instance) else { return }
            if !instanceIDs.values.contains(id) { devices.removeAll { $0.id == id } }
        case .failed(let message):
            if activeDevice == nil { state = .error("Cast discovery failed: \(message)") }
        }
    }

    /// The IPv4 address of the active LAN interface (nil when offline).
    public nonisolated static func localLANIPv4Address() -> String? {
        CastNetwork.localLANIPv4Address()
    }
}
