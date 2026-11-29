import Foundation
#if os(Windows)
import WinSDK
#endif

/// A Windows Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` holding one deck helper (LyraAgentA/B) and, since
/// children inherit job membership, everything its web view spawns.
///
/// Why a job and not PIDs: shutdown used to find the helper's descendants first and end them by PID afterwards,
/// and a PID can be reused in between. A job is addressed by handle. Because the app holds the handle, the helper
/// tree also dies if the app itself crashes or is killed (the OS closes the handle), which replaces the old
/// "find orphaned helpers at next start" as the first line of defence (that sweep stays as the second).
final class AgentJob: @unchecked Sendable {
    /// The helper's process id at assignment (diagnostics, and how `terminateAgentProcesses` finds the job).
    let pid: Int32
    #if os(Windows)
    private var handle: HANDLE?
    #endif

    private init(pid: Int32) {
        self.pid = pid
    }

    /// Creates a job and puts the (just launched) process into it. nil when that is not possible; the caller then
    /// keeps the older PID-based shutdown. `Process` keeps its own handle to the child, so `pid` cannot be reused
    /// while this runs.
    static func adopt(pid: Int32) -> AgentJob? {
        #if os(Windows)
        guard pid > 0, let job = CreateJobObjectW(nil, nil) else { return nil }
        var info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        info.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        let configured = withUnsafeMutablePointer(to: &info) {
            SetInformationJobObject(job, JobObjectExtendedLimitInformation, $0, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
        }
        guard configured, let process = OpenProcess(DWORD(PROCESS_SET_QUOTA | PROCESS_TERMINATE), false, DWORD(pid)) else {
            CloseHandle(job)
            return nil
        }
        defer { CloseHandle(process) }
        guard AssignProcessToJobObject(job, process) else {
            CloseHandle(job)
            return nil
        }
        let result = AgentJob(pid: pid)
        result.handle = job
        return result
        #else
        return nil
        #endif
    }

    /// Ends every process in the job now, then closes it.
    func terminate() {
        #if os(Windows)
        if let handle { TerminateJobObject(handle, 1) }
        #endif
        close()
    }

    /// Closes the handle; with kill-on-close that ends whatever is still in the job.
    func close() {
        #if os(Windows)
        if let handle { CloseHandle(handle) }
        handle = nil
        #endif
    }

    deinit { close() }
}
