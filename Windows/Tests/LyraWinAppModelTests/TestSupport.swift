import Foundation
import XCTest
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// A unique scratch directory per test, removed (with the UserDefaults suite file the isolated environment makes)
/// by `cleanUp()`.
final class Sandbox: @unchecked Sendable {
    let directory: URL

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-winmodel-" + UUID().uuidString.lowercased().prefix(8), isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var suiteName: String { "lyra.isolated." + directory.lastPathComponent }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        if let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] {
            try? FileManager.default.removeItem(atPath: local + "\\" + suiteName + ".plist")
        }
    }
}

/// Polls `condition` on the main actor until it holds or `timeout` seconds pass.
@MainActor
@discardableResult
func waitUntil(_ timeout: Double = 10, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
               _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    if condition() { return true }
    XCTFail("timed out after \(timeout) s waiting for: \(message)", file: file, line: line)
    return false
}

/// Renders the engine offline (no audio device) in the background at `speed` times real time, so engine-clock
/// driven things (transitions, playheads) advance while the test awaits.
final class OfflinePump: @unchecked Sendable {
    private let engine: DualDeckAudioEngine
    private let speed: Double
    private var running = true
    private let lock = NSLock()
    private var thread: Thread?
    /// Peak of everything rendered since the last `takePeak()`.
    private var peak: Float = 0

    init(engine: DualDeckAudioEngine, speed: Double = 4) {
        self.engine = engine
        self.speed = speed
        let thread = Thread { [weak self] in self?.run() }
        thread.stackSize = 8 << 20
        self.thread = thread
        thread.start()
    }

    private func run() {
        let tick = 0.025
        let frames = Int(48_000 * tick * speed)
        while true {
            lock.lock(); let go = running; lock.unlock()
            if !go { return }
            let out = engine.renderOfflineForTesting(frames: frames)
            var p: Float = 0
            for i in 0..<out.left.count { p = max(p, abs(out.left[i]), abs(out.right[i])) }
            lock.lock(); peak = max(peak, p); lock.unlock()
            Thread.sleep(forTimeInterval: tick)
        }
    }

    func takePeak() -> Float {
        lock.lock(); defer { lock.unlock() }
        let value = peak
        peak = 0
        return value
    }

    func stop() {
        lock.lock(); running = false; lock.unlock()
    }
}

enum TestAudio {
    /// A stereo 16-bit WAV: a kick on every beat (`bpm`), a short noise hat on every off-beat, so tempo analysis
    /// finds `bpm` and the track has real level.
    @discardableResult
    static func writeClickTrack(named name: String, bpm: Double = 120, seconds: Double = 24, rate: Int = 48_000,
                                amplitude: Double = 0.7, in directory: URL) throws -> URL {
        let frames = Int(seconds * Double(rate))
        let samplesPerBeat = Double(rate) * 60.0 / bpm
        var samples = [Int16](repeating: 0, count: frames * 2)
        var noise: UInt32 = 12345
        for frame in 0..<frames {
            let beat = Double(frame) / samplesPerBeat
            let within = (beat - beat.rounded(.down)) * samplesPerBeat / Double(rate)   // seconds since the beat
            let kickPhase = 2 * Double.pi * (50 * within + (80 / 30) * (1 - exp(-30 * within)))
            var value = amplitude * sin(kickPhase) * exp(-9 * within)
            let offBeat = ((beat + 0.5) - (beat + 0.5).rounded(.down)) * samplesPerBeat / Double(rate)
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let white = Double(Int32(bitPattern: noise)) / Double(Int32.max)
            value += 0.12 * white * exp(-60 * offBeat)
            let s = Int16(max(-1, min(1, value)) * 32000)
            samples[frame * 2] = s
            samples[frame * 2 + 1] = s
        }
        let url = directory.appendingPathComponent(name + ".wav")
        try NarrationDecoder.wavData(samples: samples, channels: 2, sampleRate: rate).write(to: url)
        return url
    }

    /// A constant tone (for level checks).
    @discardableResult
    static func writeTone(named name: String, seconds: Double = 8, rate: Int = 48_000, amplitude: Double = 0.5,
                          in directory: URL) throws -> URL {
        let frames = Int(seconds * Double(rate))
        var samples = [Int16](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let s = Int16(amplitude * sin(2 * Double.pi * 440 * Double(frame) / Double(rate)) * 32000)
            samples[frame * 2] = s
            samples[frame * 2 + 1] = s
        }
        let url = directory.appendingPathComponent(name + ".wav")
        try NarrationDecoder.wavData(samples: samples, channels: 2, sampleRate: rate).write(to: url)
        return url
    }
}

/// The built `LyraWinFakeAgent.exe` (next to the test bundle in the build folder).
func fakeAgentURL() throws -> URL {
    var folders: [URL] = []
    if let main = Bundle.main.executableURL { folders.append(main.deletingLastPathComponent()) }
    folders.append(Bundle.main.bundleURL.deletingLastPathComponent())
    for folder in folders {
        let url = folder.appendingPathComponent("LyraWinFakeAgent.exe")
        if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    throw XCTSkip("LyraWinFakeAgent.exe not built next to the tests (run `swift build` first)")
}

final class StringLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return count }
        set { lock.lock(); count = newValue; lock.unlock() }
    }
}
