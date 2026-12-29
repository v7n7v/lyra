#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import LyraCore

// Windows stand-ins for the POSIX / Darwin calls the shared DSP tests use, so the tests themselves stay
// byte-for-byte the Mac ones. This file exists only on Windows.

// MARK: - Sleeping and yielding

/// `usleep`: sleeps whole milliseconds with `Sleep`, then spins (yielding) for the remainder so the short
/// 200-500 microsecond waits in the tests are not stretched to a whole scheduler tick.
@discardableResult
func usleep(_ microseconds: UInt32) -> Int32 {
    var frequency = LARGE_INTEGER()
    var start = LARGE_INTEGER()
    QueryPerformanceFrequency(&frequency)
    QueryPerformanceCounter(&start)
    let ticks = Int64(microseconds) * frequency.QuadPart / 1_000_000
    if microseconds >= 2000 { Sleep(DWORD(microseconds / 1000 - 1)) }
    var now = LARGE_INTEGER()
    repeat {
        SwitchToThread()
        QueryPerformanceCounter(&now)
    } while now.QuadPart - start.QuadPart < ticks
    return 0
}

@discardableResult
func sched_yield() -> Int32 {
    SwitchToThread()
    return 0
}

// MARK: - Thread identity

/// The tests only compare these ids with each other (render thread vs. deinit thread), so the Win32 thread id
/// stands in for the Mach thread port.
func pthread_self() -> UInt32 { GetCurrentThreadId() }
func pthread_mach_thread_np(_ thread: UInt32) -> UInt32 { thread }

// MARK: - Heap block count

/// What `malloc_zone_statistics` reports on macOS, as far as the tests read it: the number of live heap blocks.
/// Counted by walking the process heap, which is where the UCRT `malloc` (and so Swift allocation) lives.
struct malloc_statistics_t {
    var blocks_in_use: UInt32 = 0
    var size_in_use: Int = 0
    var max_size_in_use: Int = 0
    var size_allocated: Int = 0
}

func malloc_zone_statistics(_ zone: UnsafeMutableRawPointer?, _ stats: UnsafeMutablePointer<malloc_statistics_t>) {
    let heap = GetProcessHeap()
    var blocks: UInt32 = 0
    var bytes = 0
    _ = HeapLock(heap)
    var entry = PROCESS_HEAP_ENTRY()
    while HeapWalk(heap, &entry) {
        if entry.wFlags & WORD(PROCESS_HEAP_ENTRY_BUSY) != 0 {
            blocks += 1
            bytes += Int(entry.cbData)
        }
    }
    _ = HeapUnlock(heap)
    stats.pointee.blocks_in_use = blocks
    stats.pointee.size_in_use = bytes
    stats.pointee.max_size_in_use = bytes
    stats.pointee.size_allocated = bytes
}

// MARK: - Main thread, autorelease pools, resident memory

// MARK: - Main thread, autorelease pools, resident memory (overhaul tests)

/// pthread_main_np(): non-zero on the main thread.
func pthread_main_np() -> Int32 { Thread.isMainThread ? 1 : 0 }

/// Windows has no autorelease pools; the body just runs.
func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result { try body() }

/// The process working set in bytes (stands in for the Mach task_info resident size).
func lyraResidentBytes() -> Int {
    var counters = PROCESS_MEMORY_COUNTERS()
    counters.cb = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS>.size)
    guard K32GetProcessMemoryInfo(GetCurrentProcess(), &counters, counters.cb) else { return 0 }
    return Int(counters.WorkingSetSize)
}


// MARK: - Clocks (QuartzCore / CoreFoundation names)

/// Seconds on a monotonic clock, like QuartzCore's CACurrentMediaTime.
func CACurrentMediaTime() -> Double {
    var frequency = LARGE_INTEGER()
    var now = LARGE_INTEGER()
    QueryPerformanceFrequency(&frequency)
    QueryPerformanceCounter(&now)
    return Double(now.QuadPart) / Double(frequency.QuadPart)
}

/// Seconds since 2001-01-01, like CoreFoundation's CFAbsoluteTimeGetCurrent.
func CFAbsoluteTimeGetCurrent() -> Double { Date().timeIntervalSinceReferenceDate }

// swift-corelibs-xctest on Windows traps while building the method table of a main-actor XCTestCase class unless its first
// (alphabetical) test is async; this empty async test, named to sort first, is that entry. Windows only.
extension AIDJContinuationTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJDecisionLogTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJGenreHarnessTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJGenreInferenceTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJInstantStartTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSessionEndPolicyTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSessionIntegrationTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSessionTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSetPlannerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJSourceModeTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AIDJTransitionAdvisorTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotAdviceKeyTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotControllerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotEndRuleStreamLeadTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotEndRuleTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotPreScanTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotUnknownLengthTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension AutopilotUserPickTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension CandidateRankerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension CrateStoreTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension MixNowControllerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension OneConsoleLessonsTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension QueueModelTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension StreamLearningRulesTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TempoModeControllerTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TutorialCatalogTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TutorialNarrationTests { func test0WindowsDiscoveryAnchor() async throws {} }
extension TutorialSessionTests { func test0WindowsDiscoveryAnchor() async throws {} }
#endif
