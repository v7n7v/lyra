import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
import LyraCore
import LyraDSP

// LyraWinMixCheck [fileA] [fileB] [--seconds N] [--offline]
//
// Plays a two-deck mix through the real DualDeckAudioEngine on the default output device: deck A alone, then
// deck B joins and a crossfade runs while B's low EQ comes up, A's filter sweeps and an FX is switched on for a
// few seconds. Meanwhile deck B also runs the key-lock time-stretcher: 1.06x for a quarter of the run, then
// 0.94x for another quarter (so even a 10 ms-period run exercises the stretcher's render cost), and is put
// back to normal speed afterwards. The master is recorded to WAV. Prints the output stream's health every
// second and ends with a PASS/FAIL line (PASS = zero underruns and the rendered frame count matching wall time).

func say(_ text: String) {
    print(text)
    fflush(stdout)
}

var files: [String] = []
var seconds = 20.0
var offline = false
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--seconds":
        guard let text = arguments.first, let value = Double(text), value >= 6 else {
            say("--seconds needs a number >= 6")
            exit(2)
        }
        seconds = value
        arguments.removeFirst()
    case "--offline":
        offline = true
    default:
        files.append(argument)
    }
}
if offline {
    say("note: --offline is ignored; the offline renderer is internal to LyraDSP (see Tests/LyraWinDSPTests)")
}

// MARK: - Test tracks

/// 120 BPM, long enough to outlast the run (at least 30 s): a pitched kick on every beat, a noise hat on
/// every off-beat 8th and a bass note per bar.
func writeTestTrack(named name: String, bassHz: Double, seconds: Double, in directory: URL) throws -> URL {
    let rate = 48_000.0
    let frames = Int(max(30, seconds + 5) * rate)
    let samplesPerBeat = Int(rate * 0.5)
    var left = [Float](repeating: 0, count: frames)
    var noise: UInt32 = 12345
    for frame in 0..<frames {
        let beatPosition = frame % samplesPerBeat
        let t = Double(beatPosition) / rate
        // Kick: sine sweeping 130 -> 45 Hz with a fast decay.
        let kickPhase = 2 * Double.pi * (45 * t + (85 / 30) * (1 - exp(-30 * t)))
        var sample = 0.7 * sin(kickPhase) * exp(-9 * t)
        // Hat on the off-beat eighth.
        let eighthPosition = (frame + samplesPerBeat / 2) % samplesPerBeat
        let h = Double(eighthPosition) / rate
        noise = noise &* 1_664_525 &+ 1_013_904_223
        let white = Double(Int32(bitPattern: noise)) / Double(Int32.max)
        sample += 0.15 * white * exp(-60 * h)
        // Bass: one note per bar (2 s), plucked.
        let barTime = Double(frame % (samplesPerBeat * 4)) / rate
        sample += 0.3 * sin(2 * Double.pi * bassHz * barTime) * exp(-1.2 * barTime)
        left[frame] = Float(max(-1, min(1, sample)))
    }
    let url = directory.appendingPathComponent("\(name).wav")
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
        throw NSError(domain: "LyraWinMixCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot allocate test audio"])
    }
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<2 {
        let destination = buffer.floatChannelData![channel]
        left.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: frames) }
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    return url
}

var urlA: URL
var urlB: URL
let work = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-mixcheck-\(UUID().uuidString)")
do {
    if files.count >= 2 {
        urlA = URL(fileURLWithPath: files[0])
        urlB = URL(fileURLWithPath: files[1])
    } else {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        urlA = files.count == 1 ? URL(fileURLWithPath: files[0]) : try writeTestTrack(named: "track-a", bassHz: 55, seconds: seconds, in: work)
        urlB = try writeTestTrack(named: "track-b", bassHz: 82.41, seconds: seconds, in: work)
        say("synthesised test tracks in \(work.path)")
    }
} catch {
    say("FAIL: cannot prepare the test tracks: \(error.localizedDescription)")
    exit(1)
}

// MARK: - Engine

let engine = DualDeckAudioEngine()
do {
    let a = try await engine.decodeLocalTrack(url: urlA)
    let b = try await engine.decodeLocalTrack(url: urlB)
    engine.installLocalTrack(a, deck: .a)
    engine.installLocalTrack(b, deck: .b)
    say("deck A: \(a.overview.title) \(String(format: "%.1f", a.overview.duration)) s, about \(Int(a.overview.estimatedBPM.rounded())) BPM")
    say("deck B: \(b.overview.title) \(String(format: "%.1f", b.overview.duration)) s, about \(Int(b.overview.estimatedBPM.rounded())) BPM")
} catch {
    say("FAIL: cannot decode the tracks (is the Media Foundation layer available?): \(error.localizedDescription)")
    exit(1)
}

var paramsA = DeckChannelParams(channelFader: 1)
var paramsB = DeckChannelParams(channelFader: 1)
var master = MasterMixerParams(crossfader: -1, masterVolume: 0.9)
engine.updateDeckParams(.a, paramsA)
engine.updateDeckParams(.b, paramsB)
engine.updateMasterParams(master)

do {
    try engine.start()
} catch {
    say("FAIL: cannot start the output stream: \(error.localizedDescription)")
    exit(1)
}

var recordingURL: URL?
do {
    recordingURL = try engine.startRecording()
} catch {
    say("note: recording unavailable: \(error.localizedDescription)")
}

engine.localPlayer(for: .a).isPlaying = true

let started = Date()
var lastReport = 0.0
var bStarted = false
let startOfFade = seconds * 0.3
let endOfFade = seconds * 0.7
let fxStart = seconds * 0.45
let fxEnd = fxStart + 3
// Key-lock tempo phases on deck B: 0 = untouched, 1 = 1.06x, 2 = 0.94x, 3 = back to 1.0x (key lock off).
let tempoUp = seconds * 0.25
let tempoDown = seconds * 0.5
let tempoEnd = seconds * 0.75
var tempoPhase = 0

while true {
    let t = Date().timeIntervalSince(started)
    if t >= seconds { break }

    if !bStarted && t >= seconds * 0.2 {
        bStarted = true
        engine.localPlayer(for: .b).isPlaying = true
        say(String(format: "%5.1fs  deck B starts", t))
    }
    let wantedPhase = t < tempoUp ? 0 : (t < tempoDown ? 1 : (t < tempoEnd ? 2 : 3))
    if wantedPhase != tempoPhase {
        tempoPhase = wantedPhase
        let player = engine.localPlayer(for: .b)
        switch tempoPhase {
        case 1:
            player.keyLockEnabled = true
            player.playbackRate = 1.06
            say(String(format: "%5.1fs  deck B: key lock on, tempo 1.06x", t))
        case 2:
            player.playbackRate = 0.94
            say(String(format: "%5.1fs  deck B: key lock on, tempo 0.94x", t))
        case 3:
            player.playbackRate = 1.0
            player.keyLockEnabled = false
            say(String(format: "%5.1fs  deck B: tempo back to 1.00x, key lock off", t))
        default:
            break
        }
    }
    let progress = Float(min(1, max(0, (t - startOfFade) / (endOfFade - startOfFade))))
    master.crossfader = -1 + 2 * progress
    paramsB.eqLow = progress                      // B's lows come in over the fade
    paramsB.eqLow = max(0, paramsB.eqLow)
    paramsA.filter = 0.6 * progress               // A is high-passed away
    paramsA.fxEnabled = t >= fxStart && t < fxEnd
    paramsA.fxMode = .echoOut
    paramsA.fxWet = 0.4
    engine.updateDeckParams(.a, paramsA)
    engine.updateDeckParams(.b, paramsB)
    engine.updateMasterParams(master)

    if t - lastReport >= 1 {
        lastReport = t
        let stats = engine.outputStats
        let peak = max(engine.telemetrySnapshot().masterPeakLeft, engine.telemetrySnapshot().masterPeakRight)
        say(String(format: "%5.1fs  xfade %+.2f  period %d  buffer %d  underruns %llu  rendered %llu  peak %.2f",
                     t, master.crossfader, stats.periodFrames, stats.bufferFrames, stats.underruns,
                     stats.renderedFrames, peak))
    }
    try? await Task.sleep(for: .milliseconds(20))
}

let wall = Date().timeIntervalSince(started)
let finalStats = engine.outputStats
let recorded = engine.stopRecording()
engine.stop()

let expectedFrames = wall * 48_000
let drift = abs(Double(finalStats.renderedFrames) - expectedFrames) / 48_000
say(String(format: "wall %.2f s, rendered %llu frames (%.2f s), difference %.3f s",
             wall, finalStats.renderedFrames, Double(finalStats.renderedFrames) / 48_000, drift))
if let recorded { say("recording: \(recorded.path)") }
_ = recordingURL
try? FileManager.default.removeItem(at: work)

let pass = finalStats.underruns == 0 && finalStats.renderedFrames > 0 && drift < 0.5
say(pass
    ? "PASS: 0 underruns at a \(finalStats.periodFrames)-frame period, rendered frames match wall time"
    : "FAIL: underruns \(finalStats.underruns), rendered \(finalStats.renderedFrames) frames, wall-time difference \(String(format: "%.3f", drift)) s")
exit(pass ? 0 : 1)
