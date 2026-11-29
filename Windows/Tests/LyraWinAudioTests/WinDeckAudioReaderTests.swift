#if os(Windows)
import XCTest
import Foundation
import WinSDK
import CLyraWinAudio

// The app side of the deck-audio ring (lyra_deckaudio_shm.h / lyra_deckaudio_reader.c) against a synthetic
// producer in this process: the layout, wrap-around, delivery gating, epoch resync, overrun handling and the
// freshness numbers the source supervisor uses. No helper, no audio device.

private func shmBytes(_ frames: UInt32) -> Int { 128 + Int(frames) * 8 }

private final class Collector: @unchecked Sendable {
    let lock = NSLock()
    var left: [Float] = []
    var calls = 0
    func add(_ samples: UnsafePointer<Float>, _ frames: Int) {
        lock.lock()
        for i in 0..<frames { left.append(samples[i * 2]) }
        calls += 1
        lock.unlock()
    }
    var snapshot: [Float] { lock.lock(); defer { lock.unlock() }; return left }
}

final class DeckAudioReaderTests: XCTestCase {
    private var mapping: HANDLE?
    private var header: UnsafeMutablePointer<lyra_deckaudio_header>?
    private var mapName = ""
    private let frames = LYRA_DECKAUDIO_SHM_FRAMES

    override func setUp() {
        mapName = "Local\\Lyra-DeckAudio-Test-\(UUID().uuidString)"
        let bytes = shmBytes(frames)
        mapping = mapName.withCString(encodedAs: UTF16.self) {
            CreateFileMappingW(INVALID_HANDLE_VALUE, nil, DWORD(PAGE_READWRITE), 0, DWORD(bytes), $0)
        }
        let view = MapViewOfFile(mapping, DWORD(0xF001F), 0, 0, SIZE_T(bytes))
        header = view?.assumingMemoryBound(to: lyra_deckaudio_header.self)
        if let header { lyra_deckaudio_header_init(header, frames, LYRA_DECKAUDIO_SAMPLE_RATE, 4242) }
    }

    override func tearDown() {
        if let header { UnmapViewOfFile(header) }
        if let mapping { CloseHandle(mapping) }
    }

    private func write(_ count: Int, start: Int) {
        var block = [Float](repeating: 0, count: count * 2)
        for i in 0..<count { block[i * 2] = Float(start + i); block[i * 2 + 1] = -Float(start + i) }
        _ = lyra_deckaudio_write(header, frames, block, UInt32(count))
    }

    private func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if condition() { return true }; Thread.sleep(forTimeInterval: 0.002) }
        return condition()
    }

    func testLayoutIsTheDocumentedOne() {
        XCTAssertEqual(MemoryLayout<lyra_deckaudio_header>.size, 128)
        XCTAssertEqual(MemoryLayout<lyra_deckaudio_header>.offset(of: \.write_index), 32)
        XCTAssertEqual(MemoryLayout<lyra_deckaudio_header>.offset(of: \.tap_sources), 64)
        XCTAssertEqual(shmBytes(frames), 128 + Int(frames) * 8)
        var text = [CChar](repeating: 0, count: 64)
        lyra_deckaudio_mapping_name(65, 1234, &text, 64)
        XCTAssertEqual(String(cString: text), "Local\\Lyra-DeckAudio-A-1234")
    }

    func testDeliversInOrderAcrossTheWrapOnlyWhileEnabled() throws {
        let collector = Collector()
        let reader = mapName.withCString { lyra_deckaudio_reader_start($0, { context, samples, count in
            Unmanaged<Collector>.fromOpaque(context!).takeUnretainedValue().add(samples!, Int(count))
        }, Unmanaged.passUnretained(collector).toOpaque()) }
        let r = try XCTUnwrap(reader)
        defer { lyra_deckaudio_reader_stop(r) }
        var status = lyra_deckaudio_status()
        XCTAssertTrue(wait(2) { lyra_deckaudio_reader_status(r, &status); return status.attached != 0 })

        // Disabled: the stream is tracked but nothing is delivered.
        write(1000, start: 0)
        XCTAssertTrue(wait(1) { lyra_deckaudio_reader_status(r, &status); return status.ms_since_advance < 100 })
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(collector.snapshot.count, 0)

        lyra_deckaudio_reader_set_enabled(r, 1)
        Thread.sleep(forTimeInterval: 0.05)
        // Cross the end of the ring several times in odd block sizes.
        var next = 100_000
        for _ in 0..<40 {
            write(3333, start: next)
            next += 3333
            Thread.sleep(forTimeInterval: 0.004)
        }
        XCTAssertTrue(wait(2) { collector.snapshot.count >= 40 * 3333 })
        let got = collector.snapshot
        XCTAssertEqual(got.count, 40 * 3333)
        XCTAssertEqual(got.first, 100_000)
        XCTAssertEqual(got.last, Float(next - 1))
        for i in 1..<got.count where got[i] != got[i - 1] + 1 { XCTFail("gap at \(i)"); break }
        lyra_deckaudio_reader_status(r, &status)
        XCTAssertEqual(status.overruns, 0)
        XCTAssertEqual(status.writer_pid, 4242)
    }

    func testFreshnessNumbersAndModeFollowTheProducer() throws {
        let collector = Collector()
        let r = try XCTUnwrap(mapName.withCString { lyra_deckaudio_reader_start($0, { _, _, _ in }, Unmanaged.passUnretained(collector).toOpaque()) })
        defer { lyra_deckaudio_reader_stop(r) }
        lyra_deckaudio_store(&header!.pointee.mode, LYRA_DECKAUDIO_MODE_INPAGE)
        lyra_deckaudio_store(&header!.pointee.flags, LYRA_DECKAUDIO_FLAG_PLAYING)
        var status = lyra_deckaudio_status()
        // Advancing for a while: the streak grows, the stream is fresh.
        let start = Date()
        while Date().timeIntervalSince(start) < 0.4 { write(96, start: 0); Thread.sleep(forTimeInterval: 0.002) }
        lyra_deckaudio_reader_status(r, &status)
        XCTAssertEqual(status.mode, LYRA_DECKAUDIO_MODE_INPAGE)
        XCTAssertEqual(status.flags & LYRA_DECKAUDIO_FLAG_PLAYING, LYRA_DECKAUDIO_FLAG_PLAYING)
        XCTAssertLessThan(status.ms_since_advance, 100)
        XCTAssertGreaterThan(status.advance_streak_ms, 250)
        // Quiet: ms_since_advance grows; the streak resets.
        Thread.sleep(forTimeInterval: 0.6)
        lyra_deckaudio_reader_status(r, &status)
        XCTAssertGreaterThan(status.ms_since_advance, 500)
        XCTAssertEqual(status.advance_streak_ms, 0)
    }

    /// The helper owns the ring's memory: a capacity it rewrites AFTER the reader validated the header must not
    /// send the reader outside the mapping (the reader keeps the capacity it validated).
    func testACapacityRewrittenAfterAttachCannotSendTheReaderOutsideTheMapping() throws {
        let collector = Collector()
        let r = try XCTUnwrap(mapName.withCString { lyra_deckaudio_reader_start($0, { context, samples, count in
            Unmanaged<Collector>.fromOpaque(context!).takeUnretainedValue().add(samples!, Int(count))
        }, Unmanaged.passUnretained(collector).toOpaque()) })
        defer { lyra_deckaudio_reader_stop(r) }
        var status = lyra_deckaudio_status()
        XCTAssertTrue(wait(2) { lyra_deckaudio_reader_status(r, &status); return status.attached != 0 })
        lyra_deckaudio_reader_set_enabled(r, 1)
        Thread.sleep(forTimeInterval: 0.05)
        header!.pointee.capacity_frames = 1 << 30       // hostile: far beyond the mapping
        write(1000, start: 0)
        XCTAssertTrue(wait(2) { collector.snapshot.count >= 1000 }, "frames still arrive, read with the validated capacity")
        let got = collector.snapshot
        for i in 1..<max(got.count, 1) where got[i] != got[i - 1] + 1 { XCTFail("torn data at \(i)"); break }
        header!.pointee.capacity_frames = frames        // (restore for tearDown symmetry)
    }

    func testEpochChangeAndOverrunResyncToTheNewestData() throws {
        let collector = Collector()
        let r = try XCTUnwrap(mapName.withCString { lyra_deckaudio_reader_start($0, { context, samples, count in
            Unmanaged<Collector>.fromOpaque(context!).takeUnretainedValue().add(samples!, Int(count))
        }, Unmanaged.passUnretained(collector).toOpaque()) })
        defer { lyra_deckaudio_reader_stop(r) }
        var status = lyra_deckaudio_status()
        XCTAssertTrue(wait(2) { lyra_deckaudio_reader_status(r, &status); return status.attached != 0 })
        lyra_deckaudio_reader_set_enabled(r, 1)
        Thread.sleep(forTimeInterval: 0.05)

        // A lap: more than the capacity written at once (the producer keeps only the tail; the reader never sees torn data).
        write(Int(frames) * 2 - 10, start: 0)
        Thread.sleep(forTimeInterval: 0.1)
        let afterBurst = collector.snapshot
        for i in 1..<max(afterBurst.count, 1) where afterBurst[i] != afterBurst[i - 1] + 1 { XCTFail("torn data at \(i)"); break }

        // A restart of the stream (epoch bump): reading continues from the newest data, in order.
        let before = collector.snapshot.count
        lyra_deckaudio_add(&header!.pointee.epoch, 1)
        Thread.sleep(forTimeInterval: 0.02)
        write(500, start: 7_000_000)
        XCTAssertTrue(wait(1) { collector.snapshot.count >= before + 500 })
        XCTAssertEqual(collector.snapshot.last, 7_000_499)
    }

    func testAnAbsentMappingKeepsLookingAndAttachesWhenItAppears() throws {
        let missing = "Local\\Lyra-DeckAudio-Test-missing-\(UUID().uuidString)"
        let r = try XCTUnwrap(missing.withCString { lyra_deckaudio_reader_start($0, { _, _, _ in }, nil) })
        defer { lyra_deckaudio_reader_stop(r) }
        Thread.sleep(forTimeInterval: 0.2)
        var status = lyra_deckaudio_status()
        lyra_deckaudio_reader_status(r, &status)
        XCTAssertEqual(status.attached, 0)
        XCTAssertEqual(status.ms_since_advance, UInt32.max)

        let bytes = shmBytes(frames)
        let late = missing.withCString(encodedAs: UTF16.self) { CreateFileMappingW(INVALID_HANDLE_VALUE, nil, DWORD(PAGE_READWRITE), 0, DWORD(bytes), $0) }
        defer { CloseHandle(late) }
        let view = try XCTUnwrap(MapViewOfFile(late, DWORD(0xF001F), 0, 0, SIZE_T(bytes)))
        defer { UnmapViewOfFile(view) }
        lyra_deckaudio_header_init(view.assumingMemoryBound(to: lyra_deckaudio_header.self), frames, LYRA_DECKAUDIO_SAMPLE_RATE, 1)
        XCTAssertTrue(wait(2) { lyra_deckaudio_reader_status(r, &status); return status.attached != 0 })
    }
}
#endif
