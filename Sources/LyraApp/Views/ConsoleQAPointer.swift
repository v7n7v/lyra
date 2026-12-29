#if DEBUG || LYRA_DEV_HOOKS
import AppKit
import LyraCore

/// Points at and presses the real controls in an unattended test (compiled out of release builds):
///
///   LYRA_QA_POINTER="move 62,392; click 62,392; wait 2; drag 583,318 640,318; double 300,600; key k cmd; type temple;
///                    hold 420,345 1; dragmix 120 2"
///
/// `hold` presses and lets go after so many seconds.
/// `dragmix` takes the start of the mix area on a waveform, wherever it is by then, so many points along and holds it there
/// for so many seconds before it lets go.
/// The events go straight to Lyra's own window. The pointer on the screen stays where it is, and no other app sees any of
/// it. Points count from the window's top left, as in the pictures of LYRA_SNAPSHOT_DIR. After each step the log says
/// what the top line explains; after a press also what the console looks like now.
@MainActor
enum ConsoleQAPointer {
    static func runIfRequested(viewModel: StudioViewModel) {
        guard let script = ProcessInfo.processInfo.environment["LYRA_QA_POINTER"] else { return }
        let steps = script.split(separator: ";").map { $0.split(separator: " ").map(String.init) }.filter { !$0.isEmpty }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))   // the songs are on the decks by then
            for step in steps {
                await run(step)
                let hint = ConsoleHintModel.shared.text.map { "\"\($0)\"" } ?? "no explanation"
                log(step.joined(separator: " ") + " -> " + (step[0] == "move" ? hint : state(of: viewModel) + " | " + hint))
            }
        }
    }

    private static func state(of viewModel: StudioViewModel) -> String {
        var parts = DeckID.allCases.map { deck -> String in
            let state = viewModel.deckState(deck), params = state.params
            return String(format: "%@ \"%@\" %@ %.1fs vol %.2f rate %.3f fx %@", deck.rawValue, state.track?.title ?? "-",
                          viewModel.isPlaying(deck) ? "plays" : "waits", viewModel.telemetry.playhead(for: deck).currentTime,
                          params.channelFader, state.playbackRate, params.fxEnabled ? "\(params.fxMode)" : "off")
        }
        parts.append(String(format: "cross %.2f master %.2f", viewModel.masterParams.crossfader, viewModel.masterParams.masterVolume))
        parts.append("drawers \(viewModel.console.openDrawers.map(\.rawValue).sorted().joined())\(viewModel.console.isToneOpen ? "+tone" : "")")
        parts.append("up next \(viewModel.queue.upcoming.count)")
        parts.append("list \(viewModel.crateShell.source.storageID)\(viewModel.isListBig ? " big" : "")")
        if viewModel.isAIDJOn { parts.append("AI DJ: \(viewModel.aiDJNow)") }
        if viewModel.isAutoTransitioning { parts.append("mixing") }
        return parts.joined(separator: ", ")
    }

    private static func run(_ step: [String]) async {
        guard let window = NSApp.windows.filter({ $0.isVisible && $0.contentView != nil })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return log("no window") }
        let points = step.dropFirst().compactMap(point)
        switch step[0] {
        case "wait":
            try? await Task.sleep(for: .seconds(step.dropFirst().first.flatMap(Double.init) ?? 1))
        case "move":
            guard let to = points.first else { return }
            self.point(at: to, window)
            try? await Task.sleep(for: .milliseconds(450))   // longer than the hint waits
        case "click", "double":
            guard let at = points.first else { return }
            self.point(at: at, window)
            for count in 1...(step[0] == "double" ? 2 : 1) {
                send(.leftMouseDown, at, window, clicks: count)
                try? await Task.sleep(for: .milliseconds(60))
                send(.leftMouseUp, at, window, clicks: count)
                try? await Task.sleep(for: .milliseconds(60))
            }
            try? await Task.sleep(for: .milliseconds(450))
        case "hold":
            guard let at = points.first else { return }
            self.point(at: at, window)
            send(.leftMouseDown, at, window)
            try? await Task.sleep(for: .seconds(step.last.flatMap(Double.init) ?? 1))
            send(.leftMouseUp, at, window)
            try? await Task.sleep(for: .milliseconds(450))
        case "drag":
            guard points.count == 2 else { return }
            await drag(points[0], points[1], window)
        case "dragmix":
            let numbers = step.dropFirst().compactMap(Double.init)
            guard let edge = lanes(in: window.contentView).lazy.compactMap(\.mixEdgeForTests).first, let distance = numbers.first else {
                return log("no mix area in view")
            }
            let start = CGPoint(x: edge.x, y: (window.contentView?.bounds.height ?? window.frame.height) - edge.y)
            await drag(start, CGPoint(x: start.x + distance, y: start.y), window, hold: numbers.dropFirst().first ?? 0)
        case "key":
            let flags: NSEvent.ModifierFlags = step.dropFirst(2).reduce(into: []) { flags, name in
                switch name {
                case "cmd": flags.insert(.command)
                case "shift": flags.insert(.shift)
                case "opt": flags.insert(.option)
                default: break
                }
            }
            if step.count > 1 { press(step[1] == "space" ? " " : step[1], flags, window) }
            try? await Task.sleep(for: .milliseconds(300))
        case "type":
            for letter in step.dropFirst().joined(separator: " ") {
                press(String(letter), [], window)
                try? await Task.sleep(for: .milliseconds(40))
            }
        default:
            log("unknown step")
        }
    }

    private static func drag(_ from: CGPoint, _ to: CGPoint, _ window: NSWindow, hold: Double = 0) async {
        send(.leftMouseDown, from, window)
        for step in 1...12 {
            let share = CGFloat(step) / 12
            try? await Task.sleep(for: .milliseconds(16))
            send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share), window)
        }
        if hold > 0 { try? await Task.sleep(for: .seconds(hold)) }
        send(.leftMouseUp, to, window)
        try? await Task.sleep(for: .milliseconds(200))
    }

    private static func lanes(in view: NSView?) -> [StageLaneNSView] {
        guard let view else { return [] }
        return (view as? StageLaneNSView).map { [$0] } ?? view.subviews.flatMap { lanes(in: $0) }
    }

    private static func point(_ text: String) -> CGPoint? {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
    }

    private static func send(_ type: NSEvent.EventType, _ point: CGPoint, _ window: NSWindow, clicks: Int = 1) {
        if let event = event(type, point, window, clicks: clicks) { window.sendEvent(event) }
    }

    private static func event(_ type: NSEvent.EventType, _ point: CGPoint, _ window: NSWindow, clicks: Int = 0) -> NSEvent? {
        let height = window.contentView?.bounds.height ?? window.frame.height
        return NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: height - point.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0)
    }

    /// SwiftUI only believes in the pointer on the screen. The made-up one looks up which explained control is under it
    /// (each notes its place in a test build) and puts its text on the top line, as `hint` does.
    private static func point(at point: CGPoint, _ window: NSWindow) {
        ConsoleHintModel.shared.leave(hintID)
        // The song table is AppKit's own and takes a move as it is.
        if let table = songTable(in: window.contentView), let move = event(.mouseMoved, point, window) {
            let inside = table.visibleRect.contains(table.convert(move.locationInWindow, from: nil))
            if inside { table.mouseMoved(with: move) } else { table.mouseExited(with: move) }
        }
        let under = places.values.filter { $0.frame.contains(point) && !$0.text.isEmpty }
        if let nearest = under.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            ConsoleHintModel.shared.enter(hintID, nearest.text)
        }
    }

    private static func songTable(in view: NSView?) -> SongNSTableView? {
        guard let view else { return nil }
        if let table = view as? SongNSTableView { return table }
        return view.subviews.lazy.compactMap { songTable(in: $0) }.first
    }

    private static let hintID = "qa-pointer"
    /// Where each explained control is in the window, with its text.
    static var places: [String: (frame: CGRect, text: String)] = [:]

    private static func press(_ key: String, _ flags: NSEvent.ModifierFlags, _ window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 0) else { continue }
            // As AppKit does it: a plain key goes to the text being edited first, any other one to the shortcuts.
            let isTyping = flags.isEmpty && window.firstResponder is NSTextView
            if type == .keyDown, !isTyping,
               window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { continue }
            window.sendEvent(event)
        }
    }

    private static func log(_ text: String) {
        FileHandle.standardError.write(Data("[qa-pointer] \(text)\n".utf8))
    }
}
#endif
