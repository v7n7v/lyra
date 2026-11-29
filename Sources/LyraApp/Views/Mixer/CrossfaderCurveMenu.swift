import SwiftUI
import AppKit
import LyraCore

// Overhaul U1: the crossfader's curve menu (plan §4 Mixer: "Right-click the crossfader; also in Settings").
//
// The crossfader is an AppKit layer view that tracks the mouse itself, so a SwiftUI `.contextMenu` would depend on how
// the event travels up from it. This transparent overlay avoids the question: it takes part in hit testing only for a
// right-click (or a control-click), so every left click, drag and scroll still reaches the fader underneath, and it
// opens a native menu of the three curves with the current one ticked. It draws nothing and costs nothing per frame.

struct CrossfaderCurveMenuHost: NSViewRepresentable {
    var current: CrossfaderCurve
    var onSelect: (CrossfaderCurve) -> Void

    func makeNSView(context: Context) -> CrossfaderCurveMenuNSView {
        let view = CrossfaderCurveMenuNSView()
        view.current = current
        view.onSelect = onSelect
        return view
    }

    func updateNSView(_ view: CrossfaderCurveMenuNSView, context: Context) {
        view.current = current
        view.onSelect = onSelect
    }
}

@MainActor
final class CrossfaderCurveMenuNSView: NSView {
    var current: CrossfaderCurve = .constantPower
    var onSelect: ((CrossfaderCurve) -> Void)?

    override var isOpaque: Bool { false }

    /// Only a secondary click is ours; everything else falls through to the fader below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, Self.isSecondaryClick(event) else { return nil }
        return super.hitTest(point)
    }

    private static func isSecondaryClick(_ event: NSEvent) -> Bool {
        switch event.type {
        case .rightMouseDown: return true
        case .leftMouseDown: return event.modifierFlags.contains(.control)
        default: return false
        }
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(with: event) }

    override func mouseDown(with event: NSEvent) {
        if Self.isSecondaryClick(event) { showMenu(with: event) } else { super.mouseDown(with: event) }
    }

    private func showMenu(with event: NSEvent) {
        let menu = NSMenu(title: "Crossfader curve")
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem.sectionHeader(title: "Crossfader curve"))
        for entry in CrossfaderCurveEntry.entries(current: current) {
            let item = NSMenuItem(title: entry.title, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.curve.rawValue
            item.state = entry.isChecked ? .on : .off
            item.toolTip = entry.caption
            menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let curve = CrossfaderCurve(rawValue: raw) else { return }
        onSelect?(curve)
    }
}

extension View {
    /// Right-click (or control-click) opens the crossfader curve menu over this view; left clicks pass through.
    func crossfaderCurveMenu(current: CrossfaderCurve, onSelect: @escaping (CrossfaderCurve) -> Void) -> some View {
        overlay { CrossfaderCurveMenuHost(current: current, onSelect: onSelect) }
    }
}
