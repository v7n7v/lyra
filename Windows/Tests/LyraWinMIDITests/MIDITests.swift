import CLyraWinMIDI
import Foundation
import XCTest
@testable import LyraWinAppModel

final class MIDIParsingTests: XCTestCase {
    func testControlChangeParses() {
        let m = MIDIMessage.parse(status: 0xB2, data1: 7, data2: 100)
        XCTAssertEqual(m, MIDIMessage(channel: 2, isNote: false, number: 7, value: 100, isNoteOn: false))
    }

    func testNoteOnOffAndVelocityZero() {
        XCTAssertEqual(MIDIMessage.parse(status: 0x90, data1: 36, data2: 127)?.isNoteOn, true)
        XCTAssertEqual(MIDIMessage.parse(status: 0x90, data1: 36, data2: 0)?.isNoteOn, false)
        let off = MIDIMessage.parse(status: 0x83, data1: 36, data2: 64)
        XCTAssertEqual(off?.isNoteOn, false)
        XCTAssertEqual(off?.isNote, true)
        XCTAssertEqual(off?.channel, 3)
    }

    func testOtherMessagesAreIgnored() {
        XCTAssertNil(MIDIMessage.parse(status: 0xE0, data1: 0, data2: 64)) // pitch bend
        XCTAssertNil(MIDIMessage.parse(status: 0xC0, data1: 5, data2: 0)) // program change
        XCTAssertNil(MIDIMessage.parse(status: 0xF8, data1: 0, data2: 0)) // clock
        XCTAssertNil(MIDIMessage.parse(status: 0xA0, data1: 5, data2: 9)) // poly pressure
    }

    func testMappingResolvesBindingsAndScalesValues() {
        let bindings: [MIDIControlTarget: MIDIBinding] = [
            .crossfader: MIDIBinding(channel: 0, isNote: false, number: 8),
            .deckAPlay: MIDIBinding(channel: 1, isNote: true, number: 36)
        ]
        let cc = MIDIMessage.parse(status: 0xB0, data1: 8, data2: 127)!
        XCTAssertEqual(MIDIMapping.action(for: cc, bindings: bindings), .control(.crossfader, 1.0))
        let half = MIDIMessage.parse(status: 0xB0, data1: 8, data2: 0)!
        XCTAssertEqual(MIDIMapping.action(for: half, bindings: bindings), .control(.crossfader, 0.0))

        let on = MIDIMessage.parse(status: 0x91, data1: 36, data2: 90)!
        XCTAssertEqual(MIDIMapping.action(for: on, bindings: bindings), .trigger(.deckAPlay))
        let off = MIDIMessage.parse(status: 0x81, data1: 36, data2: 0)!
        XCTAssertNil(MIDIMapping.action(for: off, bindings: bindings))

        // Wrong channel, wrong kind, unbound number: nothing.
        XCTAssertNil(MIDIMapping.action(for: MIDIMessage.parse(status: 0xB1, data1: 8, data2: 5)!, bindings: bindings))
        XCTAssertNil(MIDIMapping.action(for: MIDIMessage.parse(status: 0x90, data1: 8, data2: 5)!, bindings: bindings))
        XCTAssertNil(MIDIMapping.action(for: MIDIMessage.parse(status: 0xB0, data1: 9, data2: 5)!, bindings: bindings))
    }
}

final class MIDIControllerTests: XCTestCase {
    @MainActor
    private func temporaryBindingsURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-midi-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("midi_bindings.json")
    }

    @MainActor
    func testLearnBindsPersistsAndRestores() async throws {
        let url = temporaryBindingsURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let controller = WinMMMIDIController(bindingsURL: url, monitorsDevices: false)

        controller.beginLearn(target: .deckBFader)
        XCTAssertEqual(controller.learningTarget, .deckBFader)
        controller.handle(status: 0xB4, data1: 21, data2: 64)
        XCTAssertNil(controller.learningTarget)
        XCTAssertEqual(controller.bindings[.deckBFader], MIDIBinding(channel: 4, isNote: false, number: 21))
        XCTAssertEqual(controller.lastMIDIActivity, "Bound Deck B Fader → CC 21 ch 5")

        let restored = WinMMMIDIController(bindingsURL: url, monitorsDevices: false)
        XCTAssertEqual(restored.bindings, controller.bindings)

        restored.clearBinding(for: .deckBFader)
        XCTAssertTrue(WinMMMIDIController(bindingsURL: url, monitorsDevices: false).bindings.isEmpty)
    }

    @MainActor
    func testBoundMessagesFireCallbacks() async throws {
        let controller = WinMMMIDIController(bindingsURL: temporaryBindingsURL(), monitorsDevices: false)
        controller.bindings = [
            .masterVolume: MIDIBinding(channel: 0, isNote: false, number: 7),
            .deckACue: MIDIBinding(channel: 0, isNote: true, number: 40)
        ]
        var changes: [(MIDIControlTarget, Float)] = []
        var triggers: [MIDIControlTarget] = []
        controller.onControlChange = { changes.append(($0, $1)) }
        controller.onTrigger = { triggers.append($0) }

        controller.handle(status: 0xB0, data1: 7, data2: 127)
        controller.handle(status: 0x90, data1: 40, data2: 100)
        controller.handle(status: 0x80, data1: 40, data2: 0)
        controller.handle(status: 0x90, data1: 41, data2: 100) // unbound
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.0, .masterVolume)
        XCTAssertEqual(changes.first?.1, 1.0)
        XCTAssertEqual(triggers, [.deckACue])
        XCTAssertEqual(controller.lastMIDIActivity, "Note 41 ch 1 value 100")
    }

    @MainActor
    func testCancelLearn() async throws {
        let controller = WinMMMIDIController(bindingsURL: temporaryBindingsURL(), monitorsDevices: false)
        controller.beginLearn(target: .crossfader)
        controller.cancelLearn()
        XCTAssertNil(controller.learningTarget)
    }

    @MainActor
    func testDeviceEnumerationWorksWithZeroOrMoreDevices() async throws {
        let names = WinMMMIDIDevices.inputNames()
        XCTAssertEqual(names.count, Int(lyra_midi_in_count()))
        XCTAssertTrue(names.allSatisfy { !$0.isEmpty })
    }

    @MainActor
    func testControllerOpenCloseCycleDoesNotLeakOrCrash() async throws {
        // With no device this only exercises the poller and the empty set; with one it opens and closes it.
        for _ in 0..<20 {
            let controller = WinMMMIDIController(bindingsURL: temporaryBindingsURL(), pollInterval: 0.05)
            XCTAssertEqual(controller.connectedDevices.count, Int(lyra_midi_in_count()))
            controller.refreshDevices()
        }
        try await Task.sleep(nanoseconds: 150_000_000) // pollers fire after their controller is gone
    }

    @MainActor
    func testRawInputOpenCloseCycle() async throws {
        let count = Int(lyra_midi_in_count())
        try XCTSkipIf(count == 0, "no MIDI input device")
        var opened = 0
        for _ in 0..<10 {
            var status: Int32 = 0
            if let input = lyra_midi_in_open(0, { _, _, _, _ in }, nil, &status) {
                opened += 1
                lyra_midi_in_close(input)
            }
        }
        XCTAssertGreaterThan(opened, 0)
    }
}
