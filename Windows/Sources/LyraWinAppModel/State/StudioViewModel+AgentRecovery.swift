import Foundation
import LyraCore

/// Bookkeeping for deck-helper crash recovery, held by the view model.
///
/// A helper (LyraAgentA/B) can die on its own: a crash, a kill from memory
/// pressure, or a dropped IPC link (the helper quits a few seconds after losing
/// the studio). The deck is then marked disconnected right away and the helper
/// is respawned with `HelperRestartBackoff`, never while the app shuts down.
@MainActor
final class AgentRecoveryState {
    /// Set first thing in `shutdown()`: no helper is respawned from then on.
    var isShuttingDown = false
    var backoff: [DeckID: HelperRestartBackoff] = [:]
    /// When each deck's current helper was launched (its uptime decides the backoff reset).
    var spawnedAt: [DeckID: Date] = [:]
    /// The pending respawn per deck; at most one, so a termination and a disconnect never respawn twice.
    var respawnTasks: [DeckID: Task<Void, Never>] = [:]
    /// Decks whose helper died while a streaming track was loaded: the next `.ready` asks for a reload.
    var needsReloadNotice: Set<DeckID> = []
    /// Decks whose helper is gone and not yet back (the "restarting" message is shown once per loss).
    var lostDecks: Set<DeckID> = []
}

extension StudioViewModel {
    func currentAgentProcess(_ deck: DeckID) -> Process? {
        deck == .a ? agentProcessA : agentProcessB
    }

    /// Called first in `shutdown()`: cancels pending respawns and blocks new ones.
    func stopAgentRecovery() {
        agentRecovery.isShuttingDown = true
        for task in agentRecovery.respawnTasks.values { task.cancel() }
        agentRecovery.respawnTasks.removeAll()
        agentRecovery.lostDecks.removeAll()
        agentRecovery.needsReloadNotice.removeAll()
    }

    /// The deck's IPC client went away. The helper cannot reconnect (it quits once
    /// the link is gone), so the deck is marked disconnected now and a helper that
    /// is still running is stopped; its termination handler then schedules the respawn.
    func handleAgentDisconnect(deck: DeckID, pid: Int32) {
        guard !agentRecovery.isShuttingDown else { return }
        let process = currentAgentProcess(deck)
        // A late report about a helper that was already replaced changes nothing.
        guard agentPIDs[deck] == pid || process?.processIdentifier == pid else { return }
        markAgentLost(deck)
        if let process, process.processIdentifier == pid, process.isRunning {
            terminateAgentProcesses([process])
        }
    }

    /// Ends deck helper processes and whatever they left running below them. Windows: `Process.terminate()` is
    /// an immediate TerminateProcess (no SIGTERM grace) and the web view's processes are not ours to hold, so
    /// each helper may first get `graceSeconds` to exit by itself (after a `shutdown` command), then it is
    /// terminated and its descendants (found beforehand) are ended too.
    func terminateAgentProcesses(_ processes: [Process], graceSeconds: Double = 0) {
        // A helper in a job object is ended through the job: the whole tree, by handle, with no PID to go stale.
        // Only a helper that has no job (the job could not be created) falls back to PIDs found beforehand.
        func job(for process: Process) -> (DeckID, AgentJob)? {
            agentJobs.first { $0.value.pid == process.processIdentifier }.map { ($0.key, $0.value) }
        }
        let trees = processes.map { process -> [Int32] in
            let pid = process.processIdentifier
            return pid > 0 && job(for: process) == nil ? ProcessTree.descendantPIDs(of: pid) : []
        }
        if graceSeconds > 0 {
            let deadline = Date().addingTimeInterval(graceSeconds)
            while processes.contains(where: { $0.isRunning }), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        for (process, tree) in zip(processes, trees) {
            if let (deck, agentJob) = job(for: process) {
                agentJob.terminate()
                agentJobs[deck] = nil
            }
            if process.isRunning { process.terminate() }
            for child in tree where child != process.processIdentifier && ProcessTree.isProcessAlive(child) {
                ProcessTree.terminateProcess(child)
            }
        }
    }

    /// The deck's helper process exited (crash, kill, or after a lost link).
    func handleAgentTermination(deck: DeckID, pid: Int32) {
        guard !agentRecovery.isShuttingDown,
              let process = currentAgentProcess(deck),
              process.processIdentifier == pid else { return } // replaced or shut down on purpose
        if deck == .a { agentProcessA = nil } else { agentProcessB = nil }
        // Whatever the helper left running (its web view's processes) goes with it: close the job.
        agentJobs[deck]?.close()
        agentJobs[deck] = nil
        server(for: deck)?.expectPeer(pid: nil)
        markAgentLost(deck)
        let uptime = agentRecovery.spawnedAt[deck].map { Date().timeIntervalSince($0) } ?? 0
        scheduleAgentRespawn(deck, afterUptime: uptime)
    }

    /// Respawns the deck's helper after the backoff delay, unless one is already pending.
    func scheduleAgentRespawn(_ deck: DeckID, afterUptime uptime: TimeInterval) {
        guard !agentRecovery.isShuttingDown, agentRecovery.respawnTasks[deck] == nil else { return }
        var backoff = agentRecovery.backoff[deck] ?? HelperRestartBackoff()
        let delay = backoff.nextDelay(afterUptime: uptime)
        agentRecovery.backoff[deck] = backoff
        agentRecovery.respawnTasks[deck] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.agentRecovery.respawnTasks[deck] = nil
            guard !self.agentRecovery.isShuttingDown, self.currentAgentProcess(deck) == nil else { return }
            self.spawnAgent(for: deck)
        }
    }

    /// Marks the deck's helper as gone: no connection, no tap, no stream playing.
    /// Safe to call twice for the same loss (disconnect and termination both report it).
    func markAgentLost(_ deck: DeckID) {
        let state = deckState(deck)
        agentPIDs[deck] = nil
        agentPlayheadStamp[deck] = nil
        agentReportedVideoID[deck] = nil
        if deck == .a { deckATapPID = nil } else { deckBTapPID = nil }

        let isStreamingDeck = !state.isLocalMode
        if isStreamingDeck {
            // The tapped player belonged to the dead helper.
            engine.detachProcessTap(deck: deck)
        }
        modifyDeck(deck) { s in
            s.isAgentConnected = false
            s.isTapActive = false
            if isStreamingDeck { s.isPlaying = false }
        }
        if isStreamingDeck, state.isPlaying {
            persistLearnedWaveformIfNeeded(for: deck)
        }

        var hadStreamingTrack = false
        if isStreamingDeck, let track = state.track {
            switch track.source {
            case .youtubeMusic, .stream: hadStreamingTrack = true
            case .empty, .localFile: break
            }
        }
        if hadStreamingTrack { agentRecovery.needsReloadNotice.insert(deck) }

        if agentRecovery.lostDecks.insert(deck).inserted {
            statusMessage = "Deck \(deck.rawValue) player stopped unexpectedly — restarting it"
        }
    }

    /// Called from the `.ready` handler (after sessions and key lock are re-synced).
    /// A respawned helper starts with an empty page, so a streaming track that was
    /// loaded before the crash must be loaded again; it is never auto-played.
    func noteAgentReady(_ deck: DeckID) {
        agentRecovery.lostDecks.remove(deck)
        guard agentRecovery.needsReloadNotice.remove(deck) != nil else { return }
        let state = deckState(deck)
        guard !state.isLocalMode, state.track != nil else { return }
        statusMessage = "Deck \(deck.rawValue) player restarted: load the track again"
    }
}
