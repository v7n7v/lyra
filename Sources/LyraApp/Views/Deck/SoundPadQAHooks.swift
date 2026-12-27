import Foundation
import LyraCore

#if DEBUG || LYRA_DEV_HOOKS
/// Debug-only test hooks for the sound pads (compiled out of release builds):
///   LYRA_QA_PAD_MODE=sounds     both decks start in Sounds pad mode (layout QA)
///   LYRA_QA_SOUNDS_PANE=1       show the sounds in the song list (after the console is up)
/// Neither plays a sound.
@MainActor
enum SoundPadQAHooks {
    static func applyIfRequested(viewModel: StudioViewModel) {
        let env = ProcessInfo.processInfo.environment
        if env["LYRA_QA_PAD_MODE"] == "sounds" {
            for deck in DeckID.allCases { viewModel.setPadMode(deck, .sounds) }
        }
        if env["LYRA_QA_SOUNDS_PANE"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                viewModel.selectCrateSource(.sounds)
            }
        }
    }
}
#endif
