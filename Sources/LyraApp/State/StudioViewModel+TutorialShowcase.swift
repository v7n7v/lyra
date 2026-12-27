#if DEBUG || LYRA_DEV_HOOKS
import AppKit
import Combine
import Foundation
import LyraCore

// Learn Lyra: the unattended showcase (dev hooks only, compiled out of release builds).
//
// Runs the tutorial by itself and saves a picture of every step, so Scripts/tutorial_showcase.sh can build
// the written guide (docs/tutorial/README.md) and a video from them. No screen capture: the window renders
// itself (cacheDisplay), like the LYRA_SNAPSHOT_DIR hook.
//
//   LYRA_TUTORIAL_SHOWCASE=tour|all|<lessonID>|<lessonID>,<lessonID>...
//        ~4 s after launch: play the tour, every lesson one after another, some lessons one after another, or one lesson
//        step by step (a lesson ID: start, Show me, Next ... through every step).
//        Needs LYRA_QA_FRESH=0 too: that is what keeps settings.json from being saved (and skips the tour offer).
//        Without it the hook refuses to run.
//   LYRA_TUTORIAL_SNAPSHOT_DIR=<dir>
//        writes <lessonID>--<stepID>.png of the main window when each step's demo has finished (or about
//        2.5 s after a step without a demo opens).
//   LYRA_TUTORIAL_QUIT_WHEN_DONE=1
//        quit when the tour reaches "finished" (or the lesson's last step is done).
//   LYRA_TUTORIAL_EXPORT_MARKDOWN=<path>
//        write the guide (TutorialMarkdown.renderOneConsole) to <path> and quit. No other hook is needed.
//   LYRA_TUTORIAL_TIMEOUT=<seconds>
//        safety net for unattended runs (default 1800): quit if the tour has not finished by then.
//
// The showcase plays real audio and changes the queue. Whatever way it ends (the tour finishes, the timeout,
// Ctrl-C or SIGTERM from the script, which both go through NSApp.terminate), it puts the queue (items and
// played marks) and the tutorial's completed-lesson list back the way they were and writes the queue to disk.
// Only SIGKILL or a crash skips that.

extension StudioViewModel {
    /// Called once from the dev-hooks block in `start()`. Does nothing unless a LYRA_TUTORIAL_* variable is set.
    func installTutorialShowcaseIfRequested(environment env: [String: String]) {
        if let path = env["LYRA_TUTORIAL_EXPORT_MARKDOWN"], !path.isEmpty {
            TutorialShowcase.exportMarkdown(to: path)
            return
        }
        guard let target = env["LYRA_TUTORIAL_SHOWCASE"], !target.isEmpty else { return }
        let quit = env["LYRA_TUTORIAL_QUIT_WHEN_DONE"] == "1"
        guard env["LYRA_QA_FRESH"] != nil else {
            TutorialShowcase.log("refusing to run: also set LYRA_QA_FRESH=0 so settings.json is not saved")
            if quit { TutorialShowcase.terminate() }
            return
        }
        let snapshotDir = env["LYRA_TUTORIAL_SNAPSHOT_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let timeout = env["LYRA_TUTORIAL_TIMEOUT"].flatMap(Double.init) ?? 1800
        TutorialShowcase.start(viewModel: self, target: target, snapshotDir: snapshotDir,
                               quitWhenDone: quit, timeout: timeout)
    }
}

/// Owns the one running showcase (kept alive here so its Combine subscription and tasks survive).
@MainActor
enum TutorialShowcase {
    private static var runner: Runner?

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("[tutorial-showcase] \(message)\n".utf8))
    }

    static func terminate() {
        NSApp.terminate(nil)
    }

    static func exportMarkdown(to path: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            let text = TutorialMarkdown.renderOneConsole(TutorialCatalog.oneConsole)
            let url = URL(fileURLWithPath: path)
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url, options: .atomic)
                log("wrote \(url.path) (\(text.utf8.count) bytes)")
            } catch {
                log("could not write \(url.path): \(error.localizedDescription)")
            }
            terminate()
        }
    }

    static func start(viewModel: StudioViewModel, target: String, snapshotDir: URL?, quitWhenDone: Bool, timeout: Double) {
        let runner = Runner(viewModel: viewModel, target: target, snapshotDir: snapshotDir,
                            quitWhenDone: quitWhenDone, timeout: timeout)
        self.runner = runner
        runner.begin()
    }

    /// File-name safe stem for a step's picture: `<lessonID>--<stepID>`.
    static func fileStem(lessonID: String, stepID: String) -> String {
        func clean(_ s: String) -> String {
            String(s.unicodeScalars.map { c -> Character in
                let ok = c.isASCII && (c.properties.isAlphabetic || ("0"..."9").contains(Character(c)) || "-_.".unicodeScalars.contains(c))
                return ok ? Character(c) : "-"
            })
        }
        return "\(clean(lessonID))--\(clean(stepID))"
    }

    /// Steps whose subject is gone again when their demo ends: their picture is taken while this caption shows.
    static let pictureCaptions = [
        "your-music--fit": "Green fits, amber is close, gray does not fit",
        "adv-autopilot--setup": "Three questions; you can leave them as they are",
        "adv-waveforms--mix-window": "The shaded window is where the mix will happen",
        "adv-effects--xy-pad": "Left and right sweep the filter",
    ]

    /// Longest a step's demo should take (glides and waits), used to size the fallback timers.
    static func demoSeconds(_ step: TutorialStep) -> Double {
        step.demo.reduce(0) { total, action in
            switch action {
            case .glideCrossfader(_, let s), .glideChannelFader(_, _, let s), .glideEQ(_, _, _, let s),
                 .glideFilter(_, _, let s), .glideFXWet(_, _, let s), .wait(let s):
                return total + max(0, s)
            default:
                return total
            }
        }
    }

    @MainActor
    final class Runner {
        private let viewModel: StudioViewModel
        private let session: TutorialSession
        private let target: String
        private let snapshotDir: URL?
        private let quitWhenDone: Bool
        private let timeout: Double

        private var cancellable: AnyCancellable?
        private var captionCancellable: AnyCancellable?
        private var historyCancellable: AnyCancellable?
        private var opened: Set<String> = []
        private var demoSeen: Set<String> = []
        private var written: Set<String> = []       // picture actually written (or not wanted: no snapshot dir)
        private var shown: (lessonID: String, index: Int, key: String)?   // the step on screen right now
        private var terminateObserver: NSObjectProtocol?
        private var isFinishing = false
        private var tourLastLessonID: String?

        // What the run changes in the owner's data, put back before quitting.
        private let savedQueueItems: [QueueItem]
        private let savedPlayedIDs: [UUID]
        private let savedProgress: Any?

        init(viewModel: StudioViewModel, target: String, snapshotDir: URL?, quitWhenDone: Bool, timeout: Double) {
            self.viewModel = viewModel
            self.session = viewModel.tutorial
            self.target = target
            self.snapshotDir = snapshotDir
            self.quitWhenDone = quitWhenDone
            self.timeout = timeout
            self.savedQueueItems = viewModel.queue.items
            self.savedPlayedIDs = viewModel.queue.playedIDs
            self.savedProgress = UserDefaults.standard.object(forKey: TutorialSession.progressKey)
        }

        func begin() {
            if let snapshotDir {
                try? FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
                ConsoleQAHooks.keepMoving()
            }
            cancellable = session.$state.sink { [weak self] state in
                MainActor.assumeIsolated { self?.handle(state) }
            }
            captionCancellable = session.$caption.sink { [weak self] caption in
                MainActor.assumeIsolated { self?.captionChanged(to: caption) }
            }
            // Ctrl-C / SIGTERM / Quit all end in NSApp.terminate: put the owner's queue back first. The restore
            // flushes the queue itself, so it does not matter whether this runs before or after shutdown().
            terminateObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isFinishing else { return }
                    self.isFinishing = true
                    self.cancellable = nil
                    self.restoreOwnerData()
                }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))      // let the launch settle
                await self?.run()
            }
            let limit = timeout
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(limit))
                guard let self, !self.isFinishing else { return }
                TutorialShowcase.log("timed out after \(Int(limit)) s")
                self.finish()
            }
        }

        // MARK: Driving

        /// Pictures for a public guide: only the sample songs on the decks, in the queue and in History,
        /// and a neutral status line. The owner's queue comes back in restoreOwnerData; History is filtered
        /// in memory only (it is read from the cue store, never written from this array).
        private func stageSamples() async {
            historyCancellable = viewModel.$history.sink { [weak self] entries in
                guard entries.contains(where: { !TutorialSampleLibrary.isSample(title: $0.track.title, artist: $0.track.artist) })
                else { return }
                // @Published delivers in willSet: filter once the new value has landed.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, !self.isFinishing else { return }
                        self.viewModel.history = self.viewModel.history.filter {
                            TutorialSampleLibrary.isSample(title: $0.track.title, artist: $0.track.artist)
                        }
                    }
                }
            }
            let ids = TutorialSampleLibrary.samples.map(\.id)
            // queue.clear() directly, not .clearQueue: that keeps a backup the lessons' restore would put back
            // mid-tour. The owner's queue comes back from savedQueueItems at the end.
            viewModel.queue.clear()
            for action: TutorialAction in [
                .pause(.a), .pause(.b), .queueSamples(ids),
                .loadSample(sampleID: "starting-over", deck: .a, autoPlay: false),
                .loadSample(sampleID: "flying-temple", deck: .b, autoPlay: false),
            ] {
                await viewModel.perform(action)
            }
            viewModel.statusMessage = "Ready"
        }

        private func run() async {
            // At the left edge of the screen, macOS keeps the panels that a demo opens inside the window's picture.
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.alphaValue > 0 }), let screen = window.screen {
                window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX, y: window.frame.minY))
            }
            await stageSamples()
            try? await Task.sleep(for: .seconds(1.5))      // loads and analysis settle before the first picture
            let lowered = target.lowercased()
            let listed = target.split(separator: ",").compactMap { id in session.lessons.first { $0.id == id } }
            if lowered == "tour" || lowered == "all" || listed.count > 1 {
                let lessons = lowered == "all" ? session.lessons : lowered == "tour" ? TutorialCatalog.oneConsoleTour : listed
                tourLastLessonID = lessons.last?.id
                session.startTour(of: lessons)
                return
            }
            guard let lesson = session.lessons.first(where: { $0.id == target }) else {
                TutorialShowcase.log("unknown lesson \"\(target)\" (or \"tour\", \"all\")")
                finish()
                return
            }
            await drive(lesson)
        }

        /// One lesson, hands-free: Show me on every step that has a demo, wait for its picture, Next.
        private func drive(_ lesson: TutorialLesson) async {
            session.start(lessonID: lesson.id)
            for (index, step) in lesson.steps.enumerated() {
                let key = TutorialShowcase.fileStem(lessonID: lesson.id, stepID: step.id)
                guard await waitUntil(timeout: 15, { self.isAt(lesson.id, index) }) else {
                    TutorialShowcase.log("lesson \(lesson.id) did not reach step \(step.id)")
                    break
                }
                if !step.demo.isEmpty { session.showMe() }
                let limit = max(2.5, TutorialShowcase.demoSeconds(step)) + 20
                if !(await waitUntil(timeout: limit, { self.written.contains(key) })) {
                    TutorialShowcase.log("no picture for \(key)")
                }
                try? await Task.sleep(for: .milliseconds(400))
                session.next()
            }
            try? await Task.sleep(for: .seconds(1.5))
            finish()
        }

        private func isAt(_ lessonID: String, _ index: Int) -> Bool {
            if case .running(let id, let i, _, _, _) = session.state { return id == lessonID && i == index }
            return false
        }

        private func waitUntil(timeout: Double, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return condition()
        }

        // MARK: Watching the session

        private func handle(_ state: TutorialState) {
            guard !isFinishing else { return }
            switch state {
            case .running(let lessonID, let index, let demoPlaying, _, _):
                guard let lesson = session.lessons.first(where: { $0.id == lessonID }),
                      lesson.steps.indices.contains(index) else { return }
                let step = lesson.steps[index]
                let key = TutorialShowcase.fileStem(lessonID: lessonID, stepID: step.id)
                if let shown, shown.key != key {
                    // The session moved on before the picture was taken. @Published delivers in willSet, so
                    // the window still shows the step being left: take it now, under its own name.
                    writeSnapshot(shown.key)
                }
                shown = (lessonID, index, key)
                if opened.insert(key).inserted {
                    // Fallback: a step without a demo is shot 2.5 s after it opens; a step whose demo never
                    // reports as finished is shot once the demo should long be over.
                    let delay = step.demo.isEmpty ? 2.5 : max(2.5, TutorialShowcase.demoSeconds(step) + 8)
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(delay))
                        // A demo can outlast its nominal length (loading, analysis, blends): wait it out.
                        while let self, !self.isFinishing, self.isAt(lessonID, index), self.isDemoPlaying {
                            try? await Task.sleep(for: .seconds(1))
                        }
                        self?.captureIfStillAt(lessonID, index, key)
                    }
                }
                if demoPlaying {
                    demoSeen.insert(key)
                } else if demoSeen.contains(key) {
                    // The demo just finished: give the card and the song list a moment to settle, then shoot if
                    // still here.
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(0.9))
                        self?.captureIfStillAt(lessonID, index, key)
                    }
                }
            case .finished, .idle, .picker:
                // Leaving a step for good (the tour ended or was exited): the window still shows its last step.
                if let shown { writeSnapshot(shown.key) }
                shown = nil
                if case .finished(let lessonID) = state, tourLastLessonID == lessonID {
                    // A tour reports "finished" for its last lesson; a single lesson is driven by `drive`.
                    finishAfterLastPicture()
                }
            }
        }

        /// The one moment that shows some steps' subject (see `pictureCaptions`).
        private func captionChanged(to caption: String?) {
            guard let caption, let key = shown?.key, TutorialShowcase.pictureCaptions[key] == caption else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.isFinishing, self.shown?.key == key else { return }
                self.writeSnapshot(key)
            }
        }

        private var isDemoPlaying: Bool {
            if case .running(_, _, let playing, _, _) = session.state { return playing }
            return false
        }

        /// Delayed shots only draw while that step is still the one on screen and its demo is not playing.
        private func captureIfStillAt(_ lessonID: String, _ index: Int, _ key: String) {
            guard !isFinishing, isAt(lessonID, index), !isDemoPlaying else { return }
            writeSnapshot(key)
        }

        /// Draws the main window into `<key>.png`. A key counts as done only when its picture was written
        /// (or no picture is wanted); an earlier picture of the same key is never overwritten.
        private func writeSnapshot(_ key: String) {
            guard !written.contains(key) else { return }
            guard let snapshotDir else { written.insert(key); return }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.alphaValue > 0 && $0.contentView != nil }),
                  let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                TutorialShowcase.log("no window to capture for \(key)")
                return
            }
            view.layoutSubtreeIfNeeded()   // a table that has just got new rows places them in its next layout
            ConsoleQAHooks.catchUp(view)
            view.cacheDisplay(in: view.bounds, to: rep)
            for popover in window.childWindows ?? [] where popover.isVisible && popover.alphaValue > 0 {
                draw(popover, over: window, into: rep)
            }
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            let url = snapshotDir.appendingPathComponent("\(key).png")
            do {
                try png.write(to: url, options: .atomic)
                written.insert(key)
                TutorialShowcase.log("wrote \(url.lastPathComponent) (bigger list: \(viewModel.isListBig), "
                    + "\(viewModel.crateShell.source.storageID))")
            } catch {
                TutorialShowcase.log("could not write \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        /// An open panel is a window of its own: it goes into the picture where it is on the screen. Its glass frame does not
        /// render into a bitmap, so the panel gets a plain rounded one.
        private func draw(_ popover: NSWindow, over window: NSWindow, into rep: NSBitmapImageRep) {
            guard let view = popover.contentView, let own = view.bitmapImageRepForCachingDisplay(in: view.bounds),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
            view.cacheDisplay(in: view.bounds, to: own)
            let place = view.convert(view.bounds, to: nil)
                .offsetBy(dx: popover.frame.minX - window.frame.minX, dy: popover.frame.minY - window.frame.minY)
            let shape = NSBezierPath(roundedRect: place, xRadius: 16, yRadius: 16)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor(white: 0.12, alpha: 1).setFill()
            shape.fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            own.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 1, alpha: 0.18).setStroke()
            shape.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }

        // MARK: Finishing

        private func finishAfterLastPicture() {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))      // let the last picture land
                self?.finish()
            }
        }

        private func finish() {
            guard !isFinishing else { return }
            isFinishing = true
            cancellable = nil
            restoreOwnerData()
            if quitWhenDone {
                TutorialShowcase.terminate()
            } else {
                TutorialShowcase.log("done")
            }
        }

        /// The tour queues sample songs and marks lessons complete. Put the owner's queue and lesson progress back.
        private func restoreOwnerData() {
            historyCancellable = nil
            session.stopDemo()
            viewModel.queue.clear()
            viewModel.queue.insert(savedQueueItems, at: 0)
            for id in savedPlayedIDs { viewModel.queue.markPlayed(id) }   // keeps the played order
            viewModel.queue.flush()                                       // on disk whatever the quit order
            if let savedProgress {
                UserDefaults.standard.set(savedProgress, forKey: TutorialSession.progressKey)
            } else {
                UserDefaults.standard.removeObject(forKey: TutorialSession.progressKey)
            }
        }
    }
}
#endif
