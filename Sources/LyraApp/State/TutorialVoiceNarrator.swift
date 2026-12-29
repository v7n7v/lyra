import AVFoundation
import Foundation
import LyraCore
import LyraDSP

/// Plays the recorded Learn Lyra narration (Contents/Resources/Narration/<voice>/<id>.m4a, or the repo's
/// Assets/Narration when running unbundled). One line at a time: a new line stops the previous one.
/// No server is ever called; a line without a recording is simply skipped.
@MainActor
final class TutorialVoiceNarrator: NSObject, TutorialNarrating, AVAudioPlayerDelegate {
    /// The voice to read with (read on every line, so a change applies to the next line).
    var voice: () -> TutorialVoice
    private var player: AVAudioPlayer?
    private var pending: CheckedContinuation<Void, Never>?
    private lazy var root: URL? = Self.narrationRoot()

    init(voice: @escaping () -> TutorialVoice) {
        self.voice = voice
    }

    func speak(_ text: String) async {
        stopSpeaking()
        guard let folder = voice().folder, let url = recording(for: text, folder: folder),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.delegate = self
        player.volume = 1.0
        #if DEBUG || LYRA_DEV_HOOKS
        if QASilence.isOn { player.volume = 0 }
        #endif
        player.prepareToPlay()
        self.player = player
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pending = continuation
            if !player.play() { finish() }
        }
    }

    func stopSpeaking() {
        player?.stop()
        player = nil
        finish()
    }

    /// Plays one sample line in `voice` (the picker's voice preview).
    func preview(_ voice: TutorialVoice, text: String) {
        let saved = self.voice
        self.voice = { voice }
        Task { [weak self] in
            await self?.speak(text)
            self?.voice = saved
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        MainActor.assumeIsolated { playerEnded(finished) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let finished = ObjectIdentifier(player)
        MainActor.assumeIsolated { playerEnded(finished) }
    }

    private func playerEnded(_ id: ObjectIdentifier) {
        guard let current = player, ObjectIdentifier(current) == id else { return }
        player = nil
        finish()
    }

    private func finish() {
        let continuation = pending
        pending = nil
        continuation?.resume()
    }

    private func recording(for text: String, folder: String) -> URL? {
        guard let root else { return nil }
        let url = root.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(TutorialNarration.id(for: text) + ".m4a")
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    /// The bundle's Narration folder, else Assets/Narration found upward from the executable or working directory.
    static func narrationRoot() -> URL? {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Narration", isDirectory: true),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        var roots: [URL] = []
        if let executable = Bundle.main.executableURL { roots.append(executable.deletingLastPathComponent()) }
        roots.append(URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true))
        for start in roots {
            var directory = start.standardizedFileURL
            for _ in 0..<12 {
                let candidate = directory.appendingPathComponent("Assets/Narration", isDirectory: true)
                if fm.fileExists(atPath: candidate.path) { return candidate }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }
}
