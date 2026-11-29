import Foundation

// Ported from Sources/LyraDSP/GoogleCastManager.swift (Mac), commit 1e54d79: CastV2Session.
// The Network.framework TLS connection becomes a `CastLink` (Schannel in production) read by one thread; every
// protocol decision still runs on one serial queue, as on the Mac.

final class CastV2Session: @unchecked Sendable {
    enum SessionEvent: Sendable, Equatable {
        /// The receiver app is up and the stream was handed to it.
        case loaded
        /// The receiver reports PLAYING.
        case playing
        case failed(String)
        /// The session ended on the TV side ("{device}" is replaced with its name).
        case ended(String)
        case closed
    }

    private let host: String
    private let port: UInt16
    private let streamURL: String
    private var title: String
    private var artist: String
    private var lowLatencyTurboMode: Bool
    private weak var source: (any CastAudioSource)?
    private let queue = DispatchQueue(label: "app.lyra.cast.v2")
    private let linkFactory: @Sendable (String, UInt16) -> Result<any CastLink, CastNativeError>

    private var link: (any CastLink)?
    private var heartbeatTimer: DispatchSourceTimer?
    private var catchUpResetWorkItem: DispatchWorkItem?
    private var transportID: String?
    private var mediaSessionID: Int?
    private var reportedPlaying = false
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
        source: (any CastAudioSource)?,
        linkFactory: @escaping @Sendable (String, UInt16) -> Result<any CastLink, CastNativeError> = { host, port in
            TLSCastLink.connect(host: host, port: port).map { $0 as any CastLink }
        }
    ) {
        self.host = host
        self.port = port
        self.streamURL = streamURL
        self.title = title
        self.artist = artist
        self.lowLatencyTurboMode = lowLatencyTurboMode
        self.source = source
        self.linkFactory = linkFactory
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
        guard port != 0 else {
            onStateChange?(.failed("Invalid Cast port \(port)."))
            return
        }
        let thread = Thread { [self] in
            // Connecting (TCP + TLS handshake) blocks; it happens on this thread, not the queue.
            switch linkFactory(host, port) {
            case .failure(let error):
                queue.async { [self] in
                    guard !stopped else { return }
                    onStateChange?(.failed("Cast TLS connection failed: \(error.message)"))
                    stopOnQueue()
                }
            case .success(let connected):
                var stillWanted = false
                queue.sync {
                    if !stopped {
                        link = connected
                        stillWanted = true
                        beginCastProtocol()
                    }
                }
                guard stillWanted else {
                    connected.shutdown()
                    return
                }
                readLoop(connected)
            }
        }
        thread.name = "lyra.cast.v2"
        thread.start()
    }

    /// Feeds a link directly (tests): same as a successful connect.
    func start(link connected: any CastLink) {
        let thread = Thread { [self] in
            queue.sync {
                link = connected
                beginCastProtocol()
            }
            readLoop(connected)
        }
        thread.name = "lyra.cast.v2"
        thread.start()
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func stopOnQueue() {
        guard !stopped else { return }
        stopped = true
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        catchUpResetWorkItem?.cancel()
        catchUpResetWorkItem = nil
        if let transportID {
            let stopJSON = "{\"type\":\"STOP\",\"requestId\":\(nextRequestID())}"
            sendRaw(destinationID: transportID, namespace: "urn:x-cast:com.google.cast.media", json: stopJSON)
            sendRaw(destinationID: transportID, namespace: "urn:x-cast:com.google.cast.tp.connection", json: "{\"type\":\"CLOSE\"}")
        }
        sendRaw(destinationID: "receiver-0", namespace: "urn:x-cast:com.google.cast.tp.connection", json: "{\"type\":\"CLOSE\"}")
        link?.shutdown()
        link = nil
    }

    // MARK: Protocol

    private func beginCastProtocol() {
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

    /// Reads length-prefixed frames until the link ends.
    private func readLoop(_ link: any CastLink) {
        while true {
            guard let header = link.receive(exactly: 4) else {
                queue.async { [self] in
                    guard !stopped else { return }
                    onStateChange?(.failed("Cast connection closed by device."))
                    stopOnQueue()
                }
                return
            }
            let length = Int(header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard length > 0, length < 1_048_576 else {
                queue.async { [self] in stopOnQueue() }
                return
            }
            guard let body = link.receive(exactly: length) else {
                queue.async { [self] in
                    guard !stopped else { return }
                    onStateChange?(.failed("Cast stream interrupted."))
                    stopOnQueue()
                }
                return
            }
            queue.async { [self] in
                guard !stopped else { return }
                if let decoded = CastV2Codec.decodeCastMessagePayload(body) {
                    handleMessage(namespace: decoded.namespace, sourceID: decoded.sourceID, payloadUTF8: decoded.payloadUTF8)
                }
            }
        }
    }

    /// Runs on `queue`.
    func handleMessage(namespace: String, sourceID: String, payloadUTF8: String) {
        guard let jsonData = payloadUTF8.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let type = obj["type"] as? String else { return }

        // The receiver app closed our virtual connection (session stopped on the TV or by another sender).
        if namespace == "urn:x-cast:com.google.cast.tp.connection", type == "CLOSE",
           let transportID, sourceID == transportID {
            onStateChange?(.ended("Casting to {device} was stopped on the TV."))
            stopOnQueue()
            return
        }

        // Another app took over the TV (e.g. someone cast Spotify or YouTube to it).
        if namespace == "urn:x-cast:com.google.cast.receiver", type == "RECEIVER_STATUS", let transportID,
           let status = obj["status"] as? [String: Any] {
            let apps = status["applications"] as? [[String: Any]] ?? []
            if !apps.contains(where: { ($0["transportId"] as? String) == transportID }) {
                let other = apps.first.flatMap { $0["displayName"] as? String }
                onStateChange?(.ended(other.map { "{device} switched to \($0)." } ?? "Casting to {device} ended."))
                stopOnQueue()
                return
            }
        }

        if namespace == "urn:x-cast:com.google.cast.media",
           ["LOAD_FAILED", "LOAD_CANCELLED", "INVALID_REQUEST", "INVALID_PLAYER_STATE"].contains(type) {
            onStateChange?(.failed("{device} couldn't play Lyra's stream (\(type)).".replacingOccurrences(of: "{device}", with: "The TV")))
            stopOnQueue()
            return
        }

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
            sendRaw(
                destinationID: newTransportID,
                namespace: "urn:x-cast:com.google.cast.tp.connection",
                json: "{\"type\":\"CONNECT\"}"
            )
            sendLoad(to: newTransportID, streamURL: streamURL)
            onStateChange?(.loaded)
            return
        }

        if namespace == "urn:x-cast:com.google.cast.media", type == "MEDIA_STATUS",
           let statuses = obj["status"] as? [[String: Any]],
           let first = statuses.first {
            if let sid = (first["mediaSessionId"] as? NSNumber)?.intValue {
                mediaSessionID = sid
            }
            let playerState = first["playerState"] as? String ?? ""
            if playerState == "PLAYING", !reportedPlaying {
                reportedPlaying = true
                onStateChange?(.playing)
            }
            if playerState == "IDLE", let reason = first["idleReason"] as? String {
                if reason == "ERROR" {
                    onStateChange?(.failed("The TV hit an error playing Lyra's stream."))
                    stopOnQueue()
                    return
                }
                if reportedPlaying, ["INTERRUPTED", "CANCELLED", "FINISHED"].contains(reason) {
                    onStateChange?(.ended("Casting to {device} stopped."))
                    stopOnQueue()
                    return
                }
            }
            // No automatic catch-up when playback starts: any SET_PLAYBACK_RATE on this live stream
            // makes the TV rebuffer (live test on the Mac: even 1.04x with no audio dropped). Turbo mode keeps its
            // low-latency start burst; "Snap to live edge" remains a manual action.
        }
    }

    /// Manual "Snap to live edge": drops Lyra's buffered audio and runs the TV 8 % fast for 2.4 s.
    /// The TV rebuffers briefly when its rate changes, so this is never done automatically.
    private func performLiveEdgeCatchUp() {
        guard !stopped, let transportID, let sid = mediaSessionID else { return }
        source?.flushCastBuffer()
        let rate = 1.08

        let speedUpJSON = "{\"type\":\"SET_PLAYBACK_RATE\",\"mediaSessionId\":\(sid),\"playbackRate\":\(rate),\"requestId\":\(nextRequestID())}"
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
        _ = link?.send(packet)
    }

    private func nextRequestID() -> Int {
        defer { requestID += 1 }
        return requestID
    }
}
