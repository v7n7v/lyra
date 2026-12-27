import AppKit
import CoreAudio
import Foundation
import LyraCore
import LyraDSP
import LyraDSPCore
import WebKit

/// The scan helper (`--scan`): plays YouTube Music songs ahead of time, four times too fast and never through the
/// speakers, and sends their waveform and analysis to the app. It takes orders on its standard input, reports on its
/// standard output, and ends with either.
///
/// Silence comes first. The page starts silenced from the inside; a tap that mutes its audio process is put in place;
/// a tone far below hearing proves that the tap hears this very page; only then may the page make a sound. Before the
/// tap could ever go, the page is silenced again. If the proof fails, the page never sounds and the app is told.
@MainActor
final class ScanController: NSObject {
    private struct Job {
        var id: Int
        var videoID: String
        var spans: [SongSpan]
        var analyse: Bool
    }

    private struct Song {
        var videoID: String
        var audio: ScanAudioAssembler
    }

    private let pipe = ScanPipe()
    private let tap = ScanTap()
    private var page: ScanPage?
    /// The song the page was sent to.
    private var pageSong: String?
    /// The user's session, once the app sent it.
    private var session: [SerializableCookie]?
    private var askedForSession = false
    private var tapped: pid_t?
    /// The output device the tap was made for: its sample rate is that device's.
    private var tappedOutput: AudioDeviceManager.OutputTiming?
    /// The audio process the app knows about.
    private var announced: pid_t?
    private var lead = ScanLead()
    private var output: AudioDeviceManager.OutputTiming?
    private var reportedLead: Double?
    /// The songs heard last, newest last: a scan that was interrupted for another song goes on where it stopped.
    private var songs: [Song] = []
    private var work: Task<Void, Never>?
    private let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                                 reason: "Lyra reads songs ahead")
    private var parentWatcher: DispatchSourceProcess?

    private static let keptSongs = 3
    private static let rate = StreamScanRules.rate
    private static let pollMilliseconds = 40

    static func main(parent: pid_t) -> Never {
        let controller = ScanController()
        controller.watch(parent)
        controller.pipe.receive { request in
            DispatchQueue.main.async { MainActor.assumeIsolated { controller.handle(request) } }
        }
        controller.pipe.send(.ready(pid: getpid()))
        NSApplication.shared.run()
        exit(0)
    }

    /// Never outlives the app.
    private func watch(_ parent: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        source.setEventHandler { exit(0) }
        source.resume()
        parentWatcher = source
        if getppid() != parent { exit(0) }
    }

    /// nil: the app closed the pipe.
    private func handle(_ request: ScanRequest?) {
        switch request {
        case .scan(let id, let videoID, let spans, let analyse):
            begin(Job(id: id, videoID: videoID, spans: spans, analyse: analyse))
        case .stop:
            begin(nil)
        case .session(let cookies):
            session = cookies
        case .quit, nil:
            quit()
        }
    }

    /// Silences the page first, so nothing can be heard in the moment the tap is gone and the page is not.
    private func quit() {
        work?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }   // should the page not answer
        guard let page else { exit(0) }
        Task {
            _ = await page.hold(true)
            await page.pause()
            exit(0)
        }
    }

    private func begin(_ job: Job?) {
        let earlier = work
        earlier?.cancel()
        work = Task {
            await earlier?.value   // it stops the page and hands over what it heard
            guard let job, !Task.isCancelled else { return }
            await run(job)
        }
    }

    private func run(_ job: Job) async {
        do {
            let page = try await open(job)
            try await connect(page)
            let song = try await song(for: job, on: page)
            try await calibrate(page, duration: song.audio.duration)
            for span in job.spans { try await listen(to: span, of: song, on: page, job: job) }
            if job.analyse { try await analyse(song, on: page, job: job) }
            pipe.send(.finished(job: job.id))
        } catch let failure as ScanReport.Failure {
            log("failed: \(failure)")
            pipe.send(.failed(job: job.id, failure))
        } catch {}   // cancelled: another job waits
        if let page {
            _ = await page.hold(true)
            await page.pause()
        }
    }

    // MARK: The page

    /// Brings the song up, paused at its start and silent.
    private func open(_ job: Job) async throws -> ScanPage {
        var usedSession = page != nil && session != nil && askedForSession
        while true {
            let page: ScanPage
            if let open = self.page { page = open } else {
                page = await ScanPage(cookies: session)
                self.page = page
                usedSession = session != nil
            }
            if pageSong != job.videoID || page.loadFailed {
                pageSong = job.videoID
                lead.beginPage()
                page.load(videoID: job.videoID)
            }
            if try await isReady(page, job: job, hasSession: usedSession) { return page }
            // The page asks for a signed-in user, and the app has sent one: start over with it.
            _ = await page.hold(true)
            page.close()
            self.page = nil
            pageSong = nil
        }
    }

    /// Waits for the song. False: it takes the user's session, which has arrived. Throws when it will not play.
    private func isReady(_ page: ScanPage, job: Job, hasSession: Bool) async throws -> Bool {
        let began = ScanTap.hostSeconds()
        var looked = began, inAdverts = 0.0, asked: Double?
        while true {
            try await Task.sleep(for: .milliseconds(150))
            let now = ScanTap.hostSeconds()
            let passed = now - looked
            looked = now
            if page.loadFailed { pageSong = nil; throw ScanReport.Failure.load }
            if now - began - inAdverts > 30 { pageSong = nil; throw ScanReport.Failure.load }
            guard page.hasArrived else { continue }
            announce(page)
            let state = await page.state()
            let refused = !["", "OK"].contains(state?.playability ?? "") || (page.isElsewhere && now - began > 4)
            if refused {
                log("not playable: \(state?.playability ?? "-") elsewhere \(page.isElsewhere)")
                if !hasSession, try await sessionArrives(job) { return false }
                throw ScanReport.Failure.refused
            }
            if let state, state.isAdvert {
                // Adverts run in silence at their own speed. With the user's session there may be none.
                if asked == nil { log("advert") } else { inAdverts += passed }
                if asked == nil || state.isPaused && now - asked! > 1 { asked = now; await page.playAdvert() }
                if !hasSession, inAdverts < 1, try await sessionArrives(job) { return false }
                if inAdverts > 120 { throw ScanReport.Failure.interrupted }
                continue
            }
            if let state, state.isReady, state.duration > 5, !page.webView.isLoading || now - began > 6 {
                await page.pause()
                return true
            }
        }
    }

    /// Asks the app for the user's session, once, and gives it a moment to answer.
    private func sessionArrives(_ job: Job) async throws -> Bool {
        if session != nil { return true }
        guard !askedForSession else { return false }
        askedForSession = true
        pipe.send(.needsSession(job: job.id))
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            if session != nil { return true }
        }
        return false
    }

    private func song(for job: Job, on page: ScanPage) async throws -> Song {
        guard let state = await page.state(), state.duration > 5 else { throw ScanReport.Failure.load }
        pipe.send(.song(job: job.id, duration: state.duration, title: state.title))
        log("song \(job.videoID) \(state.duration) s, level \(state.level), plays \(state.videoID)")
        let known = songs.firstIndex { $0.videoID == job.videoID }.map { songs.remove(at: $0) }
        let song: Song
        if let known, abs(known.audio.duration - state.duration) < 0.05, known.audio.tapRate == tap.sampleRate {
            song = known
        } else {
            song = Song(videoID: job.videoID, audio: ScanAudioAssembler(
                tapRate: tap.sampleRate, rate: Self.rate, duration: state.duration,
                keepsAudio: state.duration <= StreamScanRules.maximumAnalysedSeconds))
        }
        songs.append(song)
        if songs.count > Self.keptSongs { songs.removeFirst() }
        return song
    }

    // MARK: The tap

    private func checkOutput() throws {
        guard let now = AudioDeviceManager.defaultOutputTiming(), now.sampleRate >= StreamScanRules.minimumOutputSampleRate
        else { throw ScanReport.Failure.poorOutput }
        output = now
        lead.use(device: "\(now.uid) \(now.sampleRate)", reported: now.latencySeconds)
    }

    /// The app must know the page's audio process before it makes a sound: its decks look for theirs by who just started to.
    private func announce(_ page: ScanPage) {
        guard let process = page.audioProcess, process != announced else { return }
        announced = process
        pipe.send(.audioProcess(pid: process))
    }

    /// The tap hears this very page, on the device in use.
    private func isConnected(_ page: ScanPage) -> Bool {
        guard let tapped, tapped == page.audioProcess, tap.isRunning else { return false }
        return tappedOutput?.uid == output?.uid && tappedOutput?.sampleRate == output?.sampleRate
    }

    /// Puts the muting tap on the page's audio process and proves that it hears the page. The page is silent throughout.
    private func connect(_ page: ScanPage) async throws {
        try checkOutput()
        if isConnected(page) { return }
        guard await page.hold(true) else { throw ScanReport.Failure.load }
        tap.stop()
        tapped = nil
        await page.pause()
        for attempt in 0..<4 {
            announce(page)
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 150 : 700))
            await page.pulse()   // a process that never played is unknown to CoreAudio
            announce(page)
            guard let process = page.audioProcess else { continue }
            var object: AudioObjectID?
            for _ in 0..<20 where object == nil {
                object = AudioDeviceManager.processObjectIDs(forPIDs: [process]).first
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let object else { continue }
            do { try tap.start(processObject: object) } catch { log("\(error.localizedDescription)"); continue }
            try await Task.sleep(for: .milliseconds(500))
            _ = tap.readPeak()
            try await Task.sleep(for: .milliseconds(200))
            let silence = tap.readPeak()
            await page.pulse()
            try await Task.sleep(for: .milliseconds(450))
            let tone = tap.readPeak()
            log("proof: silence \(silence), tone \(tone)")
            if silence < 1e-6, tone > 2e-5, tone < 1e-2 {
                await page.endPulse()
                tapped = process
                tappedOutput = output
                return
            }
        }
        tap.stop()
        throw ScanReport.Failure.deaf
    }

    // MARK: Listening

    /// Measures how much earlier the tap hears this page than its clock says: two seconds of listening in the middle of
    /// the song, a little more when it is quiet there.
    private func calibrate(_ page: ScanPage, duration: Double) async throws {
        for place in [0.4, 0.55, 0.3, 0.7, 0.48] where lead.measuredOnPage == nil {
            let trial = ScanAudioAssembler(tapRate: tap.sampleRate, rate: Self.rate, duration: duration, keepsAudio: false)
            _ = try await play(from: duration * place, to: duration * place + 2.4, of: trial, on: page, job: nil)
        }
        log(String(format: "lead %.2f ms, the device says %.2f", lead.seconds * 1000, (output?.latencySeconds ?? 0) * 1000))
        if let measured = lead.measured, reportedLead.map({ abs($0 - measured) > 0.0005 }) ?? true {
            reportedLead = measured
            pipe.send(.outputLead(seconds: measured))
        }
    }

    private func listen(to span: SongSpan, of song: Song, on page: ScanPage, job: Job) async throws {
        let end = min(span.end, StreamScanRules.whole(duration: song.audio.duration).end)
        var from = max(0, span.start)
        var troubles = 0
        while end - from > StreamScanRules.smallestHole {
            let reached = try await play(from: from, to: end, of: song.audio, on: page, job: job)
            troubles = reached > from + 2 ? 0 : troubles + 1
            if troubles >= 4 { throw ScanReport.Failure.interrupted }
            from = max(from, reached)
        }
    }

    /// One uninterrupted stretch. Returns how far the song is known from `from` on.
    private func play(from: Double, to end: Double, of audio: ScanAudioAssembler, on page: ScanPage, job: Job?) async throws -> Double {
        try checkOutput()
        let start = from < 1 ? 0 : from - ScanAudioAssembler.settleSeconds - 0.15
        await page.cue(at: start, rate: Self.rate)
        var state: ScanPage.State?
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(60))
            state = await page.state()
            if let state, state.isReady, !state.isSeeking { break }
        }
        guard let state, state.isReady, !state.isSeeking else { return from }
        try await Task.sleep(for: .milliseconds(80))
        // From here to the end of this function the page may sound, into the tap alone.
        guard isConnected(page), await page.hold(false) else {
            _ = await page.hold(true)
            try await connect(page)
            // Another device may have another sample rate: what was heard so far does not go with it.
            guard tap.sampleRate == audio.tapRate else { throw ScanReport.Failure.interrupted }
            // A new audio process, a new clock.
            lead.beginPage()
            try await calibrate(page, duration: audio.duration)
            return from
        }
        let gain = Float(state.level / ScanPage.volume)
        tap.read { _, _ in }
        audio.beginRun(lead: lead.seconds, at: start)
        var onset = OnsetFinder(sampleRate: tap.sampleRate)
        func drain() {
            tap.read { samples, host in
                onset.add(samples, host: host, gain: gain)
                audio.hear(samples, host: host, gain: gain)
            }
        }
        func hand(_ columns: ScanAudioAssembler.Columns?) {
            if let columns, let job { pipe.send(.columns(job: job.id, first: columns.first, bytes: Data(columns.bytes))) }
        }
        await page.play(rate: Self.rate)
        let began = ScanTap.hostSeconds()
        var hasMoved = false
        var why = "end"
        var ticks = 0
        var last = start
        while true {
            try? await Task.sleep(for: .milliseconds(Self.pollMilliseconds))
            ticks += 1
            drain()
            guard tapped == page.audioProcess else {
                // The audio process died and came back untapped.
                _ = await page.hold(true)
                why = "audio process"
                tapped = nil
                break
            }
            guard let now = await page.state() else { why = "page"; break }
            if now.isAdvert { why = "advert"; break }
            if now.position > start + 0.05 { hasMoved = true }
            last = now.position
            if now.isPaused {
                if hasMoved { why = "paused"; break }
            } else if abs(now.rate - Self.rate) > 1e-3 {
                why = "rate \(now.rate)"
                break
            } else {
                audio.clock(host: now.host, song: now.position)
            }
            hand(audio.advance())
            if audio.isBroken { why = "stalled"; break }
            if now.position + lead.seconds * Self.rate > end + 0.1 { break }
            if Task.isCancelled { why = "cancelled"; break }
            if !hasMoved, ScanTap.hostSeconds() - began > 8 { why = "never started"; break }
            if ticks % 25 == 0, AudioDeviceManager.defaultOutputTiming() != output { why = "output changed"; break }
        }
        await page.pause()
        drain()
        hand(audio.advance(final: true))
        let reached = audio.heard.reach(from: from)
        if from >= 1, let sound = onset.host, let clock = audio.position(atHost: sound) {
            let measured = (start - clock) / Self.rate
            lead.measure(measured)
            log(String(format: "  sound %.2f ms before its clock", measured * 1000))
        }
        log(String(format: "  %.2f to %.2f: reached %.2f, page at %.2f, %@ after %.1f s", from, end, reached, last, why, ScanTap.hostSeconds() - began))
        try Task.checkCancellation()
        if why == "advert" { _ = try await isReady(page, job: job ?? Job(id: 0, videoID: "", spans: [], analyse: false), hasSession: true) }
        return reached   // had the output changed, the next stretch connects the tap again
    }

    private func analyse(_ song: Song, on page: ScanPage, job: Job) async throws {
        let audio = song.audio
        guard audio.duration <= StreamScanRules.maximumAnalysedSeconds else { return }
        for _ in 0..<6 {
            guard let missing = audio.missingForAnalysis.first else { break }
            try await listen(to: missing, of: song, on: page, job: job)
        }
        guard audio.canAnalyse else { throw ScanReport.Failure.interrupted }
        _ = await page.hold(true)
        if let analysis = await Task.detached(priority: .utility, operation: { audio.analysis() }).value {
            pipe.send(.analysis(job: job.id, analysis))
        }
    }

    // MARK: Log

    private let isLogging = ProcessInfo.processInfo.environment["LYRA_SCAN_LOG"] != nil
    /// Development only (`LYRA_SCAN_LOG=1`), to standard error.
    private func log(_ text: @autoclosure () -> String) {
        guard isLogging else { return }
        FileHandle.standardError.write(Data(String(format: "scan %.2f %@\n", ScanTap.hostSeconds(), text()).utf8))
    }
}

/// Finds the first sound of a stretch, if it starts loudly enough to say when.
private struct OnsetFinder {
    let sampleRate: Double
    /// Seconds on the tap's clock.
    private(set) var host: Double?
    private var isDone = false
    private var candidate: Double?
    private var power = 0.0
    private var frames = 0

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    mutating func add(_ samples: UnsafeBufferPointer<Float>, host start: Double, gain: Float) {
        guard !isDone else { return }
        for frame in 0..<(samples.count / 2) {
            let value = abs(samples[2 * frame] + samples[2 * frame + 1]) * 0.5 * gain
            if candidate == nil {
                guard value > 1e-4 else { continue }
                candidate = start + Double(frame) / sampleRate
            }
            power += Double(value * value)
            frames += 1
            // The next 10 ms decide: music that was cut into is loud at once.
            if Double(frames) >= 0.01 * sampleRate {
                isDone = true
                if (power / Double(frames)).squareRoot() > 0.02 { host = candidate }
                return
            }
        }
    }
}

/// Requests on standard input, reports on standard output, one JSON object per line.
final class ScanPipe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lyra.scan.reports")
    private let out: Int32

    init() {
        signal(SIGPIPE, SIG_IGN)
        // Whatever a framework prints must not end up between the reports.
        out = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
    }

    func send(_ report: ScanReport) {
        queue.async { [out] in
            guard var line = try? JSONEncoder().encode(report) else { return }
            line.append(0x0A)
            line.withUnsafeBytes { bytes in
                var done = 0
                while done < bytes.count {
                    let written = write(out, bytes.baseAddress! + done, bytes.count - done)
                    if written > 0 { done += written } else if errno != EINTR { exit(0) }   // the app is gone
                }
            }
        }
    }

    /// Calls `body` on a background thread for every request, and with nil when the app closes the pipe.
    func receive(_ body: @escaping @Sendable (ScanRequest?) -> Void) {
        Thread.detachNewThread {
            var lines = LineSplitter()
            while true {
                let data = FileHandle.standardInput.availableData
                if data.isEmpty { body(nil); return }
                for line in lines.add(data) {
                    if let request = try? JSONDecoder().decode(ScanRequest.self, from: line) { body(request) }
                }
            }
        }
    }
}
