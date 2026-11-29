import Foundation
import CLyraWinAudio

// LyraWinToneHelper <frequencyHz> <seconds> [level] [--silent] [--child]
//
// Test helper for the process-loopback tests: plays a sine through the default endpoint with lyra_output for
// `seconds` and exits. `--silent` opens the stream but renders silence. `--child` makes this process spawn a
// copy of itself that plays the tone while this (parent) process plays nothing, so tests can check that a
// capture of the parent's process tree includes its children.

let arguments = Array(CommandLine.arguments.dropFirst())
let positional = arguments.filter { !$0.hasPrefix("--") }
let frequency = positional.count > 0 ? Double(positional[0]) ?? 1000 : 1000
let seconds = positional.count > 1 ? Double(positional[1]) ?? 5 : 5
let level = positional.count > 2 ? Float(positional[2]) ?? 0.05 : 0.05

if arguments.contains("--child") {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [String(frequency), String(seconds), String(level)]
    do { try child.run() } catch {
        FileHandle.standardError.write(Data("cannot spawn child: \(error)\n".utf8))
        exit(2)
    }
    Thread.sleep(forTimeInterval: seconds + 0.5)
    child.terminate()
    exit(0)
}

let state = ToneState(frequency: frequency, level: level, silent: arguments.contains("--silent"))
var hr: Int32 = 0
let output = lyra_output_create(nil, 48_000, 480, renderTone, nil, Unmanaged.passUnretained(state).toOpaque(), &hr)
guard let output, lyra_output_start(output) >= 0 else {
    FileHandle.standardError.write(Data("cannot open output (hr \(hr))\n".utf8))
    exit(1)
}
Thread.sleep(forTimeInterval: seconds)
lyra_output_destroy(output)
exit(0)
