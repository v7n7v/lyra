import Foundation
#if os(Windows)
import WinSDK
#else
import Darwin
#endif

#if os(Windows)
// MARK: - Errors (Windows)

/// Errors raised when creating or binding an IPC socket. On Windows the
/// associated codes are `WSAGetLastError()` values.
public enum DeckIPCError: Error, LocalizedError, Sendable {
    case pathTooLong(String)
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path):
            return "Unix socket path is too long: \(path)"
        case .socketCreationFailed(let code):
            return "Failed to create Unix socket (WSA error \(code): \(windowsErrorMessage(code)))"
        case .bindFailed(let code):
            return "Failed to bind Unix socket (WSA error \(code): \(windowsErrorMessage(code)))"
        case .listenFailed(let code):
            return "Failed to listen on Unix socket (WSA error \(code): \(windowsErrorMessage(code)))"
        case .connectFailed(let code):
            return "Failed to connect Unix socket (WSA error \(code): \(windowsErrorMessage(code)))"
        }
    }
}

/// System text for a Win32 / WinSock error code.
private func windowsErrorMessage(_ code: Int32) -> String {
    var buffer = [WCHAR](repeating: 0, count: 512)
    let length = buffer.withUnsafeMutableBufferPointer { pointer -> DWORD in
        FormatMessageW(
            DWORD(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS),
            nil,
            DWORD(bitPattern: code),
            0,
            pointer.baseAddress,
            DWORD(pointer.count),
            nil
        )
    }
    guard length > 0 else { return "unknown error" }
    return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - Socket helpers (Windows)

/// WinSock keeps a process-wide reference count started by `WSAStartup`; do it once.
private let winsockStartup: Bool = {
    var data = WSADATA()
    return WSAStartup(0x0202, &data) == 0
}()

/// Socket handles are kernel handle values, which Windows guarantees fit in
/// 32 bits, so the shared Int32-based API carries them unchanged.
@inline(__always)
private func winSocket(_ fd: Int32) -> SOCKET {
    SOCKET(UInt32(bitPattern: fd))
}

@inline(__always)
private func winFD(_ socket: SOCKET) -> Int32 {
    Int32(bitPattern: UInt32(truncatingIfNeeded: socket))
}

/// `SIO_AF_UNIX_GETPEERPID` (`_WSAIOR(IOC_VENDOR, 256)`), not exported by the SDK module.
private let sioAFUnixGetPeerPID: DWORD = 0x5800_0100

/// Converts a path to the backslash form WinSock expects and returns it as UTF-8 bytes.
private func winSocketPathBytes(_ path: String) -> [UInt8] {
    Array(path.replacingOccurrences(of: "/", with: "\\").utf8)
}

/// Deletes a (stale) socket file; ignores failure.
private func removeSocketFile(_ path: String) {
    let wide = Array(path.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
    _ = wide.withUnsafeBufferPointer { DeleteFileW($0.baseAddress) }
}

/// Security helpers for the app <-> agent IPC channel.
///
/// The channel carries YouTube session cookies, so it is locked down to the
/// current user: sockets live in a per-user directory under
/// `%LOCALAPPDATA%\Lyra\ipc` whose DACL grants access only to the current
/// user's SID, and both ends verify the peer process runs as the same user
/// (the server additionally checks the peer PID matches the agent it spawned).
public enum IPCSecurity {
    /// `%LOCALAPPDATA%\Lyra\ipc`, created on demand with a current-user-only DACL.
    public static var socketDirectory: URL {
        var base = ProcessInfo.processInfo.environment["LOCALAPPDATA"] ?? ""
        if base.isEmpty {
            base = NSHomeDirectory() + "\\AppData\\Local"
        }
        return URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent("Lyra", isDirectory: true)
            .appendingPathComponent("ipc", isDirectory: true)
    }

    /// Creates (or re-secures) the socket directory. Returns false if it is
    /// not a real directory owned by the current user.
    @discardableResult
    public static func prepareSocketDirectory() -> Bool {
        let path = socketDirectory.path.replacingOccurrences(of: "/", with: "\\")
        guard let user = WindowsProcessIdentity.tokenUserSID(of: GetCurrentProcess()) else { return false }

        // Create the directory (and `Lyra` above it); an existing one is fine.
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            return false
        }

        var wide = Array(path.utf16) + [0]

        // Must be a directory and not a reparse point (the lstat/S_IFDIR check on macOS).
        let attributes = wide.withUnsafeBufferPointer { GetFileAttributesW($0.baseAddress) }
        guard attributes != INVALID_FILE_ATTRIBUTES,
              attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
              attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else { return false }

        // Must be owned by the current user (the st_uid check on macOS). An
        // elevated process owns new objects as its token's default owner.
        guard let owner = ownerSID(ofPath: &wide),
              WindowsProcessIdentity.sidsEqual(owner, user)
                || (defaultOwnerSID().map { WindowsProcessIdentity.sidsEqual(owner, $0) } ?? false)
        else { return false }

        return restrictDACL(path: &wide, toUser: user)
    }

    /// Whether the peer on `fd` runs as the same user SID as this process.
    /// Fails closed: false when the peer's identity cannot be determined.
    public static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        guard let pid = peerPID(fd),
              let peer = WindowsProcessIdentity.tokenUserSID(pid: pid),
              let me = WindowsProcessIdentity.tokenUserSID(of: GetCurrentProcess()) else { return false }
        return WindowsProcessIdentity.sidsEqual(peer, me)
    }

    /// The relative identifier (last sub-authority) of the peer's user SID, or
    /// nil if it cannot be determined. Use `peerIsCurrentUser` for the real
    /// same-user check: a RID alone does not identify a user across domains.
    public static func peerUID(_ fd: Int32) -> UInt32? {
        guard let pid = peerPID(fd),
              var sid = WindowsProcessIdentity.tokenUserSID(pid: pid) else { return nil }
        return sid.withUnsafeMutableBytes { raw -> UInt32? in
            guard let base = raw.baseAddress else { return nil }
            let count = GetSidSubAuthorityCount(base)?.pointee ?? 0
            guard count > 0, let rid = GetSidSubAuthority(base, DWORD(count - 1)) else { return nil }
            return rid.pointee
        }
    }

    /// The peer's PID via `SIO_AF_UNIX_GETPEERPID`, or nil if unavailable.
    public static func peerPID(_ fd: Int32) -> Int32? {
        var pid: DWORD = 0
        var bytes: DWORD = 0
        let result = WSAIoctl(
            winSocket(fd),
            sioAFUnixGetPeerPID,
            nil,
            0,
            &pid,
            DWORD(MemoryLayout<DWORD>.size),
            &bytes,
            nil,
            nil
        )
        guard result == 0, pid > 0 else { return nil }
        return Int32(truncatingIfNeeded: pid)
    }

    // MARK: ACL plumbing

    private static func ownerSID(ofPath path: inout [WCHAR]) -> [UInt8]? {
        var ownerPointer: PSID? = nil
        var descriptor: PSECURITY_DESCRIPTOR? = nil
        let status = path.withUnsafeMutableBufferPointer {
            GetNamedSecurityInfoW(
                $0.baseAddress,
                SE_FILE_OBJECT,
                SECURITY_INFORMATION(OWNER_SECURITY_INFORMATION),
                &ownerPointer,
                nil,
                nil,
                nil,
                &descriptor
            )
        }
        guard status == DWORD(ERROR_SUCCESS), let ownerPointer else { return nil }
        defer { LocalFree(descriptor) }
        guard IsValidSid(ownerPointer) else { return nil }
        let length = Int(GetLengthSid(ownerPointer))
        return Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(ownerPointer), count: length))
    }

    /// The `TokenOwner` SID of this process (the default owner of objects it creates).
    private static func defaultOwnerSID() -> [UInt8]? {
        var token: HANDLE? = nil
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var needed: DWORD = 0
        _ = GetTokenInformation(token, TokenOwner, nil, 0, &needed)
        guard needed > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(needed))
        let ok = buffer.withUnsafeMutableBytes {
            GetTokenInformation(token, TokenOwner, $0.baseAddress, needed, &needed)
        }
        guard ok else { return nil }
        return buffer.withUnsafeBytes { raw -> [UInt8]? in
            guard let base = raw.baseAddress else { return nil }
            let owner = base.assumingMemoryBound(to: TOKEN_OWNER.self).pointee
            guard let sid = owner.Owner, IsValidSid(sid) else { return nil }
            let length = Int(GetLengthSid(sid))
            return Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(sid), count: length))
        }
    }

    /// Replaces the directory's DACL with a protected (non-inheriting) one that
    /// grants full control to `user` only, inherited by files created inside.
    private static func restrictDACL(path: inout [WCHAR], toUser user: [UInt8]) -> Bool {
        var sid = user
        return sid.withUnsafeMutableBytes { sidRaw -> Bool in
            var access = EXPLICIT_ACCESS_W()
            access.grfAccessPermissions = DWORD(GENERIC_ALL)
            access.grfAccessMode = GRANT_ACCESS
            access.grfInheritance = DWORD(SUB_CONTAINERS_AND_OBJECTS_INHERIT)
            access.Trustee.TrusteeForm = TRUSTEE_IS_SID
            access.Trustee.TrusteeType = TRUSTEE_IS_USER
            access.Trustee.ptstrName = sidRaw.baseAddress?.assumingMemoryBound(to: WCHAR.self)

            var acl: PACL? = nil
            guard SetEntriesInAclW(1, &access, nil, &acl) == DWORD(ERROR_SUCCESS), let acl else { return false }
            defer { LocalFree(acl) }

            let status = path.withUnsafeMutableBufferPointer {
                SetNamedSecurityInfoW(
                    $0.baseAddress,
                    SE_FILE_OBJECT,
                    SECURITY_INFORMATION(DWORD(DACL_SECURITY_INFORMATION) | DWORD(PROTECTED_DACL_SECURITY_INFORMATION)),
                    nil,
                    nil,
                    acl,
                    nil
                )
            }
            return status == DWORD(ERROR_SUCCESS)
        }
    }
}

/// Builds a `sockaddr_un` for `path`, throwing when the path cannot fit in `sun_path`.
private func makeUnixAddress(path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = ADDRESS_FAMILY(AF_UNIX)

    let pathBytes = winSocketPathBytes(path)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    // Reserve one byte for the terminating NUL.
    guard pathBytes.count < capacity else {
        throw DeckIPCError.pathTooLong(path)
    }

    withUnsafeMutablePointer(to: &address.sun_path) { sunPathPointer in
        sunPathPointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
            for (index, byte) in pathBytes.enumerated() {
                destination[index] = CChar(bitPattern: byte)
            }
            destination[pathBytes.count] = 0
        }
    }
    return address
}

/// Creates an `AF_UNIX`/`SOCK_STREAM` socket. Windows has no `SIGPIPE`.
private func makeUnixSocket() throws -> Int32 {
    guard winsockStartup else {
        throw DeckIPCError.socketCreationFailed(Int32(WSAGetLastError()))
    }
    let handle = socket(AF_UNIX, SOCK_STREAM, 0)
    guard handle != INVALID_SOCKET else {
        throw DeckIPCError.socketCreationFailed(Int32(WSAGetLastError()))
    }
    return winFD(handle)
}

/// Writes all of `data` to `fd`, retrying on `WSAEINTR`. Returns `false` when the peer is gone.
private func writeAll(to fd: Int32, data: Data) -> Bool {
    var result = true
    data.withUnsafeBytes { rawBuffer in
        guard let baseAddress = rawBuffer.baseAddress else { return }
        var offset = 0
        while offset < rawBuffer.count {
            let chunk = Int32(min(rawBuffer.count - offset, 1 << 20))
            let written = send(
                winSocket(fd),
                baseAddress.advanced(by: offset).assumingMemoryBound(to: CChar.self),
                chunk,
                0
            )
            if written > 0 {
                offset += Int(written)
            } else if written < 0, WSAGetLastError() == WSAEINTR {
                continue
            } else {
                result = false
                return
            }
        }
    }
    return result
}

#else
// MARK: - Errors

/// Errors raised when creating or binding an IPC socket.
public enum DeckIPCError: Error, LocalizedError, Sendable {
    case pathTooLong(String)
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path):
            return "Unix socket path is too long: \(path)"
        case .socketCreationFailed(let code):
            return "Failed to create Unix socket (errno \(code): \(String(cString: strerror(code))))"
        case .bindFailed(let code):
            return "Failed to bind Unix socket (errno \(code): \(String(cString: strerror(code))))"
        case .listenFailed(let code):
            return "Failed to listen on Unix socket (errno \(code): \(String(cString: strerror(code))))"
        case .connectFailed(let code):
            return "Failed to connect Unix socket (errno \(code): \(String(cString: strerror(code))))"
        }
    }
}

// MARK: - Socket helpers

/// Security helpers for the app <-> agent IPC channel.
///
/// The channel carries YouTube session cookies, so it is locked down to the
/// current user: sockets live in a 0700 directory under the per-user temp dir,
/// the socket file is 0600, and both ends verify the peer's uid (and the
/// server additionally checks the peer PID matches the agent it spawned).
public enum IPCSecurity {
    /// `$TMPDIR/lyra-ipc`, created on demand with mode 0700.
    public static var socketDirectory: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(LyraPaths.isDevelopmentApp ? "lyra-dev-ipc" : "lyra-ipc", isDirectory: true)
    }

    /// Creates (or re-secures) the socket directory. Returns false if it is
    /// not a directory owned by the current user.
    @discardableResult
    public static func prepareSocketDirectory() -> Bool {
        let path = socketDirectory.path
        mkdir(path, 0o700)
        var info = stat()
        guard lstat(path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else { return false }
        chmod(path, 0o700)
        return true
    }

    /// The peer's effective uid, or nil if it cannot be determined.
    public static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// The peer's PID via `LOCAL_PEERPID`, or nil if unavailable.
    public static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 ? pid : nil
    }
}

/// Builds a `sockaddr_un` for `path`, throwing when the path cannot fit in `sun_path`.
private func makeUnixAddress(path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    // Reserve one byte for the terminating NUL.
    guard pathBytes.count < capacity else {
        throw DeckIPCError.pathTooLong(path)
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

    withUnsafeMutablePointer(to: &address.sun_path) { sunPathPointer in
        sunPathPointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
            for (index, byte) in pathBytes.enumerated() {
                destination[index] = CChar(bitPattern: byte)
            }
            destination[pathBytes.count] = 0
        }
    }
    return address
}

/// Creates an `AF_UNIX`/`SOCK_STREAM` socket with `SIGPIPE` suppressed on this FD.
private func makeUnixSocket() throws -> Int32 {
    // Belt-and-braces: also ignore SIGPIPE process-wide. The per-socket
    // SO_NOSIGPIPE below is the primary mechanism on macOS.
    signal(SIGPIPE, SIG_IGN)

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        throw DeckIPCError.socketCreationFailed(errno)
    }
    setNoSigPipe(fd)
    return fd
}

/// Applies `SO_NOSIGPIPE` so a write to a closed peer fails with `EPIPE` instead of killing the process.
private func setNoSigPipe(_ fd: Int32) {
    var value: Int32 = 1
    _ = Darwin.setsockopt(
        fd,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &value,
        socklen_t(MemoryLayout<Int32>.size)
    )
}

/// Writes all of `data` to `fd`, retrying on `EINTR`. Returns `false` when the peer is gone.
private func writeAll(to fd: Int32, data: Data) -> Bool {
    var result = true
    data.withUnsafeBytes { rawBuffer in
        guard let baseAddress = rawBuffer.baseAddress else { return }
        var offset = 0
        while offset < rawBuffer.count {
            let written = Darwin.write(
                fd,
                baseAddress.advanced(by: offset),
                rawBuffer.count - offset
            )
            if written > 0 {
                offset += written
            } else if written < 0, errno == EINTR {
                continue
            } else {
                result = false
                return
            }
        }
    }
    return result
}

#endif
/// Encodes `value` as one newline-delimited JSON frame.
private func encodeFrame<T: Encodable>(_ value: T) -> Data? {
    guard var data = try? JSONEncoder().encode(value) else { return nil }
    data.append(0x0A) // "\n"
    return data
}

// MARK: - Line framing

/// Splits a byte stream into newline-delimited frames with a hard cap on how
/// long a single unterminated line may grow.
///
/// Both read loops use it: without the cap a peer that never sends a newline
/// could make the other side buffer without limit. Only the bytes appended
/// since the last call are scanned, so a long partial line costs O(n), not O(n^2).
struct IPCLineFramer {
    /// Largest unterminated line either side buffers before dropping the peer.
    static let defaultMaxLineBytes = 8 * 1024 * 1024

    let maxLineBytes: Int
    private var buffer: [UInt8] = []
    /// Bytes of `buffer` already known to contain no newline.
    private var scanned = 0

    init(maxLineBytes: Int = IPCLineFramer.defaultMaxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }

    /// Bytes currently buffered (the pending partial line).
    var pendingByteCount: Int { buffer.count }

    /// Appends `count` bytes of `chunk` and returns every complete, non-empty
    /// line (a trailing `\r` is dropped). `overflow` is true when the pending
    /// partial line is now longer than `maxLineBytes`: the caller must drop the peer.
    mutating func append(_ chunk: [UInt8], count: Int) -> (lines: [Data], overflow: Bool) {
        buffer.append(contentsOf: chunk[0..<count])
        var lines: [Data] = []
        var lineStart = 0
        var searchFrom = scanned
        while searchFrom < buffer.count,
              let newline = buffer[searchFrom...].firstIndex(of: 0x0A) {
            var end = newline
            if end > lineStart, buffer[end - 1] == 0x0D { end -= 1 } // tolerate "\r\n"
            if end > lineStart { lines.append(Data(buffer[lineStart..<end])) }
            lineStart = newline + 1
            searchFrom = lineStart
        }
        if lineStart > 0 { buffer.removeFirst(lineStart) }
        scanned = buffer.count
        return (lines, buffer.count > maxLineBytes)
    }
}

// MARK: - Helper restart backoff

/// Delay schedule for respawning a crashed deck helper: 1 s, 2 s, 4 s ... capped
/// at 30 s. A helper that stayed up for at least a minute before dying counts
/// as healthy, so the schedule starts over at 1 s.
public struct HelperRestartBackoff: Sendable, Equatable {
    public let initialDelay: TimeInterval
    public let maxDelay: TimeInterval
    /// Uptime after which the next failure starts the schedule over.
    public let stableUptime: TimeInterval
    /// Respawns since the helper last ran stably.
    public private(set) var consecutiveFailures = 0

    public init(initialDelay: TimeInterval = 1, maxDelay: TimeInterval = 30, stableUptime: TimeInterval = 60) {
        self.initialDelay = initialDelay
        self.maxDelay = maxDelay
        self.stableUptime = stableUptime
    }

    /// Records a helper exit after `uptime` seconds alive and returns how long to
    /// wait before respawning it.
    public mutating func nextDelay(afterUptime uptime: TimeInterval) -> TimeInterval {
        if uptime >= stableUptime { consecutiveFailures = 0 }
        let exponent = Double(min(consecutiveFailures, 30))
        consecutiveFailures += 1
        return min(maxDelay, initialDelay * pow(2, exponent))
    }

    /// Starts the schedule over.
    public mutating func reset() {
        consecutiveFailures = 0
    }
}

#if os(Windows)
// MARK: - Server

/// Newline-delimited JSON IPC server over a Unix domain socket.
///
/// `LyraApp` hosts one server per deck; the matching `LyraAgent`
/// connects as a client, sends `AgentEvent` lines, and receives `AgentCommand` lines.
///
/// All file-descriptor access is serialized with `NSLock`, and sends are
/// serialized on a separate write lock so concurrent commands never interleave.
public final class DeckIPCServer: @unchecked Sendable {
    private let socketPath: String
    private let onEvent: @Sendable (AgentEvent) -> Void
    private let onDisconnect: (@Sendable (Int32) -> Void)?

    private let fdLock = NSLock()
    private let writeLock = NSLock()
    private var serverFD: Int32 = -1
    private var clientFD: Int32 = -1
    /// PID of the connected client (verified at accept), -1 when none.
    private var clientPID: Int32 = -1
    private var isRunning = false
    /// The only PID allowed to connect. Non-positive rejects everyone, which is
    /// the state until the app has spawned a helper and called `expectPeer(pid:)`.
    private var expectedPeerPID: Int32 = -1

    private let queue = DispatchQueue(label: "app.lyra.ipc.server", attributes: .concurrent)

    /// - Parameters:
    ///   - onEvent: Called (on a background queue) for every decoded `AgentEvent`.
    ///   - onDisconnect: Called (on a background queue) with the client's PID when
    ///     the connected client goes away: it closed the socket, a read or write
    ///     failed, or it sent an over-long line. Not called for `stop()` or when a
    ///     newer client replaces it.
    public init(
        socketPath: String,
        onEvent: @escaping @Sendable (AgentEvent) -> Void,
        onDisconnect: (@Sendable (Int32) -> Void)? = nil
    ) {
        self.socketPath = socketPath
        self.onEvent = onEvent
        self.onDisconnect = onDisconnect
    }

    deinit {
        stop()
    }

    /// Restricts connections to the agent process with this PID (the helper
    /// the app just spawned). `nil` (or a non-positive PID) rejects every
    /// connection until a real helper PID is set.
    public func expectPeer(pid: Int32?) {
        fdLock.lock()
        expectedPeerPID = pid.flatMap { $0 > 0 ? $0 : nil } ?? -1
        fdLock.unlock()
    }

    /// Unlinks any stale socket file, binds, listens, and starts accepting clients in the background.
    public func start() throws {
        fdLock.lock()
        guard !isRunning else {
            fdLock.unlock()
            return
        }
        fdLock.unlock()

        guard IPCSecurity.prepareSocketDirectory() else {
            throw DeckIPCError.bindFailed(Int32(WSAEACCES))
        }
        // Remove a stale socket left behind by a previous (crashed) run.
        removeSocketFile(socketPath)

        let fd = try makeUnixSocket()
        var address = try makeUnixAddress(path: socketPath)

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(winSocket(fd), sockaddrPointer, Int32(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let code = Int32(WSAGetLastError())
            closesocket(winSocket(fd))
            removeSocketFile(socketPath)
            throw DeckIPCError.bindFailed(code)
        }

        // The socket file inherits the current-user-only DACL of the directory.

        guard listen(winSocket(fd), 5) == 0 else {
            let code = Int32(WSAGetLastError())
            closesocket(winSocket(fd))
            removeSocketFile(socketPath)
            throw DeckIPCError.listenFailed(code)
        }

        fdLock.lock()
        serverFD = fd
        isRunning = true
        fdLock.unlock()

        queue.async { [weak self] in
            self?.acceptLoop(serverFD: fd)
        }
    }

    /// Encodes `command` plus a newline and writes it to the connected client, if any.
    ///
    /// Silently ignored when no client is connected or the write fails.
    public func send(_ command: AgentCommand) {
        guard let data = encodeFrame(command) else { return }

        writeLock.lock()
        defer { writeLock.unlock() }

        fdLock.lock()
        let fd = clientFD
        fdLock.unlock()
        guard fd >= 0 else { return }

        if !writeAll(to: fd, data: data) {
            closeClient(fd: fd)
        }
    }

    /// Stops accepting, closes the client and server sockets, and unlinks the socket file.
    public func stop() {
        fdLock.lock()
        isRunning = false
        let server = serverFD
        let client = clientFD
        serverFD = -1
        clientFD = -1
        clientPID = -1
        fdLock.unlock()

        if client >= 0 {
            shutdown(winSocket(client), SD_BOTH)
            closesocket(winSocket(client))
        }
        if server >= 0 {
            shutdown(winSocket(server), SD_BOTH)
            closesocket(winSocket(server))
        }
        removeSocketFile(socketPath)
    }

    // MARK: Accept & read loops

    private func acceptLoop(serverFD fd: Int32) {
        while true {
            fdLock.lock()
            let running = isRunning && serverFD == fd
            fdLock.unlock()
            guard running else { return }

            // Poll with a short timeout so stop() is observed promptly even
            // though closing a listening socket does not reliably wake accept().
            var pollFD = WSAPOLLFD(fd: winSocket(fd), events: SHORT(POLLRDNORM), revents: 0)
            let pollResult = WSAPoll(&pollFD, 1, 250)
            if pollResult < 0 {
                if WSAGetLastError() == WSAEINTR { continue }
                return
            }
            guard pollResult > 0, (pollFD.revents & SHORT(POLLRDNORM)) != 0 else {
                continue
            }

            let acceptedSocket = accept(winSocket(fd), nil, nil)
            let accepted = winFD(acceptedSocket)
            guard acceptedSocket != INVALID_SOCKET else {
                let error = WSAGetLastError()
                if error == WSAEINTR || error == WSAEWOULDBLOCK { continue }
                fdLock.lock()
                let stillRunning = isRunning
                fdLock.unlock()
                if !stillRunning { return }
                continue
            }

            // Only the helper the app spawned may connect: the channel carries
            // session cookies. No expected PID yet means nobody is accepted.
            fdLock.lock()
            let expectedPID = expectedPeerPID
            fdLock.unlock()
            guard expectedPID > 0,
                  IPCSecurity.peerIsCurrentUser(accepted),
                  IPCSecurity.peerPID(accepted) == expectedPID else {
                closesocket(winSocket(accepted))
                continue
            }

            // Replace any previous client: only one agent connects per deck.
            fdLock.lock()
            let previous = clientFD
            clientFD = accepted
            clientPID = expectedPID
            fdLock.unlock()
            if previous >= 0, previous != accepted {
                shutdown(winSocket(previous), SD_BOTH)
                closesocket(winSocket(previous))
            }

            queue.async { [weak self] in
                self?.clientReadLoop(clientFD: accepted)
            }
        }
    }

    private func clientReadLoop(clientFD fd: Int32) {
        var framer = IPCLineFramer()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        readLoop: while true {
            let received = chunk.withUnsafeMutableBytes { raw in
                recv(winSocket(fd), raw.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(raw.count), 0)
            }
            if received > 0 {
                let (lines, overflow) = framer.append(chunk, count: Int(received))
                for line in lines {
                    if let event = try? JSONDecoder().decode(AgentEvent.self, from: line) {
                        onEvent(event)
                    }
                    // Malformed lines are dropped; one bad frame must not kill the link.
                }
                // A line this long is not a real frame: drop the peer rather than buffer forever.
                if overflow { break readLoop }
            } else if received < 0, WSAGetLastError() == WSAEINTR {
                continue
            } else {
                break // 0 = peer closed, < 0 = error
            }
        }
        closeClient(fd: fd)
    }

    /// Closes `fd` only if it is still the current client, so a newer client is
    /// never torn down, and reports the lost client through `onDisconnect`.
    private func closeClient(fd: Int32) {
        fdLock.lock()
        let isCurrent = (clientFD == fd)
        let pid = clientPID
        if isCurrent {
            clientFD = -1
            clientPID = -1
        }
        fdLock.unlock()
        if isCurrent {
            shutdown(winSocket(fd), SD_BOTH)
            closesocket(winSocket(fd))
            onDisconnect?(pid)
        }
    }
}

// MARK: - Client

/// Newline-delimited JSON IPC client over a Unix domain socket.
///
/// Each `LyraAgent` connects to its deck's `DeckIPCServer`, receives
/// `AgentCommand` lines, and sends `AgentEvent` lines back.
public final class DeckIPCClient: @unchecked Sendable {
    private let socketPath: String
    private let onCommand: @Sendable (AgentCommand) -> Void

    private let fdLock = NSLock()
    private let writeLock = NSLock()
    private var clientFD: Int32 = -1

    private let queue = DispatchQueue(label: "app.lyra.ipc.client", attributes: .concurrent)

    public init(socketPath: String, onCommand: @escaping @Sendable (AgentCommand) -> Void) {
        self.socketPath = socketPath
        self.onCommand = onCommand
    }

    deinit {
        disconnect()
    }

    /// Whether a socket is currently connected.
    public var isConnected: Bool {
        fdLock.lock()
        defer { fdLock.unlock() }
        return clientFD >= 0
    }

    /// Tries to connect, retrying up to `maxAttempts` times with `delayMs` between attempts.
    ///
    /// - Returns: `true` as soon as a connection (and its read loop) is established.
    public func connectWithRetry(maxAttempts: Int = 30, delayMs: UInt64 = 150) async -> Bool {
        if isConnected { return true }

        let attempts = max(1, maxAttempts)
        for attempt in 0..<attempts {
            if attemptConnect() { return true }
            if attempt < attempts - 1 {
                do {
                    try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                } catch {
                    return false // Cancelled while waiting to retry.
                }
            }
        }
        return false
    }

    /// Encodes `event` plus a newline and writes it to the server, if connected.
    ///
    /// Silently ignored when disconnected or the write fails.
    public func send(_ event: AgentEvent) {
        guard let data = encodeFrame(event) else { return }

        writeLock.lock()
        defer { writeLock.unlock() }

        fdLock.lock()
        let fd = clientFD
        fdLock.unlock()
        guard fd >= 0 else { return }

        if !writeAll(to: fd, data: data) {
            disconnect(fd: fd)
        }
    }

    /// Closes the connection and stops the read loop.
    public func disconnect() {
        fdLock.lock()
        let fd = clientFD
        clientFD = -1
        fdLock.unlock()
        guard fd >= 0 else { return }
        shutdown(winSocket(fd), SD_BOTH)
        closesocket(winSocket(fd))
    }

    // MARK: Connection & read loop

    private func attemptConnect() -> Bool {
        guard let fd = try? makeUnixSocket() else { return false }

        var address: sockaddr_un
        do {
            address = try makeUnixAddress(path: socketPath)
        } catch {
            closesocket(winSocket(fd))
            return false
        }

        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(winSocket(fd), sockaddrPointer, Int32(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0, IPCSecurity.peerIsCurrentUser(fd) else {
            closesocket(winSocket(fd))
            return false
        }

        fdLock.lock()
        let previous = clientFD
        clientFD = fd
        fdLock.unlock()
        if previous >= 0, previous != fd {
            shutdown(winSocket(previous), SD_BOTH)
            closesocket(winSocket(previous))
        }

        queue.async { [weak self] in
            self?.readLoop(clientFD: fd)
        }
        return true
    }

    private func readLoop(clientFD fd: Int32) {
        var framer = IPCLineFramer()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        readLoop: while true {
            let received = chunk.withUnsafeMutableBytes { raw in
                recv(winSocket(fd), raw.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(raw.count), 0)
            }
            if received > 0 {
                let (lines, overflow) = framer.append(chunk, count: Int(received))
                for line in lines {
                    if let command = try? JSONDecoder().decode(AgentCommand.self, from: line) {
                        onCommand(command)
                    }
                    // Malformed lines are dropped; one bad frame must not kill the link.
                }
                // A line this long is not a real frame: drop the link rather than buffer forever.
                if overflow { break readLoop }
            } else if received < 0, WSAGetLastError() == WSAEINTR {
                continue
            } else {
                break // 0 = server closed, < 0 = error
            }
        }
        disconnect(fd: fd)
    }

    /// Closes `fd` only if it is still the current connection.
    private func disconnect(fd: Int32) {
        fdLock.lock()
        let isCurrent = (clientFD == fd)
        if isCurrent { clientFD = -1 }
        fdLock.unlock()
        if isCurrent {
            shutdown(winSocket(fd), SD_BOTH)
            closesocket(winSocket(fd))
        }
    }
}
#else
// MARK: - Server

/// Newline-delimited JSON IPC server over a Unix domain socket.
///
/// `LyraApp` hosts one server per deck; the matching `LyraAgent`
/// connects as a client, sends `AgentEvent` lines, and receives `AgentCommand` lines.
///
/// All file-descriptor access is serialized with `NSLock`, and sends are
/// serialized on a separate write lock so concurrent commands never interleave.
public final class DeckIPCServer: @unchecked Sendable {
    private let socketPath: String
    private let onEvent: @Sendable (AgentEvent) -> Void
    private let onDisconnect: (@Sendable (pid_t) -> Void)?

    private let fdLock = NSLock()
    private let writeLock = NSLock()
    private var serverFD: Int32 = -1
    private var clientFD: Int32 = -1
    /// PID of the connected client (verified at accept), -1 when none.
    private var clientPID: pid_t = -1
    private var isRunning = false
    /// The only PID allowed to connect. Non-positive rejects everyone, which is
    /// the state until the app has spawned a helper and called `expectPeer(pid:)`.
    private var expectedPeerPID: pid_t = -1

    private let queue = DispatchQueue(label: "app.lyra.ipc.server", attributes: .concurrent)

    /// - Parameters:
    ///   - onEvent: Called (on a background queue) for every decoded `AgentEvent`.
    ///   - onDisconnect: Called (on a background queue) with the client's PID when
    ///     the connected client goes away: it closed the socket, a read or write
    ///     failed, or it sent an over-long line. Not called for `stop()` or when a
    ///     newer client replaces it.
    public init(
        socketPath: String,
        onEvent: @escaping @Sendable (AgentEvent) -> Void,
        onDisconnect: (@Sendable (pid_t) -> Void)? = nil
    ) {
        self.socketPath = socketPath
        self.onEvent = onEvent
        self.onDisconnect = onDisconnect
    }

    deinit {
        stop()
    }

    /// Restricts connections to the agent process with this PID (the helper
    /// the app just spawned). `nil` (or a non-positive PID) rejects every
    /// connection until a real helper PID is set.
    public func expectPeer(pid: Int32?) {
        fdLock.lock()
        expectedPeerPID = pid.flatMap { $0 > 0 ? $0 : nil } ?? -1
        fdLock.unlock()
    }

    /// Unlinks any stale socket file, binds, listens, and starts accepting clients in the background.
    public func start() throws {
        fdLock.lock()
        guard !isRunning else {
            fdLock.unlock()
            return
        }
        fdLock.unlock()

        guard IPCSecurity.prepareSocketDirectory() else {
            throw DeckIPCError.bindFailed(EACCES)
        }
        // Remove a stale socket left behind by a previous (crashed) run.
        unlink(socketPath)

        let fd = try makeUnixSocket()
        var address = try makeUnixAddress(path: socketPath)

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw DeckIPCError.bindFailed(code)
        }

        // Owner-only socket file (directory is already 0700).
        chmod(socketPath, 0o600)

        guard Darwin.listen(fd, 5) == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw DeckIPCError.listenFailed(code)
        }

        fdLock.lock()
        serverFD = fd
        isRunning = true
        fdLock.unlock()

        queue.async { [weak self] in
            self?.acceptLoop(serverFD: fd)
        }
    }

    /// Encodes `command` plus a newline and writes it to the connected client, if any.
    ///
    /// Silently ignored when no client is connected or the write fails.
    public func send(_ command: AgentCommand) {
        guard let data = encodeFrame(command) else { return }

        writeLock.lock()
        defer { writeLock.unlock() }

        fdLock.lock()
        let fd = clientFD
        fdLock.unlock()
        guard fd >= 0 else { return }

        if !writeAll(to: fd, data: data) {
            closeClient(fd: fd)
        }
    }

    /// Stops accepting, closes the client and server sockets, and unlinks the socket file.
    public func stop() {
        fdLock.lock()
        isRunning = false
        let server = serverFD
        let client = clientFD
        serverFD = -1
        clientFD = -1
        clientPID = -1
        fdLock.unlock()

        if client >= 0 {
            Darwin.shutdown(client, SHUT_RDWR)
            Darwin.close(client)
        }
        if server >= 0 {
            Darwin.shutdown(server, SHUT_RDWR)
            Darwin.close(server)
        }
        unlink(socketPath)
    }

    // MARK: Accept & read loops

    private func acceptLoop(serverFD fd: Int32) {
        while true {
            fdLock.lock()
            let running = isRunning && serverFD == fd
            fdLock.unlock()
            guard running else { return }

            // Poll with a short timeout so stop() is observed promptly even
            // though closing a listening socket does not reliably wake accept().
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pollResult = Darwin.poll(&pollFD, 1, 250)
            if pollResult < 0 {
                if errno == EINTR { continue }
                return
            }
            guard pollResult > 0, (pollFD.revents & Int16(POLLIN)) != 0 else {
                continue
            }

            let accepted = Darwin.accept(fd, nil, nil)
            guard accepted >= 0 else {
                if errno == EINTR || errno == EAGAIN { continue }
                fdLock.lock()
                let stillRunning = isRunning
                fdLock.unlock()
                if !stillRunning { return }
                continue
            }
            setNoSigPipe(accepted)

            // Only the helper the app spawned may connect: the channel carries
            // session cookies. No expected PID yet means nobody is accepted.
            fdLock.lock()
            let expectedPID = expectedPeerPID
            fdLock.unlock()
            guard expectedPID > 0,
                  IPCSecurity.peerUID(accepted) == getuid(),
                  IPCSecurity.peerPID(accepted) == expectedPID else {
                Darwin.close(accepted)
                continue
            }

            // Replace any previous client: only one agent connects per deck.
            fdLock.lock()
            let previous = clientFD
            clientFD = accepted
            clientPID = expectedPID
            fdLock.unlock()
            if previous >= 0, previous != accepted {
                Darwin.shutdown(previous, SHUT_RDWR)
                Darwin.close(previous)
            }

            queue.async { [weak self] in
                self?.clientReadLoop(clientFD: accepted)
            }
        }
    }

    private func clientReadLoop(clientFD fd: Int32) {
        var framer = IPCLineFramer()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        readLoop: while true {
            let received = Darwin.recv(fd, &chunk, chunk.count, 0)
            if received > 0 {
                let (lines, overflow) = framer.append(chunk, count: received)
                for line in lines {
                    if let event = try? JSONDecoder().decode(AgentEvent.self, from: line) {
                        onEvent(event)
                    }
                    // Malformed lines are dropped; one bad frame must not kill the link.
                }
                // A line this long is not a real frame: drop the peer rather than buffer forever.
                if overflow { break readLoop }
            } else if received < 0, errno == EINTR {
                continue
            } else {
                break // 0 = peer closed, < 0 = error
            }
        }
        closeClient(fd: fd)
    }

    /// Closes `fd` only if it is still the current client, so a newer client is
    /// never torn down, and reports the lost client through `onDisconnect`.
    private func closeClient(fd: Int32) {
        fdLock.lock()
        let isCurrent = (clientFD == fd)
        let pid = clientPID
        if isCurrent {
            clientFD = -1
            clientPID = -1
        }
        fdLock.unlock()
        if isCurrent {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
            onDisconnect?(pid)
        }
    }
}

// MARK: - Client

/// Newline-delimited JSON IPC client over a Unix domain socket.
///
/// Each `LyraAgent` connects to its deck's `DeckIPCServer`, receives
/// `AgentCommand` lines, and sends `AgentEvent` lines back.
public final class DeckIPCClient: @unchecked Sendable {
    private let socketPath: String
    private let onCommand: @Sendable (AgentCommand) -> Void

    private let fdLock = NSLock()
    private let writeLock = NSLock()
    private var clientFD: Int32 = -1

    private let queue = DispatchQueue(label: "app.lyra.ipc.client", attributes: .concurrent)

    public init(socketPath: String, onCommand: @escaping @Sendable (AgentCommand) -> Void) {
        self.socketPath = socketPath
        self.onCommand = onCommand
    }

    deinit {
        disconnect()
    }

    /// Whether a socket is currently connected.
    public var isConnected: Bool {
        fdLock.lock()
        defer { fdLock.unlock() }
        return clientFD >= 0
    }

    /// Tries to connect, retrying up to `maxAttempts` times with `delayMs` between attempts.
    ///
    /// - Returns: `true` as soon as a connection (and its read loop) is established.
    public func connectWithRetry(maxAttempts: Int = 30, delayMs: UInt64 = 150) async -> Bool {
        if isConnected { return true }

        let attempts = max(1, maxAttempts)
        for attempt in 0..<attempts {
            if attemptConnect() { return true }
            if attempt < attempts - 1 {
                do {
                    try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                } catch {
                    return false // Cancelled while waiting to retry.
                }
            }
        }
        return false
    }

    /// Encodes `event` plus a newline and writes it to the server, if connected.
    ///
    /// Silently ignored when disconnected or the write fails.
    public func send(_ event: AgentEvent) {
        guard let data = encodeFrame(event) else { return }

        writeLock.lock()
        defer { writeLock.unlock() }

        fdLock.lock()
        let fd = clientFD
        fdLock.unlock()
        guard fd >= 0 else { return }

        if !writeAll(to: fd, data: data) {
            disconnect(fd: fd)
        }
    }

    /// Closes the connection and stops the read loop.
    public func disconnect() {
        fdLock.lock()
        let fd = clientFD
        clientFD = -1
        fdLock.unlock()
        guard fd >= 0 else { return }
        Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }

    // MARK: Connection & read loop

    private func attemptConnect() -> Bool {
        guard let fd = try? makeUnixSocket() else { return false }

        var address: sockaddr_un
        do {
            address = try makeUnixAddress(path: socketPath)
        } catch {
            Darwin.close(fd)
            return false
        }

        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0, IPCSecurity.peerUID(fd) == getuid() else {
            Darwin.close(fd)
            return false
        }

        fdLock.lock()
        let previous = clientFD
        clientFD = fd
        fdLock.unlock()
        if previous >= 0, previous != fd {
            Darwin.shutdown(previous, SHUT_RDWR)
            Darwin.close(previous)
        }

        queue.async { [weak self] in
            self?.readLoop(clientFD: fd)
        }
        return true
    }

    private func readLoop(clientFD fd: Int32) {
        var framer = IPCLineFramer()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        readLoop: while true {
            let received = Darwin.recv(fd, &chunk, chunk.count, 0)
            if received > 0 {
                let (lines, overflow) = framer.append(chunk, count: received)
                for line in lines {
                    if let command = try? JSONDecoder().decode(AgentCommand.self, from: line) {
                        onCommand(command)
                    }
                    // Malformed lines are dropped; one bad frame must not kill the link.
                }
                // A line this long is not a real frame: drop the link rather than buffer forever.
                if overflow { break readLoop }
            } else if received < 0, errno == EINTR {
                continue
            } else {
                break // 0 = server closed, < 0 = error
            }
        }
        disconnect(fd: fd)
    }

    /// Closes `fd` only if it is still the current connection.
    private func disconnect(fd: Int32) {
        fdLock.lock()
        let isCurrent = (clientFD == fd)
        if isCurrent { clientFD = -1 }
        fdLock.unlock()
        if isCurrent {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }
}
#endif
