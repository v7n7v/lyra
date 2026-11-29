import CLyraWinCast
import Foundation

// Ported from Sources/LyraDSP/GoogleCastManager.swift (Mac), commit 1e54d79: CastAudioHTTPServer + CastStreamClient.
// Network.framework's listener/connection become WinSock sockets with one thread per connection; the Mac's
// 10 ms DispatchSource pump becomes a clock-paced loop (a Windows sleep is coarser than a Mac timer, so each wake
// sends however many 10 ms chunks are due instead of assuming exactly one).

/// Streams the master mix as a never-ending WAV over HTTP: `GET <streamPath>` gets the 44-byte streaming header
/// and then PCM16 stereo at 48 kHz; anything else gets a 404.
final class CastAudioHTTPServer: @unchecked Sendable {
    private let source: any CastAudioSource
    private let streamPath: String
    private let lock = NSLock()
    private var listener: CastTCPListener?
    private var clients: [ObjectIdentifier: CastStreamClient] = [:]
    /// The one client currently streaming. The cast buffer is single-consumer: a second reader would take every
    /// other chunk and starve both, so a newly opened stream replaces the previous one.
    private var streamingClient: ObjectIdentifier?
    /// Open connections at most (a Cast device uses one or two; each costs a thread).
    static let maxConnections = 8
    private var lowLatencyTurboMode: Bool
    private var timerResolutionRaised = false
    /// Called (on a client thread) when a client opens the stream path.
    var onStreamOpened: (@Sendable () -> Void)?

    init(source: any CastAudioSource, lowLatencyTurboMode: Bool, streamPath: String) {
        self.source = source
        self.lowLatencyTurboMode = lowLatencyTurboMode
        self.streamPath = streamPath
    }

    func setTurboMode(_ enabled: Bool) {
        lock.lock()
        lowLatencyTurboMode = enabled
        let current = Array(clients.values)
        lock.unlock()
        for client in current { client.setTurboMode(enabled) }
    }

    /// Starts listening on `bindAddress` (nil = every interface) and returns the port.
    func start(bindAddress: String?) throws -> UInt16 {
        let listener = try CastTCPListener(bindAddress: bindAddress)
        lock.lock()
        self.listener = listener
        if !timerResolutionRaised {
            timerResolutionRaised = true
            lyra_cast_timer_resolution(1)
        }
        lock.unlock()
        listener.run { [weak self] socket in
            self?.accept(socket)
        }
        return listener.port
    }

    func stop() {
        lock.lock()
        let listener = self.listener
        self.listener = nil
        let current = Array(clients.values)
        clients.removeAll()
        streamingClient = nil
        let raised = timerResolutionRaised
        timerResolutionRaised = false
        lock.unlock()
        listener?.stop()
        for client in current { client.stop() }
        if raised { lyra_cast_timer_resolution(0) }
    }

    private func accept(_ socket: CastSocket) {
        lock.lock()
        guard listener != nil else {
            lock.unlock()
            socket.shutdown()
            return
        }
        // The stream server listens on every interface (a Cast device on the LAN connects to it), and every connection
        // costs a thread: a port scan or a misbehaving client must not be able to open them without limit.
        guard clients.count < Self.maxConnections else {
            lock.unlock()
            socket.shutdown()
            return
        }
        let turbo = lowLatencyTurboMode
        let client = CastStreamClient(socket: socket, source: source, lowLatencyTurboMode: turbo, streamPath: streamPath)
        let id = ObjectIdentifier(client)
        clients[id] = client
        lock.unlock()

        client.onClosed = { [weak self] id in
            guard let self else { return }
            self.lock.lock()
            self.clients.removeValue(forKey: id)
            if self.streamingClient == id { self.streamingClient = nil }
            self.lock.unlock()
        }
        client.onStreamRequested = { [weak self] id in
            guard let self else { return }
            self.lock.lock()
            let previous = self.streamingClient.flatMap { $0 != id ? self.clients[$0] : nil }
            self.streamingClient = id
            self.lock.unlock()
            previous?.stop()
            self.onStreamOpened?()
        }
        client.start()
    }
}

final class CastStreamClient: @unchecked Sendable {
    static let sampleRate = 48_000
    static let chunkFrames = 480 // 10 ms at 48 kHz

    private let socket: CastSocket
    private let source: any CastAudioSource
    private let streamPath: String
    private let lock = NSLock()
    private var stopped = false
    private var lowLatencyTurboMode: Bool
    var onClosed: (@Sendable (ObjectIdentifier) -> Void)?
    /// Called before streaming starts (the server makes this the only reader).
    var onStreamRequested: (@Sendable (ObjectIdentifier) -> Void)?

    init(socket: CastSocket, source: any CastAudioSource, lowLatencyTurboMode: Bool, streamPath: String) {
        self.socket = socket
        self.source = source
        self.lowLatencyTurboMode = lowLatencyTurboMode
        self.streamPath = streamPath
    }

    func setTurboMode(_ enabled: Bool) {
        lock.lock()
        lowLatencyTurboMode = enabled
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func start() {
        let thread = Thread { [self] in
            run()
            stop()
        }
        thread.name = "lyra.cast.stream"
        thread.start()
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        lock.unlock()
        socket.shutdown()
        onClosed?(ObjectIdentifier(self))
    }

    // MARK: Connection

    private func run() {
        guard let requestLine = readRequestLine() else { return }
        // Request line must be exactly "GET <token path> HTTP/1.x".
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1] == streamPath, parts[2].hasPrefix("HTTP/1.") else {
            socket.send(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        onStreamRequested?(ObjectIdentifier(self))
        guard !isStopped, sendWAVResponseHeader() else { return }
        pump()
    }

    /// The first line of the request (reads until the blank line or 8 KB; gives a silent client 15 s).
    private func readRequestLine() -> String? {
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let terminator = Data("\r\n\r\n".utf8)
        let deadline = Date().addingTimeInterval(15)
        while request.count < 8192, request.range(of: terminator) == nil {
            let remaining = Int(deadline.timeIntervalSinceNow * 1000)
            if remaining <= 0 || isStopped { return nil }
            let result = buffer.withUnsafeMutableBytes { socket.read(into: $0.baseAddress!, capacity: min($0.count, 8192 - request.count), timeoutMs: remaining) }
            switch result {
            case .data(let n): request.append(contentsOf: buffer[0..<n])
            case .timeout: return nil
            case .closed:
                if request.isEmpty { return nil }
                return firstLine(of: request)
            }
        }
        return firstLine(of: request)
    }

    private func firstLine(of request: Data) -> String {
        let text = String(data: request, encoding: .utf8) ?? ""
        return text.components(separatedBy: "\r\n").first ?? ""
    }

    private func sendWAVResponseHeader() -> Bool {
        source.flushCastBuffer()

        var headerData = Data(
            "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8
        )
        headerData.append(CastV2Codec.streamingWAVHeader(sampleRate: UInt32(Self.sampleRate), channels: 2))

        // 60 ms silent PCM16 pre-burst (2880 stereo frames = 11.5 KB) so Chromecast's HTTP demuxer starts fast.
        // (A 0.6 s lead-in was tried: the TV still reports one short BUFFERING right after it starts.)
        lock.lock()
        let turbo = lowLatencyTurboMode
        lock.unlock()
        if turbo {
            headerData.append(Data(count: 2880 * 4))
        }
        return socket.send(headerData)
    }

    /// Sends one 10 ms chunk per 10 ms of wall-clock time. If a send stalls (the TV stopped reading) the missed
    /// chunks are not replayed: the engine's ring keeps the newest audio (`readCastInterleaved` trims it), as
    /// with the Mac pump skipping ticks while two sends are in flight.
    private func pump() {
        let frames = Self.chunkFrames
        let floats = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        floats.initialize(repeating: 0, count: frames * 2)
        defer { floats.deallocate() }
        var pcm = [UInt8](repeating: 0, count: frames * 4)

        let chunkSeconds = Double(frames) / Double(Self.sampleRate)
        var next = ProcessInfo.processInfo.systemUptime
        while !isStopped {
            let now = ProcessInfo.processInfo.systemUptime
            if now < next {
                Thread.sleep(forTimeInterval: min(next - now, 0.004))
                continue
            }
            // At most two chunks per wake; a longer stall is dropped rather than caught up in a burst.
            if now - next > chunkSeconds * 2 { next = now - chunkSeconds * 2 }
            next += chunkSeconds

            let read = source.readCastInterleaved(into: floats, frameCount: frames)
            if read < frames {
                for i in (max(read, 0) * 2)..<(frames * 2) { floats[i] = 0 }
            }
            for i in 0..<(frames * 2) {
                let clamped = max(-1.0 as Float, min(1.0 as Float, floats[i]))
                let sample = Int16((clamped * 32767.0).rounded())
                let u = UInt16(bitPattern: sample)
                pcm[i * 2] = UInt8(u & 0xFF)
                pcm[i * 2 + 1] = UInt8((u >> 8) & 0xFF)
            }
            let sent = pcm.withUnsafeBytes { socket.send(bytes: $0) }
            if !sent { return }
        }
    }
}
