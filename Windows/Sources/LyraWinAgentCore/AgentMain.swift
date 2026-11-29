import CLyraWinWebView
import Foundation
import LyraCore

public enum AgentPaths {
    /// `%LOCALAPPDATA%\Lyra\WebView2\Deck{A|B}`: one browser profile per deck (the two helpers run side by
    /// side, so they cannot share one). `LYRA_WEBVIEW2_USER_DATA` replaces the `%LOCALAPPDATA%\Lyra\WebView2`
    /// base (tests and probes use a scratch folder).
    public static func userDataFolder(deck: DeckID, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        var base: String
        if let override = environment["LYRA_WEBVIEW2_USER_DATA"], !override.isEmpty {
            base = override
        } else {
            var local = environment["LOCALAPPDATA"] ?? ""
            if local.isEmpty { local = NSHomeDirectory() + "\\AppData\\Local" }
            base = local + "\\Lyra\\WebView2"
        }
        while base.hasSuffix("\\") || base.hasSuffix("/") { base.removeLast() }
        return base + "\\Deck" + deck.rawValue
    }
}

public enum AgentMain {
    /// The helper's entry point (the `LyraWinAgent`, `LyraAgentA` and `LyraAgentB` executables call this).
    /// `defaultDeck` applies when the command line has no `--deck`.
    public static func run(defaultDeck: DeckID = .a) -> Never {
        lyra_attach_parent_console()   // windowed-subsystem helper: logging reaches a launching shell, if any
        let arguments = AgentArguments.parse(CommandLine.arguments, defaultDeck: defaultDeck)
        guard MainLoop.initialize() else { exit(1) }

        // Deck helpers are only ever launched by Lyra. If the parent is already gone, exit instead of
        // becoming an orphan player.
        guard let parentPID = arguments.parentPID ?? ParentWatcher.launchingParentPID() else { exit(0) }

        let agent = DeckAgent(deck: arguments.deck, userDataFolder: AgentPaths.userDataFolder(deck: arguments.deck),
                              appPID: parentPID, masterDeviceID: arguments.masterDeviceID, cueDeviceID: arguments.cueDeviceID)
        agent.watchParent(parentPID)
        let code = withExtendedLifetime(agent) { MainLoop.run() }
        exit(code)
    }
}
