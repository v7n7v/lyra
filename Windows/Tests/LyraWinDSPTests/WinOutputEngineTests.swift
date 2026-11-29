#if os(Windows)
import XCTest
import CLyraWinAudio
@testable import LyraDSPCore
@testable import LyraWinAudio

// WASAPIOutputHost (the Windows AudioOutputHost): failed-start recovery, the cue engine's no-fallback rule, default-device following
// and teardown from the audio thread. These open real WASAPI streams (silence), so they skip when the
// machine has no render endpoint.

private let bogusEndpoint = "{0.0.0.00000000}.{00000000-0000-0000-0000-000000000000}"

private func requireEndpoint() throws {
    guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
}

final class WASAPIOutputHostTests: XCTestCase {

    func testAStreamThatOpensButCannotStartIsDroppedSoTheNextStartReopensTheDevice() throws {
        try requireEndpoint()
        let engine = WASAPIOutputHost()
        // The HDMI / Bluetooth case: the device opens, then Start fails (AUDCLNT_E_DEVICE_IN_USE).
        let calls = CallCounter()
        engine.startHook = { _ in
            calls.increment()
            return Int32(bitPattern: 0x8889_000A)
        }
        XCTAssertThrowsError(try engine.start())
        XCTAssertEqual(calls.count, 1)
        XCTAssertFalse(engine.isRunning)
        XCTAssertFalse(engine.hasStream, "the dead stream must be destroyed, not kept for the next attempt")
        XCTAssertEqual(engine.streamsCreated, 1)

        // Still failing: every attempt opens a fresh stream (no stale one is reused for ever).
        XCTAssertThrowsError(try engine.start())
        XCTAssertEqual(engine.streamsCreated, 2)
        XCTAssertFalse(engine.hasStream)

        // The device recovers: the next start succeeds on a newly opened stream.
        engine.startHook = nil
        try engine.start()
        XCTAssertEqual(engine.streamsCreated, 3)
        XCTAssertTrue(engine.isRunning)
        engine.stop()
    }

    func testTheCueEngineNeverFallsBackToTheDefaultDevice() throws {
        try requireEndpoint()
        let bogus = AudioDeviceRegistry.shared.deviceID(forEndpoint: bogusEndpoint)

        let cue = WASAPIOutputHost(isCue: true)
        try cue.setDevice(bogus)
        XCTAssertThrowsError(try cue.start(), "the headphone device cannot be opened: stay stopped")
        XCTAssertFalse(cue.isRunning)
        XCTAssertFalse(cue.hasStream, "no stream (in particular none on the speakers) was opened")
        XCTAssertEqual(cue.streamsCreated, 0)

        let noDevice = WASAPIOutputHost(isCue: true)
        XCTAssertThrowsError(try noDevice.start(), "a cue engine without a device does not open the default one")
        XCTAssertEqual(noDevice.streamsCreated, 0)

        // The master, in the same situation, follows the system default like the Mac.
        let master = WASAPIOutputHost()
        try master.setDevice(bogus)
        try master.start()
        XCTAssertTrue(master.isRunning)
        XCTAssertEqual(master.streamsCreated, 1)
        master.stop()
    }

    func testAFailedCueStartInTheDualDeckEngineIsHarmless() throws {
        try requireEndpoint()
        let bogus = AudioDeviceRegistry.shared.deviceID(forEndpoint: bogusEndpoint)
        let engine = DualDeckAudioEngine()
        try engine.start()
        defer { engine.stop() }
        // Routing the cue to a device that cannot be opened: no throw, no crash, no retry loop, master unaffected.
        XCTAssertNoThrow(try engine.setCueOutputDevice(bogus))
        let before = engine.outputStats.renderedFrames
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertGreaterThan(engine.outputStats.renderedFrames, before, "the master keeps rendering")
        // Clearing it again works.
        XCTAssertNoThrow(try engine.setCueOutputDevice(nil))
    }

    func testDefaultDeviceChangeMakesTheMasterReopenOnTheNewDefault() throws {
        try requireEndpoint()
        let host = WASAPIOutputHost()
        let fired = CallCounter()
        let onMain = CallCounter()
        host.onInterrupted = {
            if Thread.isMainThread { onMain.increment() }
            fired.increment()
        }
        try host.start()
        XCTAssertGreaterThanOrEqual(lyra_output_default_followers(), 1)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 1)
        XCTAssertEqual(host.streamsCreated, 1)

        lyra_output_simulate_default_changed()
        pumpMain(until: fired.count >= 1)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(onMain.count, 1, "onInterrupted is delivered on the main queue")
        XCTAssertFalse(host.isRunning, "the stream counts as dead after the system default moved")

        // The engine's recoverOutput() calls start(): the host reopens on whatever the default is now.
        try host.start()
        XCTAssertEqual(host.streamsCreated, 2)
        XCTAssertTrue(host.isRunning)
        host.stop()
    }

    func testBackToBackDeadStreamEventsRaiseOneRecovery() throws {
        try requireEndpoint()
        let host = WASAPIOutputHost()
        let fired = CallCounter()
        host.onInterrupted = { fired.increment() }
        try host.start()
        // A removed default device raises several events in a row; one recovery is enough.
        lyra_output_simulate_default_changed()
        lyra_output_simulate_default_changed()
        lyra_output_simulate_default_changed()
        pumpMain(until: fired.count >= 1)
        pumpMain(until: false, timeout: 0.2)
        XCTAssertEqual(fired.count, 1)
        // Recovery reopens the stream; after that a new change is a new event.
        try host.start()
        XCTAssertEqual(host.streamsCreated, 2)
        lyra_output_simulate_default_changed()
        pumpMain(until: fired.count >= 2)
        XCTAssertEqual(fired.count, 2)
        host.stop()
    }

    func testAnInterruptionBeforeAnyoneListensIsDeliveredWhenTheHandlerIsSet() throws {
        try requireEndpoint()
        let host = WASAPIOutputHost()
        try host.start()
        lyra_output_simulate_default_changed()   // nobody listens yet: the stream is marked dead
        XCTAssertFalse(host.isRunning)
        let fired = CallCounter()
        host.onInterrupted = { fired.increment() }
        pumpMain(until: fired.count >= 1)
        XCTAssertEqual(fired.count, 1)
        host.stop()
    }

    func testAStreamAlreadyOnTheNewDefaultIsNotRestarted() throws {
        try requireEndpoint()
        var endpoint: String?
        for i in 0..<lyra_device_count() {
            var id = [CChar](repeating: 0, count: 512), name = [CChar](repeating: 0, count: 256)
            var isDefault: Int32 = 0
            if lyra_device_info(i, &id, 512, &name, 256, &isDefault) == 0, isDefault != 0 { endpoint = String(cString: id) }
        }
        guard let endpoint else { throw XCTSkip("no default device") }
        let engine = WASAPIOutputHost()
        let fired = CallCounter()
        engine.onInterrupted = { fired.increment() }
        try engine.start()
        lyra_output_simulate_default_changed_to(endpoint) // the late notification of a change the stream already follows
        pumpMain(until: fired.count >= 1, timeout: 0.3)
        XCTAssertEqual(fired.count, 0)
        XCTAssertTrue(engine.isRunning)
        engine.stop()
    }

    func testDroppingTheLastReferenceFromADefaultChangedCallbackIsSafe() throws {
        try requireEndpoint()
        final class Holder: @unchecked Sendable {
            var engine: WASAPIOutputHost?
            let dropped = CallCounter()
        }
        let holder = Holder()
        weak var weakEngine: WASAPIOutputHost?
        do {
            let engine = WASAPIOutputHost()
            weakEngine = engine
            engine.onInterrupted = { [holder] in
                // On the main queue, after the event callback returned: release the host's last owner. The
                // host (and the stream's destroy) goes away right here and must not deadlock.
                holder.engine = nil
                holder.dropped.increment()
            }
            holder.engine = engine
            try engine.start()
        }
        XCTAssertNotNil(weakEngine)
        lyra_output_simulate_default_changed()
        pumpMain(until: holder.dropped.count >= 1)
        XCTAssertEqual(holder.dropped.count, 1)
        XCTAssertNil(weakEngine)
        let deadline = Date().addingTimeInterval(3)
        // The stream's teardown is handed to a worker (the OS callback is not unregistered from inside a callback).
        while lyra_output_default_followers() > 0 || lyra_output_default_notifications_registered() > 0, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(lyra_output_default_followers(), 0)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 0)
    }

    func testAnEngineOnAnExplicitDeviceIgnoresDefaultChanges() throws {
        try requireEndpoint()
        guard let device = AudioDeviceManager.outputDevices().first else { throw XCTSkip("no devices") }
        let engine = WASAPIOutputHost()
        let fired = CallCounter()
        engine.onInterrupted = { fired.increment() }
        try engine.setDevice(device.id)
        do { try engine.start() } catch { throw XCTSkip("cannot open the first endpoint: \(error)") }
        lyra_output_simulate_default_changed()
        pumpMain(until: fired.count >= 1, timeout: 0.3)
        XCTAssertEqual(fired.count, 0)
        XCTAssertTrue(engine.isRunning)
        engine.stop()
    }

    func testDroppingTheLastReferenceFromTheRenderCallbackIsSafe() throws {
        try requireEndpoint()
        final class Holder: @unchecked Sendable {
            var engine: WASAPIOutputHost?
            let dropped = CallCounter()
        }
        let holder = Holder()
        weak var weakEngine: WASAPIOutputHost?
        do {
            let engine = WASAPIOutputHost()
            weakEngine = engine
            engine.install { [holder] _, _, _ in
                // On the audio thread: release the engine's last owner while its callback is running.
                if holder.engine != nil {
                    holder.engine = nil
                    holder.dropped.increment()
                }
            }
            holder.engine = engine
            try engine.start()
        } // the test's own reference ends here; `holder` is now the only owner
        let deadline = Date().addingTimeInterval(3)
        while weakEngine != nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(holder.dropped.count, 1)
        XCTAssertNil(weakEngine, "the engine was deinitialised (on the audio thread) without crashing")
        Thread.sleep(forTimeInterval: 0.3) // the C stream thread winds down and frees the stream

        // The process still has a working audio path afterwards.
        let next = WASAPIOutputHost()
        try next.start()
        XCTAssertTrue(next.isRunning)
        next.stop()
    }

    func testListingDevicesReportsTheRealMixFormat() throws {
        let devices = AudioDeviceManager.outputDevices()
        guard !devices.isEmpty else { throw XCTSkip("no render endpoint") }
        for device in devices {
            XCTAssertGreaterThanOrEqual(device.outputChannels, 1)
            XCTAssertGreaterThanOrEqual(device.sampleRate, 8000)
            XCTAssertLessThanOrEqual(device.sampleRate, 384_000)
        }
    }

    func testSettingADeviceListedAfterTheLastListingRefreshesTheRegistry() throws {
        try requireEndpoint()
        // The registry only knows devices from a listing. A fresh id (never listed) is refused...
        let unknown: AudioDeviceID = 0x7FFF_FFF1
        XCTAssertNil(AudioDeviceManager.endpointID(for: unknown))
        XCTAssertThrowsError(try WASAPIOutputHost().setDevice(unknown))
        // ...but a real device that has not been listed yet in this process is found by the one re-enumeration.
        guard let first = AudioDeviceManager.outputDevices().first else { throw XCTSkip("no devices") }
        XCTAssertNotNil(AudioDeviceManager.endpointID(for: first.id))
        XCTAssertNoThrow(try WASAPIOutputHost().setDevice(first.id))
    }
}

/// Runs the main run loop (where `onInterrupted` is delivered) until `condition` holds or `timeout` passes.
private func pumpMain(until condition: @autoclosure () -> Bool, timeout: TimeInterval = 2) {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
#endif
