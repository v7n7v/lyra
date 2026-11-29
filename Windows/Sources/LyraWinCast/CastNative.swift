import CLyraWinCast
import Foundation

// Swift wrappers over the CLyraWinCast C layer.

public struct CastNativeError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

private func nativeString(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
}

private func withErrorBuffer<T>(_ body: (UnsafeMutablePointer<CChar>, Int) -> T) -> (T, String) {
    var buffer = [CChar](repeating: 0, count: 256)
    let result = buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
    return (result, String(cString: buffer))
}

// MARK: LAN address

public enum CastNetwork {
    /// The IPv4 address of the active LAN interface, nil when there is none (the Mac's `localLANIPv4Address`).
    public static func localLANIPv4Address() -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        let rc = buffer.withUnsafeMutableBufferPointer { lyra_cast_local_lan_ipv4($0.baseAddress, $0.count) }
        return rc == 0 ? String(cString: buffer) : nil
    }
}

// MARK: Discovery

/// mDNS discovery of `_googlecast._tcp.local` (DnsServiceBrowse + DnsServiceResolve).
public final class NativeCastDiscovery: CastDiscoveryProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var browser: OpaquePointer?
    private var box: Unmanaged<DiscoveryBox>?

    private final class DiscoveryBox {
        let handler: @Sendable (CastDiscoveryEvent) -> Void
        init(_ handler: @escaping @Sendable (CastDiscoveryEvent) -> Void) { self.handler = handler }
    }

    public init() {}

    deinit { stop() }

    public func start(_ handler: @escaping @Sendable (CastDiscoveryEvent) -> Void) throws {
        stop()
        let box = Unmanaged.passRetained(DiscoveryBox(handler))
        var status: Int32 = 0
        let browser = lyra_cast_browse_start({ context, event, instance, id, friendlyName, model, host, port in
            guard let context else { return }
            let box = Unmanaged<DiscoveryBox>.fromOpaque(context).takeUnretainedValue()
            let instanceName = nativeString(instance)
            switch event {
            case Int32(LYRA_CAST_EVENT_ADDED):
                let label = NativeCastDiscovery.label(of: instanceName)
                var txtID = nativeString(id)
                var name = nativeString(friendlyName)
                var modelName = nativeString(model)
                if txtID.isEmpty { txtID = label }
                if name.isEmpty { name = label }
                if modelName.isEmpty { modelName = "Google Cast" }
                let device = CastDevice(id: txtID, name: name, model: modelName, host: nativeString(host), port: port)
                box.handler(.added(instance: instanceName, device: device))
            case Int32(LYRA_CAST_EVENT_REMOVED):
                box.handler(.removed(instance: instanceName))
            default:
                box.handler(.failed(nativeString(friendlyName)))
            }
        }, box.toOpaque(), &status)
        guard let browser else {
            box.release()
            throw CastNativeError("Cast discovery failed (error \(status))")
        }
        lock.lock()
        self.browser = browser
        self.box = box
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let browser = self.browser
        let box = self.box
        self.browser = nil
        self.box = nil
        lock.unlock()
        guard let browser else { return }
        lyra_cast_browse_stop(browser) // returns once no callback can run any more
        box?.release()
    }

    /// "Chromecast-ab12._googlecast._tcp.local" -> "Chromecast-ab12" (the Mac's `serviceName`).
    static func label(of instance: String) -> String {
        if let range = instance.range(of: "._googlecast.") { return String(instance[instance.startIndex..<range.lowerBound]) }
        return instance
    }
}

// MARK: Sockets

/// A connected TCP socket. `shutdown()` may be called from any thread to unblock a pending read or write.
final class CastSocket: @unchecked Sendable {
    private let conn: OpaquePointer

    init(_ conn: OpaquePointer) { self.conn = conn }
    deinit { lyra_conn_free(conn) }

    enum ReadResult { case data(Int), timeout, closed }

    /// Reads up to `capacity` bytes into `buffer`.
    func read(into buffer: UnsafeMutableRawPointer, capacity: Int, timeoutMs: Int) -> ReadResult {
        let n = lyra_conn_recv(conn, buffer, Int32(capacity), Int32(timeoutMs))
        if n > 0 { return .data(Int(n)) }
        return n == 0 ? .timeout : .closed
    }

    @discardableResult
    func send(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            return lyra_conn_send_all(conn, base, Int32(raw.count)) == 0
        }
    }

    @discardableResult
    func send(bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return true }
        return lyra_conn_send_all(conn, base, Int32(bytes.count)) == 0
    }

    func shutdown() { lyra_conn_shutdown(conn) }
}

/// A listening TCP socket with a background accept loop.
final class CastTCPListener: @unchecked Sendable {
    private let listener: OpaquePointer
    let port: UInt16
    private let lock = NSLock()
    private var stopped = false

    /// `bindAddress` nil = every interface; port 0 = any.
    init(bindAddress: String?, port: UInt16 = 0) throws {
        var handle: OpaquePointer?
        var chosen: UInt16 = 0
        let (rc, message) = withErrorBuffer { buffer, capacity in
            lyra_tcp_listen(bindAddress, port, &handle, &chosen, buffer, capacity)
        }
        guard rc == 0, let handle else { throw CastNativeError(message.isEmpty ? "Cannot listen (error \(rc))" : message) }
        self.listener = handle
        self.port = chosen
    }

    /// Runs `onConnection` on its own thread for every accepted connection, until `stop()`.
    func run(onConnection: @escaping @Sendable (CastSocket) -> Void) {
        let thread = Thread { [self] in
            while true {
                guard !isStopped else { return }
                var conn: OpaquePointer?
                let rc = lyra_tcp_accept(listener, 250, &conn)
                if rc < 0 { return }
                if rc == 1, let conn {
                    let socket = CastSocket(conn)
                    Thread.detachNewThread { onConnection(socket) }
                }
            }
        }
        thread.name = "lyra.cast.accept"
        thread.start()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        lyra_tcp_listener_shutdown(listener)
    }

    deinit { lyra_tcp_listener_free(listener) }
}

// MARK: TLS

/// A Cast control link: framed byte stream with `send` and exact reads. The TLS implementation is below; tests
/// script a fake one.
protocol CastLink: AnyObject, Sendable {
    func send(_ data: Data) -> Bool
    /// Exactly `count` bytes, or nil when the link closed first.
    func receive(exactly count: Int) -> Data?
    /// Unblocks a pending `receive` and closes the link.
    func shutdown()
}

/// TLS over Schannel with certificate validation off: Cast devices present self-signed certificates and the Mac
/// accepts every one (`sec_protocol_options_set_verify_block` returning true).
final class TLSCastLink: CastLink, @unchecked Sendable {
    private let tls: OpaquePointer

    private init(_ tls: OpaquePointer) { self.tls = tls }
    deinit { lyra_tls_free(tls) }

    static func connect(host: String, port: UInt16, timeoutMs: Int = 10_000) -> Result<TLSCastLink, CastNativeError> {
        var handle: OpaquePointer?
        let (_, message) = withErrorBuffer { buffer, capacity -> Int in
            handle = lyra_tls_connect(host, port, Int32(timeoutMs), buffer, capacity)
            return 0
        }
        guard let handle else { return .failure(CastNativeError(message.isEmpty ? "connection failed" : message)) }
        return .success(TLSCastLink(handle))
    }

    func send(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            return lyra_tls_send(tls, base, Int32(raw.count)) == 0
        }
    }

    func receive(exactly count: Int) -> Data? {
        var out = Data(count: count)
        var filled = 0
        while filled < count {
            let n = out.withUnsafeMutableBytes { raw -> Int32 in
                lyra_tls_recv(tls, raw.baseAddress! + filled, Int32(count - filled))
            }
            if n <= 0 { return nil }
            filled += Int(n)
        }
        return out
    }

    func shutdown() { lyra_tls_shutdown(tls) }
}

/// A local self-signed TLS echo server (tests only).
public final class CastTLSTestServer: @unchecked Sendable {
    private var server: OpaquePointer?
    public let port: UInt16

    public init() throws {
        var port: UInt16 = 0
        var handle: OpaquePointer?
        let (_, message) = withErrorBuffer { buffer, capacity -> Int in
            handle = lyra_tls_test_server_start(&port, buffer, capacity)
            return 0
        }
        guard let handle else { throw CastNativeError(message) }
        server = handle
        self.port = port
    }

    public var handshakeCount: Int { server.map { Int(lyra_tls_test_server_handshakes($0)) } ?? 0 }

    public func stop() {
        if let server { lyra_tls_test_server_stop(server) }
        server = nil
    }
}
