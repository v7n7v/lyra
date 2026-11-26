import Foundation
import Combine
import Network
import Security
import Darwin
import LyraCore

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

/// Wire-format framing and WAV header helpers for Google Cast V2 over TLS.
public enum CastV2Codec: Sendable {
    public static func encodeCastMessage(
        sourceID: String,
        destinationID: String,
        namespace: String,
        payloadUTF8: String
    ) -> Data {
        var body = Data()
        // Field 1: protocol_version = CASTV2_1_0 (0), varint
        body.append(0x08)
        body.append(0x00)
        // Field 2: source_id (string)
        appendStringField(tag: 0x12, value: sourceID, to: &body)
        // Field 3: destination_id (string)
        appendStringField(tag: 0x1A, value: destinationID, to: &body)
        // Field 4: namespace (string)
        appendStringField(tag: 0x22, value: namespace, to: &body)
        // Field 5: payload_type = STRING (0), varint
        body.append(0x28)
        body.append(0x00)
        // Field 6: payload_utf8 (string)
        appendStringField(tag: 0x32, value: payloadUTF8, to: &body)

        var frame = Data(capacity: 4 + body.count)
        var bigLen = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &bigLen) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }

    public static func decodeCastMessagePayload(_ body: Data) -> (
        namespace: String,
        sourceID: String,
        destinationID: String,
        payloadUTF8: String
    )? {
        var offset = 0
        var namespace = ""
        var sourceID = ""
        var destinationID = ""
        var payloadUTF8 = ""

        while offset < body.count {
            guard let tag = readVarint(body, offset: &offset) else { return nil }
            let fieldNumber = tag >> 3
            let wireType = tag & 0x07

            switch wireType {
            case 0: // varint
                guard readVarint(body, offset: &offset) != nil else { return nil }
            case 2: // length-delimited
                guard let len = readVarint(body, offset: &offset) else { return nil }
                let byteCount = Int(len)
                guard byteCount >= 0, offset + byteCount <= body.count else { return nil }
                let slice = body.subdata(in: offset..<(offset + byteCount))
                offset += byteCount
                let str = String(data: slice, encoding: .utf8) ?? ""
                switch fieldNumber {
                case 2: sourceID = str
                case 3: destinationID = str
                case 4: namespace = str
                case 6: payloadUTF8 = str
                default: break
                }
            case 1: // 64-bit
                guard offset + 8 <= body.count else { return nil }
                offset += 8
            case 5: // 32-bit
                guard offset + 4 <= body.count else { return nil }
                offset += 4
            default:
                return nil
            }
        }

        guard !namespace.isEmpty || !payloadUTF8.isEmpty else { return nil }
        return (namespace: namespace, sourceID: sourceID, destinationID: destinationID, payloadUTF8: payloadUTF8)
    }

    /// 44-byte RIFF/WAVE PCM16 header with `0xFFFFFFFF` streaming chunk sizes.
    public static func streamingWAVHeader(sampleRate: UInt32 = 48000, channels: UInt16 = 2) -> Data {
        var data = Data(capacity: 44)
        let bitsPerSample: UInt16 = 16
        let blockAlign: UInt16 = channels &* (bitsPerSample / 8)
        let byteRate: UInt32 = sampleRate &* UInt32(blockAlign)
        let unknownSize = UInt32(0xFFFFFFFF).littleEndian

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(unknownSize, to: &data)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16), to: &data)                   // PCM fmt chunk size
        appendLE(UInt16(1), to: &data)                    // AudioFormat = 1 (PCM)
        appendLE(channels, to: &data)
        appendLE(sampleRate, to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(bitsPerSample, to: &data)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(unknownSize, to: &data)
        return data
    }

    private static func appendStringField(tag: UInt8, value: String, to data: inout Data) {
        let utf8 = Data(value.utf8)
        data.append(tag)
        appendVarint(UInt64(utf8.count), to: &data)
        data.append(utf8)
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var v = value
        while true {
            if v < 0x80 {
                data.append(UInt8(v))
                return
            }
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
    }

    private static func readVarint(_ data: Data, offset: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < data.count {
            let byte = data[offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Discovers local Google Cast / Chromecast / Google Home devices via Bonjour
/// (`_googlecast._tcp`) and streams the mixed Master Bus over LAN HTTP WAV.
@MainActor
public final class GoogleCastManager: ObservableObject {
    @Published public var devices: [CastDevice] = []
    @Published public var activeDevice: CastDevice? = nil
    @Published public var state: CastConnectionState = .idle
    @Published public var muteLocalSpeakersWhileCasting: Bool = true {
        didSet {
            if activeDevice != nil {
                engine?.setCastStreaming(active: true, muteLocalSpeakers: muteLocalSpeakersWhileCasting)
            }
        }
    }
    @Published public var lowLatencyTurboMode: Bool = true {
        didSet {
            httpServer?.setTurboMode(lowLatencyTurboMode)
            castSession?.setTurboMode(lowLatencyTurboMode)
        }
    }
    @Published public var localStreamURL: String? = nil

    private weak var engine: DualDeckAudioEngine?
    private let browserQueue = DispatchQueue(label: "app.lyra.cast.browser")
    private var browser: NWBrowser?
    private var endpointProbes: [String: NWConnection] = [:]
    private var httpServer: CastAudioHTTPServer?
    private var castSession: CastV2Session?

    public init() {}

    public func attachEngine(_ engine: DualDeckAudioEngine) {
        self.engine = engine
    }

    public func startDiscovery() {
        stopDiscovery()
        if activeDevice == nil {
            state = .discovering
        }

        let descriptor = NWBrowser.Descriptor.bonjour(type: "_googlecast._tcp", domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = true

        let browser = NWBrowser(for: descriptor, using: params)
        browser.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch newState {
                case .failed(let error):
                    if self.activeDevice == nil {
                        self.state = .error("Cast discovery failed: \(error.localizedDescription)")
                    }
                case .ready:
                    if self.activeDevice == nil && self.devices.isEmpty {
                        self.state = .discovering
                    }
                default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handleBrowseResults(results)
            }
        }

        self.browser = browser
        browser.start(queue: browserQueue)
    }

    public func stopDiscovery() {
        browser?.cancel()
        browser = nil
        for probe in endpointProbes.values {
            probe.cancel()
        }
        endpointProbes.removeAll()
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

        stopCasting(preserveDiscoveryState: true)
        state = .connecting(device.name)
        activeDevice = device

        engine.setCastStreaming(active: true, muteLocalSpeakers: muteLocalSpeakersWhileCasting)

        // Unguessable per-session path: only the Cast device we hand this URL to
        // can open the stream; any other request on the LAN gets a 404.
        var tokenBytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, tokenBytes.count, &tokenBytes) != errSecSuccess {
            tokenBytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        let streamPath = "/\(tokenBytes.map { String(format: "%02x", $0) }.joined())/lyra-live.wav"
        let server = CastAudioHTTPServer(engine: engine, lowLatencyTurboMode: lowLatencyTurboMode, streamPath: streamPath)
        httpServer = server
        server.start { [weak self] portResult in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch portResult {
                case .failure(let error):
                    self.stopCasting()
                    self.state = .error("Cast HTTP stream failed: \(error.localizedDescription)")
                case .success(let port):
                    let urlString = "http://\(lanIP):\(port)\(streamPath)"
                    self.localStreamURL = urlString
                    self.launchCastSession(to: device, streamURL: urlString, trackTitle: trackTitle)
                }
            }
        }
    }

    public func updateNowPlayingMetadata(title: String, artist: String) {
        guard activeDevice != nil, let streamURL = localStreamURL else { return }
        let displayTitle = title.isEmpty ? "Lyra Live Mix" : title
        let displayArtist = artist.isEmpty ? "Lyra" : artist
        castSession?.updateMetadata(streamURL: streamURL, title: displayTitle, artist: displayArtist)
    }

    public func resyncLiveEdge() {
        guard activeDevice != nil else { return }
        engine?.flushCastBuffer()
        castSession?.triggerLiveEdgeCatchUp()
    }

    public func stopCasting() {
        stopCasting(preserveDiscoveryState: false)
    }

    private func stopCasting(preserveDiscoveryState: Bool) {
        castSession?.stop()
        castSession = nil
        httpServer?.stop()
        httpServer = nil
        engine?.setCastStreaming(active: false, muteLocalSpeakers: false)
        activeDevice = nil
        localStreamURL = nil
        if !preserveDiscoveryState {
            state = browser != nil ? .discovering : .idle
        }
    }

    private func launchCastSession(to device: CastDevice, streamURL: String, trackTitle: String) {
        let session = CastV2Session(
            host: device.host,
            port: device.port,
            streamURL: streamURL,
            title: trackTitle.isEmpty ? "Lyra Live Mix" : trackTitle,
            artist: "Lyra",
            lowLatencyTurboMode: lowLatencyTurboMode,
            engine: engine
        )
        session.onStateChange = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.activeDevice?.id == device.id else { return }
                switch newState {
                case .casting:
                    self.state = .casting(device.name)
                case .failed(let message):
                    self.stopCasting()
                    self.state = .error(message)
                case .closed:
                    if self.activeDevice?.id == device.id {
                        self.stopCasting()
                    }
                }
            }
        }
        castSession = session
        session.start()
    }

    // MARK: - Bonjour Endpoint & TXT Parsing

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var activeKeys: Set<String> = []
        for result in results {
            guard case .service(let serviceName, _, _, _) = result.endpoint else { continue }
            var txtID = serviceName
            var friendlyName = serviceName
            var model = "Google Cast"

            if case .bonjour(let txt) = result.metadata {
                if let val = Self.txtString(txt, key: "id"), !val.isEmpty { txtID = val }
                if let val = Self.txtString(txt, key: "fn"), !val.isEmpty { friendlyName = val }
                if let val = Self.txtString(txt, key: "md"), !val.isEmpty { model = val }
            }

            activeKeys.insert(txtID)
            if devices.contains(where: { $0.id == txtID && $0.name == friendlyName && $0.model == model }) {
                continue
            }
            resolveServiceEndpoint(result.endpoint, id: txtID, name: friendlyName, model: model)
        }

        devices.removeAll { !activeKeys.contains($0.id) }
    }

    private func resolveServiceEndpoint(_ endpoint: NWEndpoint, id: String, name: String, model: String) {
        endpointProbes[id]?.cancel()

        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }

        let probe = NWConnection(to: endpoint, using: params)
        endpointProbes[id] = probe

        probe.stateUpdateHandler = { [weak self, weak probe] connState in
            switch connState {
            case .ready:
                let remote = probe?.currentPath?.remoteEndpoint
                probe?.cancel()
                guard case .hostPort(let host, let port) = remote,
                      let resolvedHost = Self.ipv4OrHostname(from: host) else {
                    Task { @MainActor [weak self] in
                        self?.endpointProbes.removeValue(forKey: id)
                    }
                    return
                }
                let device = CastDevice(
                    id: id,
                    name: name,
                    model: model,
                    host: resolvedHost,
                    port: port.rawValue
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.endpointProbes.removeValue(forKey: id)
                    if let idx = self.devices.firstIndex(where: { $0.id == device.id }) {
                        self.devices[idx] = device
                    } else {
                        self.devices.append(device)
                        self.devices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    }
                }
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.endpointProbes.removeValue(forKey: id)
                }
            default:
                break
            }
        }
        probe.start(queue: browserQueue)
    }

    private nonisolated static func txtString(_ txt: NWTXTRecord, key: String) -> String? {
        switch txt.getEntry(for: key) {
        case .string(let s):
            return s
        case .data(let d):
            return String(data: d, encoding: .utf8)
        default:
            return nil
        }
    }

    private nonisolated static func ipv4OrHostname(from host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let addr):
            let bytes = [UInt8](addr.rawValue)
            guard bytes.count == 4 else { return nil }
            return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
        case .name(let name, _):
            return name
        default:
            return nil
        }
    }

    public nonisolated static func localLANIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = hostname.withUnsafeBufferPointer { buf in
                        String(cString: buf.baseAddress!)
                    }
                    let ifName = String(cString: interface.ifa_name)
                    if ifName == "en0" || ifName == "en1" {
                        return ip
                    }
                    if fallback == nil && !ip.hasPrefix("169.254.") {
                        fallback = ip
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return fallback
    }
}

// MARK: - Local Streaming WAV HTTP Server

private final class CastAudioHTTPServer: @unchecked Sendable {
    private let engine: DualDeckAudioEngine
    private let queue = DispatchQueue(label: "app.lyra.cast.http")
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: CastStreamClient] = [:]
    private var lowLatencyTurboMode: Bool
    private let streamPath: String

    init(engine: DualDeckAudioEngine, lowLatencyTurboMode: Bool, streamPath: String) {
        self.engine = engine
        self.lowLatencyTurboMode = lowLatencyTurboMode
        self.streamPath = streamPath
    }

    func setTurboMode(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lowLatencyTurboMode = enabled
            for client in self.activeConnections.values {
                client.setTurboMode(enabled)
            }
        }
    }

    func start(onReady: @escaping @Sendable (Result<UInt16, Error>) -> Void) {
        do {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcp)
            let listener = try NWListener(using: params, on: .any)
            self.listener = listener
            let delivered = LockedFlag()

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    if let port = listener?.port?.rawValue, !delivered.testAndSet() {
                        onReady(.success(port))
                    }
                case .failed(let error):
                    if !delivered.testAndSet() {
                        onReady(.failure(error))
                    }
                    self?.stop()
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
        } catch {
            onReady(.failure(error))
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for client in self.activeConnections.values {
                client.stop()
            }
            self.activeConnections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        let client = CastStreamClient(
            connection: connection,
            engine: engine,
            queue: queue,
            lowLatencyTurboMode: lowLatencyTurboMode,
            streamPath: streamPath
        ) { [weak self] id in
            self?.activeConnections.removeValue(forKey: id)
        }
        activeConnections[ObjectIdentifier(client)] = client
        client.start()
    }
}

private final class CastStreamClient: @unchecked Sendable {
    private let connection: NWConnection
    private let engine: DualDeckAudioEngine
    private let queue: DispatchQueue
    private let onClosed: @Sendable (ObjectIdentifier) -> Void

    private var timer: DispatchSourceTimer?
    private var inFlightSends: Int = 0
    private var stopped = false
    private var lowLatencyTurboMode: Bool
    private let streamPath: String
    private let chunkFrames = 480 // 10 ms at 48 kHz
    private let floatScratch: UnsafeMutableBufferPointer<Float>
    private var pcmScratch: [UInt8]

    init(
        connection: NWConnection,
        engine: DualDeckAudioEngine,
        queue: DispatchQueue,
        lowLatencyTurboMode: Bool,
        streamPath: String,
        onClosed: @escaping @Sendable (ObjectIdentifier) -> Void
    ) {
        self.streamPath = streamPath
        self.connection = connection
        self.engine = engine
        self.queue = queue
        self.lowLatencyTurboMode = lowLatencyTurboMode
        self.onClosed = onClosed
        self.floatScratch = UnsafeMutableBufferPointer<Float>.allocate(capacity: chunkFrames * 2)
        self.floatScratch.initialize(repeating: 0)
        self.pcmScratch = [UInt8](repeating: 0, count: chunkFrames * 4)
    }

    deinit {
        floatScratch.deallocate()
    }

    func setTurboMode(_ enabled: Bool) {
        lowLatencyTurboMode = enabled
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.readRequest()
            case .failed, .cancelled:
                self?.stop()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        timer?.cancel()
        timer = nil
        connection.cancel()
        onClosed(ObjectIdentifier(self))
    }

    private func readRequest() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            if error != nil {
                self.stop()
                return
            }
            let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // Request line must be exactly "GET <token path> HTTP/1.x".
            let requestLine = req.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = requestLine.split(separator: " ")
            if parts.count == 3, parts[0] == "GET", parts[1] == self.streamPath, parts[2].hasPrefix("HTTP/1.") {
                self.sendWAVResponseHeader()
            } else {
                self.sendNotFound()
            }
        }
    }

    private func sendNotFound() {
        let body = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: body, completion: .contentProcessed { [weak self] _ in self?.stop() })
    }

    private func sendWAVResponseHeader() {
        engine.flushCastBuffer()

        var headerData = Data(
            "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8
        )
        headerData.append(CastV2Codec.streamingWAVHeader(sampleRate: 48000, channels: 2))

        // 60 ms silent PCM16 pre-burst (2880 stereo frames = 11.5 KB) so Chromecast's HTTP demuxer starts fast.
        if lowLatencyTurboMode {
            headerData.append(Data(count: 2880 * 4))
        }

        connection.send(content: headerData, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            if error != nil {
                self.stop()
                return
            }
            self.startAudioPump()
        })
    }

    private func startAudioPump() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            self?.pumpChunk()
        }
        self.timer = timer
        timer.resume()
    }

    private func pumpChunk() {
        guard !stopped, inFlightSends < 2, let base = floatScratch.baseAddress else { return }
        let read = engine.readCastInterleaved(into: base, frameCount: chunkFrames)
        if read < chunkFrames {
            for i in (read * 2)..<(chunkFrames * 2) {
                base[i] = 0
            }
        }

        for i in 0..<(chunkFrames * 2) {
            let clamped = max(-1.0 as Float, min(1.0 as Float, base[i]))
            let sample = Int16((clamped * 32767.0).rounded())
            let u = UInt16(bitPattern: sample)
            pcmScratch[i * 2] = UInt8(u & 0xFF)
            pcmScratch[i * 2 + 1] = UInt8((u >> 8) & 0xFF)
        }

        inFlightSends += 1
        let payload = Data(pcmScratch)
        connection.send(content: payload, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.inFlightSends = max(0, self.inFlightSends - 1)
            if error != nil {
                self.stop()
            }
        })
    }
}

// MARK: - Cast V2 TLS Control Session

private final class CastV2Session: @unchecked Sendable {
    enum SessionEvent: Sendable {
        case casting
        case failed(String)
        case closed
    }

    private let host: String
    private let port: UInt16
    private let streamURL: String
    private var title: String
    private var artist: String
    private var lowLatencyTurboMode: Bool
    private weak var engine: DualDeckAudioEngine?
    private let queue = DispatchQueue(label: "app.lyra.cast.v2")

    private var connection: NWConnection?
    private var heartbeatTimer: DispatchSourceTimer?
    private var catchUpResetWorkItem: DispatchWorkItem?
    private var transportID: String?
    private var mediaSessionID: Int?
    private var hasPerformedStartupCatchUp = false
    private var requestID: Int = 1
    private var stopped = false
    private let sourceID = "sender-lyra"

    var onStateChange: (@Sendable (SessionEvent) -> Void)?

    init(
        host: String,
        port: UInt16,
        streamURL: String,
        title: String,
        artist: String,
        lowLatencyTurboMode: Bool,
        engine: DualDeckAudioEngine?
    ) {
        self.host = host
        self.port = port
        self.streamURL = streamURL
        self.title = title
        self.artist = artist
        self.lowLatencyTurboMode = lowLatencyTurboMode
        self.engine = engine
    }

    func setTurboMode(_ enabled: Bool) {
        queue.async { [weak self] in
            self?.lowLatencyTurboMode = enabled
        }
    }

    func triggerLiveEdgeCatchUp() {
        queue.async { [weak self] in
            self?.performLiveEdgeCatchUp()
        }
    }

    func start() {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onStateChange?(.failed("Invalid Cast port \(port)."))
            return
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(
            tlsOptions.securityProtocolOptions,
            { _, _, complete in
                complete(true)
            },
            queue
        )
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                self.beginCastProtocol()
            case .failed(let error):
                self.onStateChange?(.failed("Cast TLS connection failed: \(error.localizedDescription)"))
                self.stop()
            case .cancelled:
                self.onStateChange?(.closed)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    func updateMetadata(streamURL: String, title: String, artist: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped, let transportID = self.transportID else { return }
            self.title = title
            self.artist = artist
            self.hasPerformedStartupCatchUp = false
            self.sendLoad(to: transportID, streamURL: streamURL)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.stopped = true
            self.heartbeatTimer?.cancel()
            self.heartbeatTimer = nil
            self.catchUpResetWorkItem?.cancel()
            self.catchUpResetWorkItem = nil
            if let transportID = self.transportID {
                let stopJSON = "{\"type\":\"STOP\",\"requestId\":\(self.nextRequestID())}"
                self.sendRaw(destinationID: transportID, namespace: "urn:x-cast:com.google.cast.media", json: stopJSON)
                self.sendRaw(destinationID: transportID, namespace: "urn:x-cast:com.google.cast.tp.connection", json: "{\"type\":\"CLOSE\"}")
            }
            self.sendRaw(destinationID: "receiver-0", namespace: "urn:x-cast:com.google.cast.tp.connection", json: "{\"type\":\"CLOSE\"}")
            self.connection?.cancel()
            self.connection = nil
        }
    }

    private func beginCastProtocol() {
        receiveHeader()
        sendRaw(
            destinationID: "receiver-0",
            namespace: "urn:x-cast:com.google.cast.tp.connection",
            json: "{\"type\":\"CONNECT\"}"
        )
        sendRaw(
            destinationID: "receiver-0",
            namespace: "urn:x-cast:com.google.cast.receiver",
            json: "{\"type\":\"LAUNCH\",\"appId\":\"CC1AD845\",\"requestId\":\(nextRequestID())}"
        )
        startHeartbeat()
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5))
        timer.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            self.sendRaw(
                destinationID: "receiver-0",
                namespace: "urn:x-cast:com.google.cast.tp.heartbeat",
                json: "{\"type\":\"PING\"}"
            )
        }
        heartbeatTimer = timer
        timer.resume()
    }

    private func receiveHeader() {
        connection?.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            if error != nil || data == nil || data!.count < 4 {
                self.onStateChange?(.failed("Cast connection closed by device."))
                self.stop()
                return
            }
            guard let headerBytes = data, headerBytes.count >= 4 else {
                self.onStateChange?(.failed("Cast connection closed by device."))
                self.stop()
                return
            }
            let rawLen = headerBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            let length = Int(rawLen)
            guard length > 0, length < 1_048_576 else {
                self.stop()
                return
            }
            self.receiveBody(length: length)
        }
    }

    private func receiveBody(length: Int) {
        connection?.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            if error != nil || data == nil || data!.count < length {
                self.onStateChange?(.failed("Cast stream interrupted."))
                self.stop()
                return
            }
            if let decoded = CastV2Codec.decodeCastMessagePayload(data!) {
                self.handleMessage(namespace: decoded.namespace, payloadUTF8: decoded.payloadUTF8)
            }
            self.receiveHeader()
        }
    }

    private func handleMessage(namespace: String, payloadUTF8: String) {
        guard let jsonData = payloadUTF8.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let type = obj["type"] as? String else { return }

        if namespace == "urn:x-cast:com.google.cast.tp.heartbeat", type == "PING" {
            sendRaw(
                destinationID: "receiver-0",
                namespace: "urn:x-cast:com.google.cast.tp.heartbeat",
                json: "{\"type\":\"PONG\"}"
            )
            return
        }

        if namespace == "urn:x-cast:com.google.cast.receiver", type == "RECEIVER_STATUS",
           let status = obj["status"] as? [String: Any],
           let apps = status["applications"] as? [[String: Any]],
           let app = apps.first(where: { ($0["appId"] as? String) == "CC1AD845" }),
           let newTransportID = app["transportId"] as? String,
           transportID != newTransportID {
            transportID = newTransportID
            hasPerformedStartupCatchUp = false
            sendRaw(
                destinationID: newTransportID,
                namespace: "urn:x-cast:com.google.cast.tp.connection",
                json: "{\"type\":\"CONNECT\"}"
            )
            sendLoad(to: newTransportID, streamURL: streamURL)
            onStateChange?(.casting)
            return
        }

        if namespace == "urn:x-cast:com.google.cast.media", type == "MEDIA_STATUS",
           let statuses = obj["status"] as? [[String: Any]],
           let first = statuses.first {
            if let sid = first["mediaSessionId"] as? Int {
                mediaSessionID = sid
            }
            let playerState = first["playerState"] as? String ?? ""
            if playerState == "PLAYING", !hasPerformedStartupCatchUp, lowLatencyTurboMode {
                hasPerformedStartupCatchUp = true
                performLiveEdgeCatchUp()
            }
        }
    }

    private func performLiveEdgeCatchUp() {
        guard !stopped, let transportID, let sid = mediaSessionID else { return }
        engine?.flushCastBuffer()

        let speedUpJSON = "{\"type\":\"SET_PLAYBACK_RATE\",\"mediaSessionId\":\(sid),\"playbackRate\":1.08,\"requestId\":\(nextRequestID())}"
        sendRaw(destinationID: transportID, namespace: "urn:x-cast:com.google.cast.media", json: speedUpJSON)

        catchUpResetWorkItem?.cancel()
        let resetItem = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped, let activeTransport = self.transportID, let activeSID = self.mediaSessionID else { return }
            let normalJSON = "{\"type\":\"SET_PLAYBACK_RATE\",\"mediaSessionId\":\(activeSID),\"playbackRate\":1.0,\"requestId\":\(self.nextRequestID())}"
            self.sendRaw(destinationID: activeTransport, namespace: "urn:x-cast:com.google.cast.media", json: normalJSON)
        }
        catchUpResetWorkItem = resetItem
        queue.asyncAfter(deadline: .now() + .milliseconds(2400), execute: resetItem)
    }

    private func sendLoad(to destinationID: String, streamURL: String) {
        let payload: [String: Any] = [
            "type": "LOAD",
            "requestId": nextRequestID(),
            "autoplay": true,
            "media": [
                "contentId": streamURL,
                "streamType": "LIVE",
                "contentType": "audio/wav",
                "liveSeekableRange": [
                    "start": 0,
                    "end": 0,
                    "isMovingWindow": true,
                    "isLiveDone": false
                ],
                "metadata": [
                    "metadataType": 3,
                    "title": title,
                    "artist": artist
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        sendRaw(destinationID: destinationID, namespace: "urn:x-cast:com.google.cast.media", json: json)
    }

    private func sendRaw(destinationID: String, namespace: String, json: String) {
        let packet = CastV2Codec.encodeCastMessage(
            sourceID: sourceID,
            destinationID: destinationID,
            namespace: namespace,
            payloadUTF8: json
        )
        connection?.send(content: packet, completion: .idempotent)
    }

    private func nextRequestID() -> Int {
        defer { requestID += 1 }
        return requestID
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func testAndSet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let prev = flag
        flag = true
        return prev
    }
}
