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
        let names: Set<String> = ["LyraAgentA", "LyraAgentB", "GlassDeckAgentA", "GlassDeckAgentB"]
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
