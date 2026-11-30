import XCTest
import LyraWinUI
import LyraWinAppModel
import LyraCore
import LyraWinAudio
@testable import LyraWinConsole

/// Shared setup for the AI DJ panel and overlay tests: an isolated view model (own settings, queue, in-memory secrets),
/// headless windows, and screenshots written only when `LYRA_SHOT_DIR` names a folder.
@MainActor
enum OverlayEnv {
    static func makeModel(secrets: InMemorySecretStore = InMemorySecretStore()) -> StudioViewModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-overlay-tests-" + UUID().uuidString)
        return StudioViewModel(environment: .isolated(directory: dir, secretStore: secrets))
    }

    /// A model that has already chosen its console (so the first-launch choice is not in the way).
    static func makeChosenModel(mode: InterfaceMode = .advanced, secrets: InMemorySecretStore = InMemorySecretStore()) -> StudioViewModel {
        let model = makeModel(secrets: secrets)
        model.chooseInterfaceModeAtFirstLaunch(mode)
        return model
    }

    static func window(_ w: Double, _ h: Double) -> Window {
        Window(headlessGraphics: Application.shared.graphics, size: Size(w, h))
    }

    /// Lays out and draws the window's tree (headless).
    @discardableResult
    static func render(_ window: Window) -> GPUBitmap? { window.renderToBitmap() }

    static var shotDirectory: URL? {
        guard let path = ProcessInfo.processInfo.environment["LYRA_SHOT_DIR"], !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Renders `window` to `<LYRA_SHOT_DIR>/<name>.png` when screenshots are asked for.
    static func shot(_ window: Window, _ name: String) {
        guard let dir = shotDirectory, let bmp = window.renderToBitmap() else { return }
        _ = bmp.savePNG(dir.appendingPathComponent(name + ".png").path)
    }

    /// A little crowd of views to find by type.
    static func descendants<T: View>(of root: View, _ type: T.Type) -> [T] {
        var out: [T] = []
        func walk(_ v: View) { if let t = v as? T { out.append(t) }; v.subviews.forEach(walk) }
        walk(root)
        return out
    }

    /// Lets the model observers' main-queue refreshes run (the Win32 loop does this every turn in the app). A test that
    /// runs on the main actor holds the main queue until it suspends, so this sleeps a little.
    static func flush() async {
        for _ in 0..<3 { try? await Task.sleep(nanoseconds: 4_000_000) }
    }
}

extension QueueModel {
    /// Adds a few songs for screenshots and Up next tests.
    @MainActor
    func addSampleSongs() {
        let songs = [("Midnight Drive", "Neon Harbor"), ("Selam", "Example Artist"), ("Blue Hour", "The Daydreamers")]
        append(songs.enumerated().map { i, song in
            QueueItem(source: .local(path: "sample-\(i).m4a"), title: song.0, artist: song.1, durationSeconds: 200)
        })
    }
}
