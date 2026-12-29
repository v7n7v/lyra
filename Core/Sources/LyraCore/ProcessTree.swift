#if os(Windows)
import Foundation
import WinSDK

/// Windows process-tree queries built on the Toolhelp snapshot API.
///
/// LyraApp uses this to find every descendant of a `LyraAgent` process so the
/// audio of the WebView2 helper tree can be located and routed per deck.
public enum ProcessTree {

    /// Returns `[rootPID]` plus every recursive child and grandchild PID.
    ///
    /// The result is in breadth-first order (root first, then its children,
    /// then grandchildren, ...) with siblings sorted ascending, so it is
    /// deterministic for a given process snapshot. Returns `[]` for a
    /// non-positive PID. If the process table cannot be read, returns
    /// `[rootPID]` so callers can still act on the root itself.
    public static func descendantPIDs(of rootPID: Int32) -> [Int32] {
        guard rootPID > 0 else { return [] }

        let parentByPID = snapshot().parents
        guard !parentByPID.isEmpty else { return [rootPID] }
        return descendants(of: rootPID, parents: parentByPID, creationTimes: creationTimes(of: Array(parentByPID.keys)))
    }

    /// Pure core of `descendantPIDs(of:)` over an injected snapshot.
    ///
    /// Toolhelp's parent PID is the creator's PID at creation time and is never
    /// updated, and Windows reuses PIDs. A recorded edge is therefore kept only
    /// when both creation times are known and the child was created at or after
    /// its parent; otherwise the parent PID has been reused by an unrelated
    /// younger process (or the edge cannot be verified) and the edge is dropped.
    static func descendants(of rootPID: Int32, parents parentByPID: [Int32: Int32], creationTimes: [Int32: UInt64]) -> [Int32] {
        guard rootPID > 0 else { return [] }

        // Invert into parent -> sorted children, keeping only verified edges.
        var childrenByParent: [Int32: [Int32]] = [:]
        for (pid, parent) in parentByPID where pid != parent {
            guard let childStart = creationTimes[pid],
                  let parentStart = creationTimes[parent],
                  childStart >= parentStart else { continue }
            childrenByParent[parent, default: []].append(pid)
        }
        for parent in childrenByParent.keys {
            childrenByParent[parent]?.sort()
        }

        // Breadth-first walk; `visited` guards against cycles in the snapshot.
        var result: [Int32] = [rootPID]
        var visited: Set<Int32> = [rootPID]
        var queue: [Int32] = [rootPID]
        var queueIndex = 0
        while queueIndex < queue.count {
            let current = queue[queueIndex]
            queueIndex += 1
            for child in childrenByParent[current] ?? [] where !visited.contains(child) {
                visited.insert(child)
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    /// Creation times (FILETIME ticks) for the given PIDs; processes that cannot be opened are omitted.
    private static func creationTimes(of pids: [Int32]) -> [Int32: UInt64] {
        var times: [Int32: UInt64] = [:]
        for pid in pids {
            guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else { continue }
            defer { CloseHandle(handle) }
            if let time = creationTime(of: handle) { times[pid] = time }
        }
        return times
    }

    /// Whether a process with `pid` currently exists.
    ///
    /// A process that cannot be opened because access is denied still exists.
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else {
            return GetLastError() == DWORD(ERROR_ACCESS_DENIED)
        }
        defer { CloseHandle(handle) }
        var exitCode: DWORD = 0
        guard GetExitCodeProcess(handle, &exitCode) else { return true }
        // A process that has exited but is still referenced by a handle reports its exit code.
        return exitCode == DWORD(STILL_ACTIVE)
    }

    /// Terminates the process `pid` (exit code 1). Returns false if it could
    /// not be opened or terminated. Windows counterpart of `kill(pid, SIGKILL)`.
    @discardableResult
    public static func terminateProcess(_ pid: Int32) -> Bool {
        guard pid > 0,
              let handle = OpenProcess(DWORD(PROCESS_TERMINATE), false, DWORD(pid)) else { return false }
        defer { CloseHandle(handle) }
        return TerminateProcess(handle, 1)
    }

    /// Deck helper processes (current or legacy names) owned by this user whose
    /// parent is gone, i.e. left behind by a crash. Windows does not re-parent
    /// orphans, so "parent gone" means the recorded parent PID no longer
    /// exists or was created after the child (the PID was reused).
    public static func orphanedDeckHelpers() -> [Int32] {
        let names: Set<String> = ["lyraagenta", "lyraagentb", "glassdeckagenta", "glassdeckagentb"]
        let snap = snapshot()
        guard let me = WindowsProcessIdentity.tokenUserSID(of: GetCurrentProcess()) else { return [] }
        return snap.parents.keys.sorted().filter { pid in
            guard pid > 0, let exe = snap.names[pid] else { return false }
            var name = exe.lowercased()
            if name.hasSuffix(".exe") { name.removeLast(4) }
            guard names.contains(name) else { return false }
            guard let parent = snap.parents[pid] else { return false }

            guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else {
                return false
            }
            defer { CloseHandle(handle) }
            guard let owner = WindowsProcessIdentity.tokenUserSID(of: handle),
                  WindowsProcessIdentity.sidsEqual(owner, me) else { return false }

            guard snap.parents[parent] != nil else { return true }
            // The parent exists; the helper is an orphan only if that PID was
            // reused by a process younger than the helper.
            guard let childStart = creationTime(of: handle),
                  let parentHandle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(parent)) else {
                return false
            }
            defer { CloseHandle(parentHandle) }
            guard let parentStart = creationTime(of: parentHandle) else { return false }
            return parentStart > childStart
        }
    }

    // MARK: - Toolhelp plumbing

    private static func creationTime(of handle: HANDLE) -> UInt64? {
        var creation = FILETIME()
        var exit = FILETIME()
        var kernel = FILETIME()
        var user = FILETIME()
        guard GetProcessTimes(handle, &creation, &exit, &kernel, &user) else { return nil }
        return (UInt64(creation.dwHighDateTime) << 32) | UInt64(creation.dwLowDateTime)
    }

    /// One snapshot of the process table: pid -> parent pid, and pid -> executable name.
    private static func snapshot() -> (parents: [Int32: Int32], names: [Int32: String]) {
        let handle = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard let handle, handle != INVALID_HANDLE_VALUE else { return ([:], [:]) }
        defer { CloseHandle(handle) }

        var parents: [Int32: Int32] = [:]
        var names: [Int32: String] = [:]
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var ok = Process32FirstW(handle, &entry)
        while ok {
            let pid = Int32(truncatingIfNeeded: entry.th32ProcessID)
            if pid > 0 {
                parents[pid] = Int32(truncatingIfNeeded: entry.th32ParentProcessID)
                names[pid] = withUnsafeBytes(of: entry.szExeFile) { raw -> String in
                    let units = raw.bindMemory(to: UInt16.self)
                    return String(decoding: units.prefix(while: { $0 != 0 }), as: UTF16.self)
                }
            }
            ok = Process32NextW(handle, &entry)
        }
        return (parents, names)
    }
}

/// Windows-only helpers shared by `ProcessTree` and the IPC peer checks.
enum WindowsProcessIdentity {
    /// The user SID (raw bytes) of the process behind `process`, or nil on failure.
    static func tokenUserSID(of process: HANDLE) -> [UInt8]? {
        var token: HANDLE? = nil
        guard OpenProcessToken(process, DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }

        var needed: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &needed)
        guard needed > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(needed))
        let ok = buffer.withUnsafeMutableBytes {
            GetTokenInformation(token, TokenUser, $0.baseAddress, needed, &needed)
        }
        guard ok else { return nil }
        return buffer.withUnsafeBytes { raw -> [UInt8]? in
            guard let base = raw.baseAddress else { return nil }
            let user = base.assumingMemoryBound(to: TOKEN_USER.self).pointee
            guard let sid = user.User.Sid, IsValidSid(sid) else { return nil }
            let length = Int(GetLengthSid(sid))
            return Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(sid), count: length))
        }
    }

    /// The user SID of process `pid`, or nil if it cannot be opened.
    static func tokenUserSID(pid: Int32) -> [UInt8]? {
        guard pid > 0,
              let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else { return nil }
        defer { CloseHandle(handle) }
        return tokenUserSID(of: handle)
    }

    static func sidsEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        var a = lhs
        var b = rhs
        return a.withUnsafeMutableBytes { pa in
            b.withUnsafeMutableBytes { pb in
                EqualSid(pa.baseAddress, pb.baseAddress)
            }
        }
    }
}
#else
import Foundation
import Darwin

/// macOS process-tree queries built on `libproc`.
///
/// LyraApp uses this to find every descendant of a `LyraAgent`
/// process — critically the `com.apple.WebKit.GPU` child processes WebKit
/// spawns per agent — so their audio can be located and routed per deck.
public enum ProcessTree {

    /// Returns `[rootPID]` plus every recursive child and grandchild PID.
    ///
    /// The result is in breadth-first order (root first, then its children,
    /// then grandchildren, …) with siblings sorted ascending, so it is
    /// deterministic for a given process snapshot. Returns `[]` for a
    /// non-positive PID. If the process table cannot be read, returns
    /// `[rootPID]` so callers can still act on the root itself.
    public static func descendantPIDs(of rootPID: Int32) -> [Int32] {
        guard rootPID > 0 else { return [] }

        // Snapshot the whole process table: pid -> parent pid.
        var parentByPID: [Int32: Int32] = [:]
        for pid in allPIDs() {
            if let parent = parentPID(of: pid) {
                parentByPID[pid] = parent
            }
        }
        guard !parentByPID.isEmpty else { return [rootPID] }

        // Invert into parent -> sorted children.
        var childrenByParent: [Int32: [Int32]] = [:]
        for (pid, parent) in parentByPID where pid != parent {
            childrenByParent[parent, default: []].append(pid)
        }
        for parent in childrenByParent.keys {
            childrenByParent[parent]?.sort()
        }

        // Breadth-first walk; `visited` guards against PID-reuse cycles in the snapshot.
        var result: [Int32] = [rootPID]
        var visited: Set<Int32> = [rootPID]
        var queue: [Int32] = [rootPID]
        var queueIndex = 0
        while queueIndex < queue.count {
            let current = queue[queueIndex]
            queueIndex += 1
            for child in childrenByParent[current] ?? [] where !visited.contains(child) {
                visited.insert(child)
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    /// Whether a process with `pid` currently exists.
    ///
    /// Uses `kill(pid, 0)`: success means the process exists and we may signal
    /// it; `EPERM` means it exists but is owned by another user.
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Deck helper processes (current or legacy names) owned by this user whose
    /// parent is gone (re-parented to launchd), i.e. left behind by a crash.
    public static func orphanedDeckHelpers() -> [Int32] {
        let names: Set<String> = ["LyraAgentA", "LyraAgentB", "LyraAgentScan", "GlassDeckAgentA", "GlassDeckAgentB"]
        let uid = getuid()
        return allPIDs().filter { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            let ok = withUnsafeMutablePointer(to: &info) { Darwin.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, size) } == size
            guard ok, info.pbi_uid == uid, info.pbi_ppid == 1 else { return false }
            let name = withUnsafeBytes(of: info.pbi_name) { raw -> String in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            let comm = withUnsafeBytes(of: info.pbi_comm) { raw -> String in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            return names.contains(name) || names.contains(comm)
        }
    }

    // MARK: - libproc plumbing

    /// Every PID currently known to the kernel, via `proc_listallpids`.
    private static func allPIDs() -> [Int32] {
        let estimated = Darwin.proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }

        // Over-allocate slightly: processes may spawn between the two calls.
        let capacity = Int(estimated) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBufferPointer { buffer -> Int32 in
            guard let baseAddress = buffer.baseAddress else { return 0 }
            return Darwin.proc_listallpids(
                baseAddress,
                Int32(capacity * MemoryLayout<pid_t>.size)
            )
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(min(Int(count), capacity))).filter { $0 > 0 }
    }

    /// The parent PID of `pid`, via `proc_pidinfo` with `PROC_PIDTBSDINFO`, or `nil` on failure.
    private static func parentPID(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            Darwin.proc_pidinfo(
                pid,
                PROC_PIDTBSDINFO,
                0,
                pointer,
                size
            )
        }
        guard result == size else { return nil }
        return Int32(info.pbi_ppid)
    }
}
#endif
