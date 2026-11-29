#if os(Windows)
import XCTest
import CLyraWinAudio
@testable import LyraDSP

// WindowsOutputEngine: failed-start recovery, the cue engine's no-fallback rule, default-device following
// and teardown from the audio thread. These open real WASAPI streams (silence), so they skip when the
// machine has no render endpoint.

private let bogusEndpoint = "{0.0.0.00000000}.{00000000-0000-0000-0000-000000000000}"

private func requireEndpoint() throws {
    guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
}

final class WindowsOutputEngineTests: XCTestCase {

    func testAStreamThatOpensButCannotStartIsDroppedSoTheNextStartReopensTheDevice() throws {
        try requireEndpoint()
        let engine = WindowsOutputEngine()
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

        let cue = WindowsOutputEngine(isCue: true)
        try cue.setDevice(bogus)
        XCTAssertThrowsError(try cue.start(), "the headphone device cannot be opened: stay stopped")
        XCTAssertFalse(cue.isRunning)
        XCTAssertFalse(cue.hasStream, "no stream (in particular none on the speakers) was opened")
        XCTAssertEqual(cue.streamsCreated, 0)

        let noDevice = WindowsOutputEngine(isCue: true)
        XCTAssertThrowsError(try noDevice.start(), "a cue engine without a device does not open the default one")
        XCTAssertEqual(noDevice.streamsCreated, 0)

        // The master, in the same situation, follows the system default like the Mac.
        let master = WindowsOutputEngine()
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
        let engine = WindowsOutputEngine()
        let changed = expectation(description: "default changed")
        engine.onDefaultDeviceChanged = { changed.fulfill() }
        try engine.start()
        XCTAssertGreaterThanOrEqual(lyra_output_default_followers(), 1)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 1)
        XCTAssertEqual(engine.streamsCreated, 1)

        lyra_output_simulate_default_changed()
        wait(for: [changed], timeout: 2)
        XCTAssertFalse(engine.isRunning, "the stream counts as dead after the system default moved")

        // recoverOutput() calls start(): the engine reopens on whatever the default is now.
        try engine.start()
        XCTAssertEqual(engine.streamsCreated, 2)
        XCTAssertTrue(engine.isRunning)
        engine.stop()
    }

    func testBackToBackDeadStreamEventsRaiseOneRecovery() throws {
        try requireEndpoint()
        let engine = WindowsOutputEngine()
        let fired = CallCounter()
        engine.onDefaultDeviceChanged = { fired.increment() }
        engine.onDeviceLost = { fired.increment() }
        try engine.start()
        // A removed default device raises several events in a row; one recovery is enough.
        lyra_output_simulate_default_changed()
        lyra_output_simulate_default_changed()
        lyra_output_simulate_default_changed()
        XCTAssertEqual(fired.count, 1)
        // Recovery reopens the stream; after that a new change is a new event.
        try engine.start()
        XCTAssertEqual(engine.streamsCreated, 2)
        lyra_output_simulate_default_changed()
        XCTAssertEqual(fired.count, 2)
        engine.stop()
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
        let engine = WindowsOutputEngine()
        let fired = CallCounter()
        engine.onDefaultDeviceChanged = { fired.increment() }
        try engine.start()
        lyra_output_simulate_default_changed_to(endpoint) // the late notification of a change the stream already follows
        XCTAssertEqual(fired.count, 0)
        XCTAssertTrue(engine.isRunning)
        engine.stop()
    }

    func testDroppingTheLastReferenceFromADefaultChangedCallbackIsSafe() throws {
        try requireEndpoint()
        final class Holder: @unchecked Sendable {
            var engine: WindowsOutputEngine?
            let dropped = CallCounter()
        }
        let holder = Holder()
        weak var weakEngine: WindowsOutputEngine?
        do {
            let engine = WindowsOutputEngine()
            weakEngine = engine
            engine.onDefaultDeviceChanged = { [holder] in
                // Inside the notification dispatch: release the engine's last owner. The event thunk does not
                // retain, so deinit (and the stream's destroy) runs right here and must not deadlock.
                holder.engine = nil
                holder.dropped.increment()
            }
            holder.engine = engine
            try engine.start()
        }
        XCTAssertNotNil(weakEngine)
        lyra_output_simulate_default_changed()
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
        let engine = WindowsOutputEngine()
        let fired = CallCounter()
        engine.onDefaultDeviceChanged = { fired.increment() }
        try engine.setDevice(device.id)
        do { try engine.start() } catch { throw XCTSkip("cannot open the first endpoint: \(error)") }
        lyra_output_simulate_default_changed()
        XCTAssertEqual(fired.count, 0)
        XCTAssertTrue(engine.isRunning)
        engine.stop()
    }

    func testDroppingTheLastReferenceFromTheRenderCallbackIsSafe() throws {
        try requireEndpoint()
        final class Holder: @unchecked Sendable {
            var engine: WindowsOutputEngine?
            let dropped = CallCounter()
        }
        let holder = Holder()
        weak var weakEngine: WindowsOutputEngine?
        do {
            let engine = WindowsOutputEngine()
            weakEngine = engine
            engine.renderHandler = { [holder] _, _ in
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
        let next = WindowsOutputEngine()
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
        XCTAssertThrowsError(try WindowsOutputEngine().setDevice(unknown))
        // ...but a real device that has not been listed yet in this process is found by the one re-enumeration.
        guard let first = AudioDeviceManager.outputDevices().first else { throw XCTSkip("no devices") }
        XCTAssertNotNil(AudioDeviceManager.endpointID(for: first.id))
        XCTAssertNoThrow(try WindowsOutputEngine().setDevice(first.id))
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
#endif
