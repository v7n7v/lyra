import Foundation
import LyraCore

#if DEBUG || LYRA_DEV_HOOKS
/// Test hooks that put the console in a state worth a picture (compiled out of release builds; none plays a sound):
///   LYRA_QA_PAD_MODE=sounds         both decks start in Sounds pad mode
///   LYRA_QA_DRAWERS=A|B|AB          these decks start with their "Pads and effects" drawer open
///   LYRA_QA_SOUNDS_PANE=1           show the sounds in the song list
///   LYRA_QA_SEARCH=<text>           type into the search field
///   LYRA_QA_SETTINGS=general|aidj   open Settings on that tab
///   LYRA_QA_AIDJ_SETUP=1            open the AI DJ setup (read by its key)
@MainActor
enum ConsoleQAHooks {
    static let environment = ProcessInfo.processInfo.environment
    static var opensAIDJSetup: Bool { environment["LYRA_QA_AIDJ_SETUP"] != nil }

    static func applyIfRequested(viewModel: StudioViewModel) {
        if environment["LYRA_QA_PAD_MODE"] == "sounds" {
            for deck in DeckID.allCases { viewModel.setPadMode(deck, .sounds) }
        }
        if let decks = environment["LYRA_QA_DRAWERS"] {
            for deck in DeckID.allCases where decks.contains(deck.rawValue) { viewModel.setDeckDrawer(deck, open: true, remember: false) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))   // after the console is up
            if environment["LYRA_QA_SOUNDS_PANE"] != nil { viewModel.selectCrateSource(.sounds) }
            if let text = environment["LYRA_QA_SEARCH"] { viewModel.crateShell.searchText = text }
            if let tab = environment["LYRA_QA_SETTINGS"] { viewModel.openSettings(tab == "aidj" ? .aiDJ : .general) }
        }
    }
}
#endif
