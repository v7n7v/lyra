import Foundation
import WinSDK

/// Watches the process that launched the helper (the Lyra app) so the helper never outlives it. Windows does
/// not re-parent orphans, so the parent is held by handle: the handle signals the moment it exits, even if
/// the PID is reused later.
final class ParentWatcher: @unchecked Sendable {
    private var handle: HANDLE?
    private var waitHandle: HANDLE?
    private var callbackBox: Unmanaged<Box>?

    private final class Box {
        let onExit: @Sendable () -> Void
        init(_ onExit: @escaping @Sendable () -> Void) { self.onExit = onExit }
    }

    /// Opens `pid` for waiting. Returns nil when that process does not exist (any more).
    init?(parentPID pid: Int32) {
        guard pid > 0,
              let handle = OpenProcess(DWORD(0x00100000) /* SYNCHRONIZE */ | DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else {
            return nil
        }
        if WaitForSingleObject(handle, 0) == DWORD(WAIT_OBJECT_0) {
            CloseHandle(handle)
            return nil
        }
        self.handle = handle
    }

    deinit {
        if let waitHandle { UnregisterWait(waitHandle) }
        if let handle { CloseHandle(handle) }
        callbackBox?.release()
    }

    /// True once the parent has exited.
    var hasExited: Bool {
        guard let handle else { return true }
        return WaitForSingleObject(handle, 0) == DWORD(WAIT_OBJECT_0)
    }

    /// Calls `onExit` (on a thread-pool thread, once) when the parent exits.
    func notifyOnExit(_ onExit: @escaping @Sendable () -> Void) {
        guard let handle, waitHandle == nil else { return }
        let box = Unmanaged.passRetained(Box(onExit))
        callbackBox = box
        var wait: HANDLE?
        let ok = RegisterWaitForSingleObject(&wait, handle, { context, _ in
            guard let context else { return }
            Unmanaged<Box>.fromOpaque(context).takeUnretainedValue().onExit()
        }, box.toOpaque(), INFINITE, ULONG(WT_EXECUTEONLYONCE))
        if ok { waitHandle = wait } else { onExit() }
    }

    /// The PID of the process that started this one, when that process is still the original one (a parent
    /// PID that was reused by a newer unrelated process is rejected: the parent is then gone).
    static func launchingParentPID() -> Int32? {
        let me = GetCurrentProcessId()
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var parent: DWORD = 0
        var ok = Process32FirstW(snapshot, &entry)
        while ok {
            if entry.th32ProcessID == me { parent = entry.th32ParentProcessID; break }
            ok = Process32NextW(snapshot, &entry)
        }
        guard parent > 0 else { return nil }
        if let parentStart = creationTime(pid: parent), let ownStart = creationTime(pid: me), parentStart > ownStart {
            return nil
        }
        return Int32(truncatingIfNeeded: parent)
    }

    private static func creationTime(pid: DWORD) -> UInt64? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return nil }
        defer { CloseHandle(process) }
        var creation = FILETIME()
        var exit = FILETIME()
        var kernel = FILETIME()
        var user = FILETIME()
        guard GetProcessTimes(process, &creation, &exit, &kernel, &user) else { return nil }
        return (UInt64(creation.dwHighDateTime) << 32) | UInt64(creation.dwLowDateTime)
    }
}
