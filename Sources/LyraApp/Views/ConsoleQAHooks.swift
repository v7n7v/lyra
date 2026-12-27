import Foundation
import LyraCore

#if DEBUG || LYRA_DEV_HOOKS
/// Test hooks that put the console in a state worth a picture (compiled out of release builds; none plays a sound):
///   LYRA_QA_PAD_MODE=sounds         both decks start in Sounds pad mode
///   LYRA_QA_DRAWERS=A|B|AB|ABM      these decks start with their drawer open; M: the mixer's too
///   LYRA_QA_EFFECT_MENU=1           Deck A's effect menu open (with LYRA_QA_DRAWERS=A)
///   LYRA_QA_SOUNDS_PANE=1           show the sounds in the song list
///   LYRA_QA_SEARCH=<text>           type into the search field
///   LYRA_QA_SETTINGS=general|aidj   open Settings on that tab
///   LYRA_QA_AIDJ_SETUP=1|more       open the AI DJ's options (read by their button); more: "More about mixing" too
///   LYRA_QA_AIDJ_PICKS=1            the AI DJ picks the songs itself (with LYRA_QA_FRESH, which saves nothing)
///   LYRA_QA_PANEL=outputs|lessons|moved   open the speakers panel (read by the More menu), the lesson list, or the
///                                   note that tells who knew the two consoles what moved
///   LYRA_QA_SOURCE=<service>|history|picks|upnext   show that source in the song list
///   LYRA_QA_UPNEXT_FOLDED=1         fold Up next away
///   LYRA_QA_BIG_LIST=1              the bigger song list, the decks folded into one line
///   LYRA_QA_HINT=<text>             the top line explains something, as if the pointer were on it
///   LYRA_QA_POINTER=<steps>         points at, clicks and drags the real controls (ConsoleQAPointer)
@MainActor
enum ConsoleQAHooks {
    static let environment = ProcessInfo.processInfo.environment
    static var opensAIDJSetup: Bool { environment["LYRA_QA_AIDJ_SETUP"] != nil }
    static var opensMoreMixing: Bool { environment["LYRA_QA_AIDJ_SETUP"] == "more" }
    static var opensEffectMenu: Bool { environment["LYRA_QA_EFFECT_MENU"] != nil }
    static var panel: String? { environment["LYRA_QA_PANEL"] }

    static func applyIfRequested(viewModel: StudioViewModel) {
        ConsoleQAPointer.runIfRequested(viewModel: viewModel)
        if environment["LYRA_QA_AIDJ_PICKS"] != nil, environment["LYRA_QA_FRESH"] != nil {
            viewModel.updateAIDJSetup { $0.source = .pickForMe }
        }
        if environment["LYRA_QA_PAD_MODE"] == "sounds" {
            for deck in DeckID.allCases { viewModel.setPadMode(deck, .sounds) }
        }
        if let decks = environment["LYRA_QA_DRAWERS"] {
            for deck in DeckID.allCases where decks.contains(deck.rawValue) { viewModel.setDeckDrawer(deck, open: true, remember: false) }
            if decks.contains("M") { viewModel.setToneDrawer(open: true, remember: false) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))   // after the console is up
            if environment["LYRA_QA_SOUNDS_PANE"] != nil { viewModel.selectCrateSource(.sounds) }
            if let name = environment["LYRA_QA_SOURCE"], let source = source(named: name) { viewModel.selectCrateSource(source) }
            if environment["LYRA_QA_UPNEXT_FOLDED"] != nil { viewModel.crateShell.upNextFolded = true }
            if environment["LYRA_QA_BIG_LIST"] != nil { viewModel.setListBig(true) }
            if panel == "lessons" { TutorialEntry.openPicker(viewModel) }
            if panel == "moved" { viewModel.headerStatus.updateTip = ConsoleWords.whatMoved }
            if let text = environment["LYRA_QA_SEARCH"] { viewModel.crateShell.searchText = text }
            if let text = environment["LYRA_QA_HINT"] { ConsoleHintModel.shared.enter("qa", text) }
            if let tab = environment["LYRA_QA_SETTINGS"] { viewModel.openSettings(tab == "aidj" ? .aiDJ : .general) }
        }
    }

    private static func source(named name: String) -> CrateSource? {
        switch name {
        case "history": return .history
        case "picks": return .aiDJPicks
        case "upnext": return .upNext
        case "library": return .library
        default: return StreamingService(rawValue: name).map(CrateSource.streaming)
        }
    }
}
#endif
