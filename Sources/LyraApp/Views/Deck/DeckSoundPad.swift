import SwiftUI
import UniformTypeIdentifiers
import LyraCore

// Sound pads, the deck side. In a deck's "Sounds" pad mode its four hot-cue keys show the slot's sound instead of
// the cue: the name on the legend, the category where the cue time was, and an LED in the category colour that
// lights while the sound plays. A press fires it, the release lets go (holdable sounds stop on release), so the key
// is a press / release gesture, not a click. LIGHT RULE: the only light is the key's LED lens and its lit legend.

// MARK: - Category colours (the UI layer's; the model only knows the category)

enum SoundCategoryStyle {
    static func color(for category: SoundCategory) -> Color {
        switch category {
        case .horns: return StudioPalette.ledAmber
        case .sirens: return StudioPalette.ledRed
        case .risers: return StudioPalette.ledBlue
        case .impacts: return Color(red: 0.62, green: 0.40, blue: 1.0)
        case .rewinds: return StudioPalette.ledGreen
        case .lasers: return Color(red: 0.10, green: 0.90, blue: 0.95)
        case .whistles: return Color(red: 1.0, green: 0.88, blue: 0.20)
        case .percussion: return Color(red: 1.0, green: 0.38, blue: 0.08)
        case .voice: return Color(red: 1.0, green: 0.36, blue: 0.72)
        case .crowd: return Color(white: 0.96)
        }
    }

    /// The lens colour of an empty pad: a dark, neutral lens.
    static let emptyLED = Color(white: 0.55)
}

// MARK: - The Cues | Sounds switch in the deck's header

/// Two mini keycaps ("Cues", "Sounds"); the selected one lights its LED and legend. 26 pt tall, inside the 30 pt header.
@MainActor
struct DeckPadModeSwitch: View {
    let deck: DeckID
    let viewModel: StudioViewModel
    /// Bumped by the deck after a change, so the switch redraws even where the model does not publish.
    @Binding var refresh: Int

    var body: some View {
        let _ = refresh
        HardwareSegmented(
            selection: Binding(
                get: { viewModel.padMode(deck) },
                set: { newMode in
                    viewModel.setPadMode(deck, newMode)
                    refresh &+= 1
                }),
            options: [(value: PadMode.cues, label: "Cues"), (value: PadMode.sounds, label: "Sounds")],
            ledColor: StudioPalette.ledBlue,
            height: 24
        )
        .fixedSize(horizontal: true, vertical: false)
        .help("What the four pads do: hot cues, or sounds (horns, sirens, risers…). In Sounds mode the keys \(deck == .a ? "Z X C V" : "M , . /") fire them.")
        .accessibilityLabel("Pad mode")
        .accessibilityValue(viewModel.padMode(deck) == .sounds ? "Sounds" : "Cues")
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
    private var color: Color { sound.map { SoundCategoryStyle.color(for: $0.category) } ?? SoundCategoryStyle.emptyLED }
    private var pose: KeycapPose { isDown ? .pressed : (isPlaying ? .latched : .rest) }

    var body: some View {
        let keyHint = SoundPadKeyboardMap.keyLabel(deck: deck, index: index) ?? ""
        label
            .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
            .hardwareKeycap(led: color, pose: pose, metrics: .legacy(cornerRadius: 12))
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
            .help(sound.map { "\($0.name) (\($0.category.displayName)). Press to play\($0.holdable ? ", hold to keep it going" : "")" + (keyHint.isEmpty ? "" : " · key \(keyHint)")
                    + ". Right-click to change or clear." }
                  ?? "Empty pad \(slotLabel). Click to pick a sound in the Sounds list, or drag one here.")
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

    @ViewBuilder
    private var label: some View {
        VStack(spacing: 2) {
            if let sound {
                Text(SoundPadText.legend(forName: sound.name))
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .ledLegend(color, isOn: isPlaying || isDown, offColor: Color.white.opacity(0.88))
                Text(sound.category.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(Color.white.opacity(0.45))
            } else {
                Text(SoundPadText.emptyLegend)
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.34))
                Text(slotLabel)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.30))
            }
        }
        .padding(.horizontal, 6)
        .offset(y: -3)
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
