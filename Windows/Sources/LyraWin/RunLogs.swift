import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Self-check logs behind the app's test flags (see main.swift). They only observe the model and press the same
// controls a user would (Autopilot, Skip, loading a track); they print what happened.

/// `--autopilot`: switches Autopilot on and records what it did.
///
/// With `--autopilot A,B` it also queues those two files and asks for the mix once the next track is ready (what the Skip
/// button does). With a bare `--autopilot` (plus `--queue A,B`) nothing is asked for: the mix must start by itself near the
/// end of the playing track. Either way the log shows the phase timeline, where the transition started relative to the end
/// of the outgoing track, when it completed, which deck is on air, and the audio output's underrun count.
@MainActor
final class AutopilotRunLog {
    private struct Sample { var t: Double; var a: DeckUIState; var b: DeckUIState; var crossfader: Float }

    private let model: StudioViewModel
    private let promptsSkips: Bool
    private let exitAfterTransition: Bool
    private let onFinish: () -> Void
    private var cancellable: AnyCancellable?
    private var skipTimer: Timer?
    private var heartbeatTimer: Timer?
    private var sampleTimer: Timer?
    private var finishTimer: Timer?
    private(set) var phases: [String] = []
    private(set) var transitions = 0
    private(set) var completions = 0
    private var skipsSent = 0
    private var lastSkip = 0.0
    private let started = monotonicSeconds()
    private var soloDeck: DeckID?
    private let underrunsAtStart: UInt64
    private var transitionStart: (t: Double, outgoing: DeckID, remaining: Double, position: Double)?
    private var completion: (t: Double, onAir: String, remainingOfOutgoing: Double)?
    private var timeline: [String] = []
    private var finished = false

    init(model: StudioViewModel, paths: [String], promptsSkips: Bool, exitAfterTransition: Bool, onFinish: @escaping () -> Void) {
        self.model = model
        self.promptsSkips = promptsSkips
        self.exitAfterTransition = exitAfterTransition
        self.onFinish = onFinish
        underrunsAtStart = model.audioOutputSummary.underruns
        model.updateAutopilotSettings { $0.style = .crossfade; $0.preferredLengthBeats = 8 }
        if !paths.isEmpty {
            model.queue.append(paths.enumerated().map { index, path in
                QueueItem(source: .local(path: path), title: "autopilot test \(index + 1)", artist: "lyra")
            })
        }
        cancellable = model.autopilot.$phase.sink { [weak self] phase in
            MainActor.assumeIsolated { self?.note(phase) }
        }
        model.toggleAutopilot()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { print(self.heartbeat()) } }
        }
        sampleTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        guard promptsSkips else { return }
        // Ask for the mix as soon as the next track is ready (what the Skip button does), a few times if needed.
        skipTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Once, when the next track is on the idle deck: each Skip re-plans the mix a phrase ahead, so asking
                // again and again would keep pushing it out. A second ask only if the first one got lost.
                guard let self, self.transitions == 0, self.skipsSent < 3 else { return }
                let loaded = self.model.deckA.track != nil && self.model.deckB.track != nil
                guard loaded, monotonicSeconds() - self.lastSkip > 15 else { return }
                self.lastSkip = monotonicSeconds()
                self.skipsSent += 1
                self.model.skipAutopilot()
            }
        }
    }

    private var elapsed: Double { monotonicSeconds() - started }

    private func sample() {
        // The deck that plays on its own is the outgoing one when a transition starts.
        let aOn = model.deckA.isPlaying && model.deckA.track != nil
        let bOn = model.deckB.isPlaying && model.deckB.track != nil
        if aOn != bOn, transitions == 0 { soloDeck = aOn ? .a : .b }
    }

    /// One line of what the model shows (every few seconds): which tracks are where, and the status line.
    func heartbeat() -> String {
        func deck(_ d: DeckUIState) -> String {
            String(format: "%@/%@ %.1f/%.1f", d.track?.title ?? "-", d.isPlaying ? "playing" : "stopped", d.currentTime, d.duration)
        }
        return "lyra: autopilot state \(String(describing: model.autopilot.phase)) A=\(deck(model.deckA)) B=\(deck(model.deckB)) " +
            String(format: "xfade=%+.2f ", model.masterParams.crossfader) + "underruns=\(model.audioOutputSummary.underruns) status=\(model.statusMessage)"
    }

    private func decksLine() -> String {
        let a = model.deckA, b = model.deckB
        return String(format: "A %.1f/%.1f %@, B %.1f/%.1f %@, crossfader %+.2f", a.currentTime, a.duration, a.isPlaying ? "playing" : "stopped",
                      b.currentTime, b.duration, b.isPlaying ? "playing" : "stopped", model.masterParams.crossfader)
    }

    private func note(_ phase: AutopilotPhase) {
        let name = String(describing: phase).split(separator: "(").first.map(String.init) ?? "?"
        guard phases.last != name else { return }
        let previous = phases.last
        phases.append(name)
        let t = elapsed
        print(String(format: "lyra: autopilot %.1fs -> %@", t, name))
        timeline.append(String(format: "%7.1fs  %@  [%@]", t, name, decksLine()))
        if name == "transitioning" {
            transitions += 1
            if transitions == 1 {
                let outgoing = soloDeck ?? (model.deckA.currentTime > model.deckB.currentTime ? .a : .b)
                let d = model.deckState(outgoing)
                transitionStart = (t, outgoing, max(0, d.duration - d.currentTime), d.currentTime)
            }
        } else if previous == "transitioning", completion == nil, name == "playing" || name == "preparing", let start = transitionStart {
            completions += 1
            let incoming: DeckID = start.outgoing == .a ? .b : .a
            let inc = model.deckState(incoming), out = model.deckState(start.outgoing)
            let onAir = inc.isPlaying ? "deck \(incoming.rawValue) (\(inc.track?.title ?? "?"))"
                : (out.isPlaying ? "deck \(start.outgoing.rawValue) (outgoing still playing)" : "none")
            // Remaining time of the outgoing track had it kept playing: negative = the mix finished after its end.
            completion = (t, onAir, start.remaining - (t - start.t))
            if exitAfterTransition { scheduleFinish() }
        }
    }

    /// A few seconds after the mix completed (to see the incoming track settle and count underruns), print and finish.
    private func scheduleFinish() {
        finishTimer?.invalidate()
        finishTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        print(summary)
        onFinish()
    }

    var summary: String {
        var lines = ["lyra: autopilot summary", "  timeline:"]
        lines.append(contentsOf: timeline.map { "    \($0)" })
        if let s = transitionStart {
            lines.append(String(format: "  transition 1 started at %.1fs: outgoing deck %@ at %.1f s, %.1f s before its track end",
                                s.t, s.outgoing.rawValue, s.position, s.remaining))
        } else {
            lines.append("  no transition started")
        }
        if let c = completion, let s = transitionStart {
            lines.append(String(format: "  completed at %.1fs (%.1f s after it started), %.1f s %@ the outgoing track's end; on air: %@",
                                c.t, c.t - s.t, abs(c.remainingOfOutgoing), c.remainingOfOutgoing >= 0 ? "before" : "after", c.onAir))
        } else {
            lines.append("  transition did not complete")
        }
        let out = model.audioOutputSummary
        lines.append("  output: underruns \(out.underruns) (\(out.underruns &- underrunsAtStart) since autopilot started), " +
                     "rendered \(out.renderedFrames) frames, period \(out.periodFrames), buffer \(out.bufferFrames)")
        lines.append("  phases=\(phases.joined(separator: ",")) transitions=\(transitions) skips=\(skipsSent) now: \(decksLine())")
        return lines.joined(separator: "\n")
    }
}

/// `--youtube-a ID`: loads a YouTube Music video on deck A and reports the helper, the player and the tap source.
@MainActor
final class StreamRunLog {
    private let model: StudioViewModel
    private let probe = TapSourceProbe(deck: .a)
    private var timer: Timer?
    private let started = monotonicSeconds()
    private var ticks = 0

    private let videoID: String
    private var loaded = false

    init(model: StudioViewModel, videoID: String) {
        self.videoID = videoID
        self.model = model
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        ticks += 1
        // The way the app does it: once the deck helper has said ready (or after a minute, to see what happens).
        if !loaded, model.deckA.isAgentConnected || ticks > 60 {
            loaded = true
            print(String(format: "lyra: stream helper ready after %.1fs: loading YouTube Music video %@ on deck A", monotonicSeconds() - started, videoID))
            model.loadYouTubeTrack(deck: .a, videoID: videoID, title: "", artist: "", artworkURL: nil, autoPlay: true, startAt: 0)
        }
        probe.poll(model: model)
        if ticks % 5 == 0 { print(line()) }
    }

    func line() -> String {
        let a = model.deckA
        return String(format: "lyra: stream %.0fs deck A agent=%@ playing=%@ t=%.1f/%.1f tapRunning=%@ tapSource=%@ title=\"%@\"",
                      monotonicSeconds() - started, a.isAgentConnected ? "ready" : "not-ready", a.isPlaying ? "yes" : "no",
                      a.currentTime, a.duration, model.isTapRunning(.a) ? "yes" : "no", probe.dominantSource ?? "none", a.track?.title ?? "-")
    }

    var summary: String { line() + " sources=\(probe.counts)" }
    func stop() { timer?.invalidate(); probe.stop() }
}
