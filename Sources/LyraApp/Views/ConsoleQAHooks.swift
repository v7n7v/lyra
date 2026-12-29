import AppKit
import WebKit
import LyraCore
import LyraDSP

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
///   LYRA_QA_PANEL=outputs|cast|lessons|moved   open the speakers panel or the casting panel (read by the More menu; made-up
///                                   speakers, nothing is looked for on the network), the lesson list, or the note that
///                                   tells who knew the two consoles what moved
///   LYRA_QA_SOURCE=<service>|history|picks|upnext   show that source in the song list
///   LYRA_QA_PAGE=<address>          with LYRA_QA_SOURCE=<service>: open this page of the site in the pane
///   LYRA_QA_TWO_PAGES=1             with LYRA_QA_SOURCE=<service>: its library and its search side by side
///   LYRA_QA_PAGE_SCRIPT=<file>      run its lines in that page, 8 s after it opened and 3 s apart (a file holds one script;
///                                   several files with "," between them); logs what each answers, then saves a picture of
///                                   the page as page.png beside the other pictures (they can't show web content)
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

    /// Two speakers that don't exist, one of them playing: enough for a picture of the casting panel.
    static func pretendToCast(_ manager: GoogleCastManager) {
        let names = ["Living room TV", "Kitchen speaker"]
        manager.devices = names.map { CastDevice(id: $0, name: $0, model: "Test", host: "127.0.0.1", port: 9) }
        manager.activeDevice = manager.devices[0]
        manager.state = .casting(names[0])
    }

    /// Moves every waveform in `view` to where the music is, just before a picture of it is taken.
    static func catchUp(_ view: NSView) {
        (view as? WaveformTileLaneNSView)?.catchUp()
        (view as? SmoothScrubberNSView)?.catchUp()
        (view as? HardwareVUMeterNSView)?.catchUp()
        view.subviews.forEach(catchUp)
    }

    private static var mover: Timer?

    /// Moves the waveforms and the level meter along while pictures are taken: macOS stops their own timers while the
    /// display sleeps, and a waveform needs a moment to draw the part it has just come to.
    static func keepMoving() {
        guard mover == nil else { return }
        mover = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                for window in NSApp.windows where window.isVisible { window.contentView.map(catchUp) }
            }
        }
    }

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
            await runPageScripts(viewModel)
        }
    }

    private static func runPageScripts(_ viewModel: StudioViewModel) async {
        guard let service = environment["LYRA_QA_SOURCE"].flatMap(StreamingService.init(rawValue:)),
              environment["LYRA_QA_PAGE"] != nil || environment["LYRA_QA_PAGE_SCRIPT"] != nil else { return }
        CrateLayoutStore.shared.update { $0.settingMode(environment["LYRA_QA_TWO_PAGES"] == nil ? .leftOnly : .split) }
        let slot = CratePaneSlot(service: service, page: .browse)
        if let url = environment["LYRA_QA_PAGE"].flatMap(URL.init(string:)) { CratePaneBridge.load(url, in: slot, viewModel) }
        try? await Task.sleep(for: .seconds(8))
        let page = CratePaneBridge.webView(for: slot, viewModel: viewModel)
        for path in (environment["LYRA_QA_PAGE_SCRIPT"] ?? "").split(separator: ",") {
            guard let script = try? String(contentsOfFile: String(path), encoding: .utf8) else { continue }
            let answer = try? await page.evaluateJavaScript(script)
            FileHandle.standardError.write(Data("[qa-page] \(path.split(separator: "/").last ?? "") -> \(answer.map { "\($0)" } ?? "no answer")\n".utf8))
            try? await Task.sleep(for: .seconds(3))
        }
        if let folder = environment["LYRA_SNAPSHOT_DIR"], let picture = try? await page.takeSnapshot(configuration: nil),
           let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("page.png"))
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
