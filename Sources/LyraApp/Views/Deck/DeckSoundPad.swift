import SwiftUI
import UniformTypeIdentifiers
import LyraCore

// Sound pads, the deck side. In a deck's "Sounds" pad mode its four hot-cue keys show the slot's sound instead of
// the cue: its name, the category where the cue time was, and the whole key in the category's colour while the sound
// plays. A press fires it, the release lets go (holdable sounds stop on release), so the key is a press / release gesture,
// not a click.

// MARK: - Category colours (the UI layer's; the model only knows the category)

enum SoundCategoryStyle {
    static func color(for category: SoundCategory) -> Color {
        switch category {
        case .horns: return KeyLook.amber
        case .sirens: return KeyLook.red
        case .risers: return KeyLook.blue
        case .impacts: return Color(red: 0.62, green: 0.40, blue: 1.0)
        case .rewinds: return KeyLook.green
        case .lasers: return Color(red: 0.10, green: 0.90, blue: 0.95)
        case .whistles: return Color(red: 1.0, green: 0.88, blue: 0.20)
        case .percussion: return Color(red: 1.0, green: 0.38, blue: 0.08)
        case .voice: return Color(red: 1.0, green: 0.36, blue: 0.72)
        case .crowd: return Color(white: 0.96)
        }
    }
}

// MARK: - One sound pad

/// A deck pad in Sounds mode. The playing state is polled ~15 Hz by a task that writes state only when it changes,
/// so an idle pad never redraws and the deck never re-renders for it.
@MainActor
struct DeckSoundPad: View {
    let deck: DeckID
    let index: Int
    let sound: SoundItem?
    let viewModel: StudioViewModel
    var height = KeyLook.drawerKeyHeight
    /// Opens the crate's Sounds pane (an empty pad was clicked).
    let onOpenSounds: () -> Void

    /// True while the pad is pressed. A `GestureState` resets itself when the gesture ends or is cancelled (a
    /// Ctrl-click context menu opening mid-press, the view going away), which a plain `@State` set in `onEnded` does not.
    @GestureState private var isDown = false
    /// The slot this view fired and has not released yet. A release is based on this, not on the current `sound`: the
    /// sound may have been cleared while the pad was held, and a looping sound must still let go.
    @State private var firedSlot: Int?
    /// The press landed on an empty pad: a click that ends normally opens the Sounds pane.
    @State private var pressedEmpty = false
    @State private var isPlaying = false
    @State private var isDropTargeted = false

    private var slot: Int { SoundPadSlotMap.slot(deck: deck, index: index) ?? 0 }
    private var slotLabel: String { SoundPadSlotMap.label(deck: deck, index: index) }
    private var color: Color? { sound.map { SoundCategoryStyle.color(for: $0.category) } }

    var body: some View {
        label
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .keyPlate(color: color, isOn: sound != nil && (isPlaying || isDown), isPressed: isDown)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: KeyLook.radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: KeyLook.radius, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDown) { _, state, _ in state = true }
                    .onEnded { _ in
                        // Only a gesture that ends normally (not a cancelled one) on a pad that was empty at the press.
                        if pressedEmpty { pressedEmpty = false; onOpenSounds() }
                    }
            )
            .onChange(of: isDown) { _, down in
                if down { padPressed() } else { padReleased() }
            }
            .onDisappear { padReleased() }
            .onDrop(of: [.plainText], isTargeted: $isDropTargeted) { providers in
                // A sound goes on this pad; any other text (a song from the crate, a link) is the deck's, as before.
                SoundDrop.handle(providers, onSound: { id in viewModel.assignSound(id, toSlot: slot) },
                                 otherwise: { text in DeckDrop.handleText(text, on: deck, viewModel: viewModel) })
            }
            .contextMenu { SoundPadMenu.items(viewModel: viewModel, slot: slot, current: sound) }
            .task(id: sound?.id) { await pollPlaying() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sound.map { "Sound pad \(slotLabel): \($0.name)" } ?? "Sound pad \(slotLabel): empty")
            .accessibilityHint(sound == nil ? "Opens the Sounds list" : "Press to play")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if sound != nil { viewModel.firePad(deck, index: index); viewModel.releasePad(deck, index: index) } else { onOpenSounds() } }
            .hint(ConsoleHints.soundPad(sound?.name, isHeld: sound?.holdable ?? false,
                                        key: SoundPadKeyboardMap.keyLabel(deck: deck, index: index) ?? ""))
    }

    private func padPressed() {
        if sound != nil {
            pressedEmpty = false
            firedSlot = slot
            viewModel.firePad(deck, index: index)
        } else {
            pressedEmpty = true
        }
    }

    /// Lets go of what this view fired, whatever the pad shows now. Never opens the Sounds pane.
    private func padReleased() {
        guard firedSlot != nil else { return }
        firedSlot = nil
        viewModel.releasePad(deck, index: index)
    }

    private var label: some View {
        KeyLines(title: sound.map { SoundPadText.legend(forName: $0.name) } ?? "Empty",
                 detail: sound?.category.displayName ?? "Add a sound")
            .minimumScaleFactor(0.6)
            .opacity(sound == nil ? 0.6 : 1)
            .padding(.horizontal, 6)
    }

    /// ~15 times a second asks whether the sound is sounding, and writes `isPlaying` only when the answer changes.
    private func pollPlaying() async {
        while !Task.isCancelled {
            let now = sound != nil && viewModel.isPadPlaying(deck, index: index)
            if now != isPlaying { isPlaying = now }
            try? await Task.sleep(for: .milliseconds(66))
        }
    }
}

// MARK: - Shared pieces

enum SoundPadMenu {
    /// "Change sound ▸" (the catalog by category) and "Clear" for one slot.
    @MainActor @ViewBuilder
    static func items(viewModel: StudioViewModel, slot: Int, current: SoundItem?) -> some View {
        Menu("Change sound") {
            ForEach(SoundCatalogGrouping.groups(items: viewModel.soundCatalogItems, query: "")) { group in
                Menu(group.category.displayName) {
                    ForEach(group.items) { item in
                        Button(item.name) { viewModel.assignSound(item.id, toSlot: slot) }
                    }
                }
            }
        }
        Button("Clear", role: .destructive) { viewModel.assignSound("", toSlot: slot) }
            .disabled(current == nil)
    }
}

enum SoundDrop {
    /// Reads dragged text from the providers: a sound (checked) goes to `onSound`; other text to `otherwise`
    /// (dropped on a pad it still belongs to the deck, in the Sounds pane it is ignored). Both run on the main actor.
    /// True when text was dropped.
    @discardableResult
    static func handle(_ providers: [NSItemProvider], onSound: @escaping @MainActor @Sendable (String) -> Void,
                       otherwise: (@MainActor @Sendable (String) -> Void)? = nil) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let text: String?
                if let string = item as? String { text = string }
                else if let data = item as? Data { text = String(data: data, encoding: .utf8) }
                else { text = nil }
                guard let text else { return }
                if let id = SoundDragPayload.soundID(fromDragText: text) {
                    Task { @MainActor in onSound(id) }
                } else if let otherwise {
                    Task { @MainActor in otherwise(text) }
                }
            }
        }
        return accepted
    }
}
