import SwiftUI
import AppKit

extension View {
    /// Quit works while this sheet is open. AppKit refuses to quit over a sheet unless its window says otherwise.
    func sheetAllowsQuitting() -> some View { background(QuitPermission().frame(width: 0, height: 0)) }
}

private struct QuitPermission: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
}
