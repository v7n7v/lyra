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
//   LYRA_TUTORIAL_SHOWCASE=lite|advanced|<lessonID>
//        ~4 s after launch: show that console, then play the whole tour for it (lite | advanced: startTour),
//        or one lesson step by step (a lesson ID: start, Show me, Next ... through every step).
//        Needs LYRA_QA_INTERFACE_MODE=lite|advanced too: that is what keeps settings.json from being saved
//        (and skips the first-launch choice). Without it the hook refuses to run.
//   LYRA_TUTORIAL_SNAPSHOT_DIR=<dir>
//        writes <lessonID>--<stepID>.png of the main window when each step's demo has finished (or about
//        2.5 s after a step without a demo opens).
//   LYRA_TUTORIAL_QUIT_WHEN_DONE=1
//        quit when the tour reaches "finished" (or the lesson's last step is done).
//   LYRA_TUTORIAL_EXPORT_MARKDOWN=<path>
//        write TutorialMarkdown.render(TutorialCatalog.lessons) to <path> and quit. No other hook is needed.
//   LYRA_TUTORIAL_TIMEOUT=<seconds>
//        safety net for unattended runs (default 1800): quit if the tour has not finished by then.
//
// The showcase plays real audio and changes the queue. Before it quits, it puts the queue and the
// tutorial's completed-lesson list back the way they were.

extension StudioViewModel {
    /// Called once from the dev-hooks block in `start()`. Does nothing unless a LYRA_TUTORIAL_* variable is set.
    func installTutorialShowcaseIfRequested(environment env: [String: String]) {
        if let path = env["LYRA_TUTORIAL_EXPORT_MARKDOWN"], !path.isEmpty {
            TutorialShowcase.exportMarkdown(to: path)
            return
        }
        guard let target = env["LYRA_TUTORIAL_SHOWCASE"], !target.isEmpty else { return }
        let quit = env["LYRA_TUTORIAL_QUIT_WHEN_DONE"] == "1"
        guard env["LYRA_QA_INTERFACE_MODE"] != nil else {
            TutorialShowcase.log("refusing to run: also set LYRA_QA_INTERFACE_MODE=lite|advanced so settings.json is not saved")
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
            let text = TutorialMarkdown.render(TutorialCatalog.lessons)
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
        private var opened: Set<String> = []
        private var demoSeen: Set<String> = []
        private var captured: Set<String> = []      // picture reserved (about to be, or already, written)
        private var written: Set<String> = []       // picture done (or not wanted)
        private var isFinishing = false
        private var tourLastLessonID: String?

        // What the run changes in the owner's data, put back before quitting.
        private let savedQueueItems: [QueueItem]
        private let savedProgress: Any?

        init(viewModel: StudioViewModel, target: String, snapshotDir: URL?, quitWhenDone: Bool, timeout: Double) {
            self.viewModel = viewModel
            self.session = viewModel.tutorial
            self.target = target
            self.snapshotDir = snapshotDir
            self.quitWhenDone = quitWhenDone
            self.timeout = timeout
            self.savedQueueItems = viewModel.queue.items
            self.savedProgress = UserDefaults.standard.object(forKey: TutorialSession.progressKey)
        }

        func begin() {
            if let snapshotDir {
                try? FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
            }
            cancellable = session.$state.sink { [weak self] state in
                MainActor.assumeIsolated { self?.handle(state) }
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

        private func run() async {
            let lowered = target.lowercased()
            if lowered == "lite" || lowered == "advanced" {
                let mode: InterfaceMode = lowered == "lite" ? .lite : .advanced
                showConsole(mode)
                session.console = mode
                tourLastLessonID = session.lessons(for: mode).last?.id
                guard tourLastLessonID != nil else { TutorialShowcase.log("no lessons for \(lowered)"); finish(); return }
                try? await Task.sleep(for: .seconds(1))      // the console swap settles
                session.startTour(for: mode)
                return
            }
            guard let lesson = session.lessons.first(where: { $0.id == target }) else {
                TutorialShowcase.log("unknown lesson or console \"\(target)\"")
                finish()
                return
            }
            switch lesson.console {
            case .lite: showConsole(.lite)
            case .advanced: showConsole(.advanced)
            case .both: break
            }
            session.console = viewModel.settings.interfaceMode
            try? await Task.sleep(for: .seconds(1))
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

        private func showConsole(_ mode: InterfaceMode) {
            // Direct assignment on purpose: it never saves settings.json (see LYRA_QA_INTERFACE_MODE).
            viewModel.settings.interfaceMode = mode
            viewModel.settings.interfaceModeChosen = true
        }

        // MARK: Watching the session

        private func handle(_ state: TutorialState) {
            switch state {
            case .running(let lessonID, let index, let demoPlaying, _, _):
                guard let lesson = session.lessons.first(where: { $0.id == lessonID }),
                      lesson.steps.indices.contains(index) else { return }
                let step = lesson.steps[index]
                let key = TutorialShowcase.fileStem(lessonID: lessonID, stepID: step.id)
                if opened.insert(key).inserted {
                    // Fallback: a step without a demo is shot 2.5 s after it opens; a step whose demo never
                    // reports as finished is shot once the demo should long be over.
                    let delay = step.demo.isEmpty ? 2.5 : max(2.5, TutorialShowcase.demoSeconds(step) + 8)
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(delay))
                        self?.capture(key, after: 0)
                    }
                }
                if demoPlaying {
                    demoSeen.insert(key)
                } else if demoSeen.contains(key) {
                    capture(key, after: 0.35)        // the demo just finished: give the card a moment to settle
                }
            case .finished(let lessonID):
                // A tour reports "finished" for its last lesson; a single lesson is driven by `drive`.
                if tourLastLessonID == lessonID { finishAfterLastPicture() }
            case .idle, .picker:
                break
            }
        }

        private func capture(_ key: String, after delay: Double) {
            guard !captured.contains(key) else { return }
            captured.insert(key)
            Task { @MainActor [weak self] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                self?.writeSnapshot(key)
            }
        }

        private func writeSnapshot(_ key: String) {
            defer { written.insert(key) }
            guard let snapshotDir else { return }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                  let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                TutorialShowcase.log("no window to capture for \(key)")
                return
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            let url = snapshotDir.appendingPathComponent("\(key).png")
            do {
                try png.write(to: url, options: .atomic)
                TutorialShowcase.log("wrote \(url.lastPathComponent)")
            } catch {
                TutorialShowcase.log("could not write \(url.lastPathComponent): \(error.localizedDescription)")
            }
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
            session.stopDemo()
            viewModel.queue.clear()
            viewModel.queue.insert(savedQueueItems, at: 0)
            if let savedProgress {
                UserDefaults.standard.set(savedProgress, forKey: TutorialSession.progressKey)
            } else {
                UserDefaults.standard.removeObject(forKey: TutorialSession.progressKey)
            }
        }
    }
}
#endif
