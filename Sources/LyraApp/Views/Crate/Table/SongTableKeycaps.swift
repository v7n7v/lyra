import SwiftUI
import AppKit
import LyraCore

// Overhaul ownership: U6 (wave 2). The row keycaps A, B and + (crate plan §2 rule 4, §4): Load A, Load B and
// Queue as small hardware keycaps (E5's `.hardwareKeycap(… metrics: .small)`), shown on the hovered or selected
// row only. One SwiftUI host exists for the whole table; it moves to the active row, so no row ever owns a
// SwiftUI view. The keys are drawn once (static views); nothing animates per frame.
// LIGHT RULE: the LED lens and the lit legend are the only light; no halo, no wash on the key face.

enum SongKeycapKind: Sendable {
    case loadA, loadB, queue
}

/// The three keys. `onTap` is called on the main actor with the key that was pressed.
struct SongRowKeycaps: View {
    let theme: StudioColorTheme
    let onTap: @MainActor (SongKeycapKind) -> Void

    var body: some View {
        HStack(spacing: 6) {
            key("A", color: theme.deckA, help: "Load on Deck A (1)", kind: .loadA)
            key("B", color: theme.deckB, help: "Load on Deck B (2)", kind: .loadB)
            key("+", color: nil, help: "Add to Up Next (Return)", kind: .queue)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
        .fixedSize()
    }

    private func key(_ legend: String, color: Color?, help: String, kind: SongKeycapKind) -> some View {
        Button { onTap(kind) } label: {
            Text(legend)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(color ?? Color.white.opacity(0.85))
                .frame(width: SongKeycapHost.keyWidth, height: SongKeycapHost.keyHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: color, pose: .rest, metrics: .small)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The AppKit view that carries the keys into a row. It only takes clicks on the keys themselves.
@MainActor
final class SongKeycapHost: NSHostingView<SongRowKeycaps> {
    static let keyWidth: CGFloat = 24
    static let keyHeight: CGFloat = 20
    /// Three keys, two gaps and the padding.
    static let width: CGFloat = keyWidth * 3 + 6 * 2 + 4
    static let height: CGFloat = keyHeight + 4

    required init(rootView: SongRowKeycaps) {
        super.init(rootView: rootView)
        translatesAutoresizingMaskIntoConstraints = true
        // The host keeps the size it is given; SwiftUI never resizes it (no layout feedback inside a table row).
        sizingOptions = []
        setFrameSize(NSSize(width: Self.width, height: Self.height))
        // The keycap wall is drawn inside the key frame; nothing may draw outside the row.
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
