import SwiftUI
import LyraCore

// Point at a control and the top line says what it does, at once (`ConsoleHints` has the texts). macOS shows its own
// tooltip beside the pointer only after a while; it stays, for whoever looks there.

/// The explanation on screen now. Only the top line watches it, so pointing at things redraws nothing else.
@MainActor
final class ConsoleHintModel: ObservableObject {
    static let shared = ConsoleHintModel()

    @Published private(set) var text: String?
    /// When the pointer came to the control that is explained now: a message that arrived later (you pressed it) goes first.
    private(set) var enteredAt: Date = .distantPast
    private var stack = ConsoleHintStack()
    private var settling: Task<Void, Never>?

    /// The pointer came to the control `id`, or its text changed while the pointer is on it.
    func enter(_ id: String, _ text: String) {
        if stack.enter(id, text: text) { enteredAt = Date() }
        settle()
    }

    func leave(_ id: String) {
        stack.leave(id)
        settle()
    }

    /// From control to control the text changes at once. The first one waits a moment (the pointer may only pass by), and
    /// the last one stays a moment (the pointer crosses the gaps between keys).
    private func settle() {
        settling?.cancel()
        settling = nil
        guard stack.current != text else { return }
        if text != nil, let next = stack.current {
            text = next
            return
        }
        let wait = text == nil ? 0.1 : 0.3
        settling = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.text = self.stack.current
        }
    }
}

private struct ConsoleHintModifier: ViewModifier {
    let text: String
    let showsTooltip: Bool
    @State private var id = UUID().uuidString
    @State private var isInside = false

    func body(content: Content) -> some View {
        content
            .help(showsTooltip ? text : "")
            .onHover { inside in
                isInside = inside
                if inside { ConsoleHintModel.shared.enter(id, text) } else { ConsoleHintModel.shared.leave(id) }
            }
            .onChange(of: text) { _, new in if isInside { ConsoleHintModel.shared.enter(id, new) } }
            .onDisappear { ConsoleHintModel.shared.leave(id) }
        #if DEBUG || LYRA_DEV_HOOKS
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ConsoleQAPointer.places[id] = ($0, text) }
            .onChange(of: text) { _, new in ConsoleQAPointer.places[id]?.text = new }
            .onDisappear { ConsoleQAPointer.places[id] = nil }
        #endif
    }
}

extension View {
    /// Says what this control does: on the top line while the pointer is on it, and as its tooltip (`tooltip: false` where
    /// one would cover the thing it explains, the waveforms).
    func hint(_ text: String, tooltip: Bool = true) -> some View {
        modifier(ConsoleHintModifier(text: text, showsTooltip: tooltip))
    }
}
