import AppKit
import LyraCore

// Overhaul ownership: U6 (wave 2). The table itself: an `NSTableView` that takes the song table's keys
// (1 / 2, Return, Shift+Return, Space, Esc) and is the `CrateTableKeyOwner` the console yields Space, Shift+Space,
// `[` and `]` to (docs/plans/overhaul-ownership.md §2.7). Also reports hover so the row keycaps follow the pointer.

@MainActor
final class SongNSTableView: NSTableView, CrateTableKeyOwner {
    /// A key the table understands (nil = pass it on to AppKit: arrows, page keys, Command shortcuts).
    var onKey: ((SongTableKeys.Key, _ shift: Bool, _ hasCommandModifier: Bool) -> Bool)?
    /// A console key arrived while the table has focus (the owner protocol).
    var onConsoleKey: ((CrateTableConsoleKey) -> Void)?
    /// The row under the pointer, nil when it leaves the table.
    var onHover: ((Int?) -> Void)?
    /// Where the pointer is in the table; nil when it left.
    var onPointer: ((NSPoint?) -> Void)?
    /// A right-click landed on this row (the controller selects it when it is not selected).
    var onContextClick: ((Int) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    // MARK: Keys

    func handleConsoleKey(_ key: CrateTableConsoleKey) {
        onConsoleKey?(key)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let shift = flags.contains(.shift)
        let hasCommand = !flags.intersection([.command, .control, .option]).isEmpty

        let key: SongTableKeys.Key?
        switch event.keyCode {
        case 36, 76: key = .returnKey
        case 49: key = .space
        case 53: key = .escape
        default:
            if let character = event.charactersIgnoringModifiers?.first { key = .character(character) } else { key = nil }
        }
        if let key {
            // A held Return or digit key must not queue or load again and again.
            if event.isARepeat {
                switch key {
                case .returnKey, .character("1"), .character("2"): return
                default: break
                }
            }
            if onKey?(key, shift, hasCommand) == true { return }
        }
        super.keyDown(with: event)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerMoved(event)
    }

    private func pointerMoved(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        onHover?(row >= 0 ? row : nil)
        onPointer?(point)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerMoved(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
        onPointer?(nil)
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        onContextClick?(row)
        return super.menu(for: event)
    }

    // MARK: Drawing

    override func drawGrid(inClipRect clipRect: NSRect) {}
    override func drawBackground(inClipRect clipRect: NSRect) {}
}
