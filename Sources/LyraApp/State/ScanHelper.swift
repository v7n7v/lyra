import Foundation
import LyraCore

/// Runs the silent read-ahead player (`LyraAgentScan`, `ScanController`) and talks to it over its standard input and
/// output, one JSON object per line. Reports arrive on the main actor in the order they were sent; nothing from a
/// helper that was stopped or replaced ever arrives.
@MainActor
final class ScanHelper {
    var onReport: ((ScanReport) -> Void)?
    /// The helper ended on its own.
    var onExit: (() -> Void)?

    private var process: Process?
    private var input: Input?
    private var generation = 0

    var isRunning: Bool { process != nil }

    /// The bundled helper app. There is none in an unbundled development run, which cannot listen to audio anyway.
    static let bundledExecutable: URL? = {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LyraAgentScan.app/Contents/MacOS/LyraAgentScan")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }()

    func start(_ executable: URL, arguments: [String] = ["--scan"]) throws {
        stop()
        generation += 1
        let mine = generation
        let process = Process()
        let toHelper = Pipe(), fromHelper = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = toHelper
        process.standardOutput = fromHelper
        process.standardError = FileHandle.standardError
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.ended(mine) } }
        }
        try process.run()
        self.process = process
        input = Input(toHelper.fileHandleForWriting)
        let output = fromHelper.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var lines = LineSplitter()
            while true {
                let data = output.availableData
                if data.isEmpty { return }
                let reports = lines.add(data).compactMap { try? JSONDecoder().decode(ScanReport.self, from: $0) }
                guard !reports.isEmpty else { continue }
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == mine else { return }
                        for report in reports where self.generation == mine { self.onReport?(report) }
                    }
                }
            }
        }
    }

    func send(_ request: ScanRequest) { input?.send(request) }

    /// Asks the helper to go quiet and end; it ends by itself should the request never reach it.
    func stop() {
        guard let process else { return }
        generation += 1
        self.process = nil
        input?.send(.quit)
        input?.close()
        input = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { process.terminate() } }
    }

    /// The app is about to end: does not return before the helper is gone (a second at most).
    func stopNow() {
        guard let process else { return }
        stop()
        let deadline = Date().addingTimeInterval(1.2)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        if process.isRunning { process.terminate() }
    }

    private func ended(_ which: Int) {
        guard which == generation, process != nil else { return }
        generation += 1
        process = nil
        input?.close()
        input = nil
        onExit?()
    }

    /// The helper's standard input. Written on a queue of its own: a helper that stopped reading never holds up the app.
    private final class Input: @unchecked Sendable {
        private let handle: FileHandle
        private let queue = DispatchQueue(label: "lyra.scan.requests")

        init(_ handle: FileHandle) {
            self.handle = handle
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        }

        func send(_ request: ScanRequest) {
            guard let line = try? JSONEncoder().encode(request) else { return }
            queue.async { [handle] in try? handle.write(contentsOf: line + [0x0A]) }
        }

        func close() { queue.async { [handle] in try? handle.close() } }
    }
}
