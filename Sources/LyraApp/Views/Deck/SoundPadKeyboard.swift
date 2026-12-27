import SwiftUI
import AppKit
import LyraCore

// Sound pads from the computer keyboard: Z X C V fire Deck A's pads 1-4 and M , . / fire Deck B's, a press fires and
// the release lets go. Only while that deck's drawer is open with its pads on Sounds, and no text field or web page has the
// keyboard (`ConsoleShortcutButtons.isTypingInTextInput`). SwiftUI keyboard shortcuts have no key-up, so this is a local
// NSEvent monitor (the console installs it while it is on screen). Keys are matched by physical key code
// (`SoundPadKeyboardMap`), never with Command, Control or Option, and a held key does not repeat the sound. Only the
// console's own window takes them (not an agent window or any other Lyra window), and never while a lesson runs.

@MainActor
final class SoundPadKeyboard {
    private weak var viewModel: StudioViewModel?
    private var monitor: Any?
    /// The window the console lives in, set by the host view when it joins or leaves a window.
    weak var consoleWindow: NSWindow?
    private var resignObserver: NSObjectProtocol?
    /// The key codes pressed (and fired) by this monitor; their release is always delivered, even if the deck left
    /// Sounds mode or a text field took the keyboard while the key was down.
    private var held: [UInt16: (deck: DeckID, index: Int)] = [:]

    init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    func start() {
        guard monitor == nil else { return }
        // A key released while another app is in front never reaches us: let go of the sounds when we lose the keyboard.
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releaseAll()
                self?.viewModel?.releaseAllPads()   // and the pads a mouse is holding
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        releaseAll()
    }

    /// Lets go of every pad this monitor is holding (the console went away, or the app lost the keyboard).
    func releaseAll() {
        guard let viewModel else { held.removeAll(); return }
        for (_, target) in held { viewModel.releasePad(target.deck, index: target.index) }
        held.removeAll()
    }

    /// True when the event was a pad key and is consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let viewModel else { return false }
        switch event.type {
        case .keyUp:
            guard let target = held.removeValue(forKey: event.keyCode) else { return false }
            viewModel.releasePad(target.deck, index: target.index)
            return true
        case .keyDown:
            guard let target = SoundPadKeyboardMap.target(forKeyCode: event.keyCode) else { return false }
            // A key already down is ours until released: swallow its auto-repeat.
            if held[event.keyCode] != nil { return true }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasCommand = !flags.intersection([.command, .control, .option]).isEmpty
            guard SoundPadKeyboardMap.accepts(hasCommandModifier: hasCommand, isRepeat: event.isARepeat),
                  Self.mayFire(viewModel: viewModel, deck: target.deck, window: event.window,
                               consoleWindow: consoleWindow) else { return false }
            held[event.keyCode] = target
            viewModel.firePad(target.deck, index: target.index)
            return true
        default:
            return false
        }
    }

    /// The pad's own conditions: the deck's drawer is open and its pads are sounds (Lyra remembers that choice, so with the
    /// drawer closed a letter key must not play a horn out of nowhere), the console's own window is the key window and shows no
    /// running lesson (a lesson owns the keyboard: `SoundPadKeyboardMap.tutorialBlocksPads`), and no text
    /// field or web page has focus.
    private static func mayFire(viewModel: StudioViewModel, deck: DeckID, window: NSWindow?,
                                consoleWindow: NSWindow?) -> Bool {
        guard viewModel.padMode(deck) == .sounds, viewModel.console.openDrawers.contains(deck),
              !SoundPadKeyboardMap.tutorialBlocksPads(viewModel.tutorial.state),
              let window, let consoleWindow, window === consoleWindow,
              window.isKeyWindow, window === NSApp.keyWindow,
              window.attachedSheet == nil,
              !ConsoleShortcutButtons.isTypingInTextInput else { return false }
        return true
    }
}

/// Installs the monitor while the console is on screen.
struct SoundPadKeyboardHost: NSViewRepresentable {
    let viewModel: StudioViewModel

    func makeCoordinator() -> Coordinator { Coordinator(SoundPadKeyboard(viewModel: viewModel)) }

    func makeNSView(context: Context) -> NSView {
        let view = HostView(frame: .zero)
        view.keyboard = context.coordinator.keyboard
        context.coordinator.keyboard.start()
        return view
    }

    /// Tells the keyboard which window the console is in.
    final class HostView: NSView {
        weak var keyboard: SoundPadKeyboard?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            keyboard?.consoleWindow = window
            if window == nil { keyboard?.releaseAll() }
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        MainActor.assumeIsolated { coordinator.keyboard.stop() }
    }

    @MainActor
    final class Coordinator {
        let keyboard: SoundPadKeyboard
        init(_ keyboard: SoundPadKeyboard) { self.keyboard = keyboard }
    }
}
