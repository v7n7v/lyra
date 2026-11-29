import XCTest
import Foundation
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// One WARP (software) device shared by the console tests, so they run without a GPU.
enum StageTestEnv {
    nonisolated(unsafe) static let graphics: Graphics = {
        guard let g = Graphics(forceWARP: true) else { fatalError("WARP device unavailable") }
        return g
    }()

    @MainActor static func headlessWindow(_ w: Double, _ h: Double, scale: Double = 1) -> Window {
        Window(headlessGraphics: graphics, size: Size(w, h), scale: scale)
    }

    /// Where screenshots go: `LYRA_SCREENSHOT_DIR` when set (the scratchpad), else the temp folder.
    static var screenshotDirectory: URL {
        let path = ProcessInfo.processInfo.environment["LYRA_SCREENSHOT_DIR"]
        let url = path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A unique scratch directory per test.
final class ConsoleSandbox: @unchecked Sendable {
    let directory: URL
    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-console-" + UUID().uuidString.lowercased().prefix(8), isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    var suiteName: String { "lyra.isolated." + directory.lastPathComponent }

    /// The model's crate store is the app's real one (`crates.json` in Application Support; the model has no way to point
    /// it elsewhere), so a test removes every crate it made, and leaves the others alone.
    private var cleanups: [@MainActor @Sendable () -> Void] = []
    @MainActor func track(_ model: StudioViewModel) {
        let crates = model.trackLibrary.crates
        let before = Set(crates.crates.map(\.id))
        cleanups.append {
            for crate in crates.crates where !before.contains(crate.id) { crates.delete(crate.id) }
            crates.flush()
        }
    }

    func cleanUp() {
        let run = cleanups
        cleanups = []
        MainActor.assumeIsolated { for c in run { c() } }
        try? FileManager.default.removeItem(at: directory)
        if let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] {
            try? FileManager.default.removeItem(atPath: local + "\\" + suiteName + ".plist")
        }
    }
}

final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func bump() { lock.lock(); n += 1; lock.unlock() }
}

/// Polls `condition` on the main actor, draining the main queue (finished background work lands there).
@MainActor
@discardableResult
func pumpUntil(_ timeout: Double = 10, _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
               _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        drainMainQueue()
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 15_000_000)
    }
    drainMainQueue()
    if condition() { return true }
    XCTFail("timed out after \(timeout) s waiting for: \(message)", file: file, line: line)
    return false
}

extension Window {
    /// Renders the tree offscreen and writes it as a PNG; returns the path. The pixels are premultiplied BGRA.
    @discardableResult
    func writeScreenshot(_ name: String) -> String? {
        guard let bmp = renderToBitmap() else { return nil }
        let path = StageTestEnv.screenshotDirectory.appendingPathComponent(name + ".png").path
        return bmp.savePNG(path) ? path : nil
    }

    func pixelBuffer() -> (width: Int, height: Int, data: [UInt8])? {
        guard let bmp = renderToBitmap(), let d = bmp.readPixels() else { return nil }
        let s = bmp.pixelSize
        return (s.width, s.height, d)
    }
}

// MARK: - Synthetic waveforms and tracks

enum TestWaveforms {
    /// A waveform shaped like dance music: a bass-heavy kick on every beat, hats between, mids in the "vocal" bars and a
    /// breakdown (no bass) in bars 13...15. Columns are at `WaveformData.columnsPerSecond`.
    static func data(seconds: Double, bpm: Double = 128) -> WaveformData {
        let cps = WaveformData.columnsPerSecond
        let n = Int(seconds * cps)
        let spb = 60 / bpm
        var columns: [WaveformColumn] = []
        columns.reserveCapacity(n)
        for i in 0..<n {
            let t = Double(i) / cps
            let beat = t / spb
            let within = (beat - beat.rounded(.down)) * spb
            let bar = Int(beat / 4)
            let breakdown = (12..<15).contains(bar % 24)
            let kick = breakdown ? 0 : exp(-within * 11)
            let hat = exp(-(within - spb / 2).magnitude * 30) * 0.5
            let vocal = (bar % 8) >= 4 || breakdown ? 0.55 + 0.2 * sin(t * 1.7) : 0.12
            let low = min(1, kick * 0.95 + (breakdown ? 0 : 0.18))
            let mid = min(1, vocal * (0.4 + 0.6 * exp(-within * 3)))
            let high = min(1, hat + 0.08)
            func enc(_ v: Double) -> UInt8 { WaveformData.encode(Float(max(0, min(1, v)))) }
            let peak = min(1, max(low, mid, high) * 1.05)
            let rms = min(1, (low * low + mid * mid + high * high).squareRoot() * 0.6)
            columns.append(WaveformColumn(lowPeak: enc(low), lowRMS: enc(low * 0.7), midPeak: enc(mid), midRMS: enc(mid * 0.7),
                                          highPeak: enc(high), highRMS: enc(high * 0.7), peak: enc(peak), rms: enc(rms)))
        }
        return WaveformData(duration: seconds, columns: columns)
    }

    /// A 22.05 kHz mono 16-bit WAV with the same structure as `data(…)`, for tests that load a real file.
    static func writeTrack(named name: String, bpm: Double, seconds: Double, in directory: URL) throws -> URL {
        let rate = 22_050
        let frames = Int(seconds * Double(rate))
        let spb = 60 / bpm
        var samples = [Int16](repeating: 0, count: frames)
        var noise: UInt32 = 987_654_321
        var lastWhite = 0.0
        for frame in 0..<frames {
            let t = Double(frame) / Double(rate)
            let beat = t / spb
            let within = (beat - beat.rounded(.down)) * spb
            let bar = Int(beat / 4)
            let breakdown = (12..<15).contains(bar % 24)
            var v = 0.0
            if !breakdown {
                let phase = 2 * Double.pi * (52 * within + (90 / 28) * (1 - exp(-28 * within)))
                v += 0.75 * sin(phase) * exp(-8 * within)
                v += 0.18 * sin(2 * Double.pi * 55 * t)
            }
            if (bar % 8) >= 4 || breakdown {
                let env = 0.5 + 0.3 * sin(t * 1.7)
                v += 0.20 * env * (sin(2 * Double.pi * 660 * t) + 0.6 * sin(2 * Double.pi * 990 * t) + 0.4 * sin(2 * Double.pi * 1480 * t))
            }
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let white = Double(Int32(bitPattern: noise)) / Double(Int32.max)
            let hp = white - lastWhite
            lastWhite = white
            let off = abs(within - spb / 2)
            v += 0.22 * hp * exp(-off * 35)
            samples[frame] = Int16(max(-1, min(1, v)) * 30_000)
        }
        let url = directory.appendingPathComponent(name + ".wav")
        try NarrationDecoder.wavData(samples: samples, channels: 1, sampleRate: rate).write(to: url)
        return url
    }
}
