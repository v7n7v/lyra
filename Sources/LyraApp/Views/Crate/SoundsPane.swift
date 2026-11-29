import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import LyraCore

// The crate's Sounds pane (the sound pads' library). Flat, like the rest of the crate: one toolbar row (bank,
// search, Import, ⋯), the eight pad slots, and a flat list of sounds grouped by category. A sound is previewed with
// its row's play button, assigned with the row's "Assign" menu, or dragged onto a slot here or onto a deck pad that
// is in Sounds mode. LIGHT RULE: a small category dot is the only colour; nothing glows or animates.

/// What the set-name prompt is for.
private enum SetNamePrompt {
    case create, rename

    var title: String { self == .create ? "New set" : "Rename set" }
    var message: String {
        self == .create ? "Starts empty, or as a copy of the current set." : "Any set can be renamed."
    }
}

@MainActor
struct SoundsPane: View {
    let viewModel: StudioViewModel

    @State private var searchText = ""
    @State private var showOptions = false
    @State private var importProblem: String?
    /// The set-name prompt (New set… / Rename…) and the delete confirmation.
    @State private var namePrompt: SetNamePrompt?
    @State private var setName = ""
    @State private var confirmDelete = false
    /// Bumped when the model changes (throttled, so steady publishes still refresh it) and after the pane's own actions, so the lists redraw even where
    /// the model does not publish. The pane never observes the whole view model.
    @State private var tick = 0

    var body: some View {
        let _ = tick
        let bank = viewModel.activeSoundBank
        let items = viewModel.soundCatalogItems
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: 10) {
            toolbar(bank: bank)
            HStack(alignment: .top, spacing: 18) {
                padGrid(bank: bank, byID: byID)
                    .frame(width: SoundsPaneMetrics.gridWidth)
                soundList(items: items, bank: bank)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.top, 2)
        .onReceive(viewModel.objectWillChange.throttle(for: .milliseconds(120), scheduler: RunLoop.main, latest: true)) { _ in tick &+= 1 }
        .alert(namePrompt?.title ?? "", isPresented: Binding(
            get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } })) {
            TextField("Name", text: $setName)
            switch namePrompt {
            case .create:
                Button("Create") { _ = viewModel.createSoundBank(named: setName, duplicatingActive: false); tick &+= 1 }
                Button("Duplicate Current") { _ = viewModel.createSoundBank(named: setName, duplicatingActive: true); tick &+= 1 }
            case .rename:
                Button("Rename") { _ = viewModel.renameActiveSoundBank(to: setName); tick &+= 1 }
            case nil:
                EmptyView()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(namePrompt?.message ?? "")
        }
        .alert("Delete “\(bank.name)”?", isPresented: $confirmDelete) {
            Button("Delete Set", role: .destructive) { _ = viewModel.deleteActiveSoundBank(); tick &+= 1 }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The pad assignments in this set are lost. The sounds themselves stay in the library. The pads go back to Party.")
        }
        .alert("Couldn't import that sound", isPresented: Binding(
            get: { importProblem != nil }, set: { if !$0 { importProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importProblem ?? "")
        }
    }

    // MARK: Toolbar

    private func toolbar(bank: SoundPadBank) -> some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(viewModel.soundBanks) { item in
                    Button {
                        viewModel.selectSoundBank(item.id)
                        tick &+= 1
                    } label: {
                        if item.id == bank.id { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                    }
                }
                Divider()
                Button("New set…") {
                    setName = ""
                    namePrompt = .create
                }
                Button("Rename…") {
                    setName = bank.name
                    namePrompt = .rename
                }
                Button("Delete set") { confirmDelete = true }
                    .disabled(bank.isBuiltIn)
            } label: {
                HStack(spacing: 5) {
                    CrateStyle.caption("Bank")
                    Text(bank.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .flatChrome()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("The bank of eight pad assignments that the decks' Sounds pads play")
            .accessibilityLabel("Sound bank: \(bank.name)")

            FlatSearchField(prompt: "Search sounds", text: $searchText)
                .frame(minWidth: 140, idealWidth: 240, maxWidth: 280)

            Spacer(minLength: 8)

            FlatTextButton(title: "Import", symbol: "square.and.arrow.down",
                           help: "Add your own sounds (WAV, AIFF, MP3 or M4A)") { importSounds() }

            Button { showOptions.toggle() } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(FlatButtonStyle(isOn: showOptions))
            .help("Sounds volume and Fire on the beat")
            .accessibilityLabel("Sounds options")
            .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                SoundsOptionsPanel(viewModel: viewModel)
            }
        }
        .frame(height: 28)
    }

    // MARK: Pad grid

    private func padGrid(bank: SoundPadBank, byID: [String: SoundItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CrateStyle.caption("Pads · drag a sound onto a pad")
            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: SoundPadSlotMap.padsPerDeck)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(0..<SoundPadSlotMap.slotCount, id: \.self) { slot in
                    let id = bank.slots.indices.contains(slot) ? bank.slots[slot] : ""
                    SoundSlotCell(slot: slot, sound: byID[id], viewModel: viewModel, onChange: { tick &+= 1 })
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: List

    @ViewBuilder
    private func soundList(items: [SoundItem], bank: SoundPadBank) -> some View {
        let groups = SoundCatalogGrouping.groups(items: items, query: searchText)
        if groups.isEmpty {
            VStack(spacing: 6) {
                Text(searchText.isEmpty ? "No sounds yet" : "No sounds match")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CrateStyle.secondaryText)
                Text(searchText.isEmpty ? "Import a WAV, AIFF, MP3 or M4A to add your own." : "Try fewer words.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(CrateStyle.tertiaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    ForEach(groups) { group in
                        HStack(spacing: 6) {
                            Circle().fill(SoundCategoryStyle.color(for: group.category)).frame(width: 6, height: 6)
                            CrateStyle.caption(group.category.displayName)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 3)
                        ForEach(group.items) { item in
                            SoundListRow(item: item, bank: bank, viewModel: viewModel, onChange: { tick &+= 1 })
                        }
                    }
                }
                .padding(.trailing, 6)
            }
            .scrollIndicators(.automatic)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Import

    private func importSounds() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.wav, .aiff, .mp3, .mpeg4Audio]
        panel.message = "Choose sounds to add (WAV, AIFF, MP3 or M4A)"
        guard panel.runModal() == .OK else { return }
        var failures: [String] = []
        for url in panel.urls {
            do { try viewModel.importSound(from: url) } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        tick &+= 1
        if !failures.isEmpty { importProblem = failures.prefix(3).joined(separator: "\n") }
    }
}

enum SoundsPaneMetrics {
    /// Four slots of 86 pt with 6 pt gaps.
    static let gridWidth: CGFloat = 4 * 86 + 3 * 6
}

// MARK: - A pad slot in the pane

/// One of the eight slots (A1…B4): the sound's name, a category dot, the slot's name in its deck's colour. Click
/// previews it; a sound dragged here takes the slot; right-click offers Change sound and Clear.
@MainActor
private struct SoundSlotCell: View {
    let slot: Int
    let sound: SoundItem?
    let viewModel: StudioViewModel
    let onChange: () -> Void
    @State private var targeted = false
    @State private var hovering = false

    var body: some View {
        let deck = SoundPadSlotMap.target(forSlot: slot)?.deck ?? .a
        Button {
            if let sound { viewModel.previewSound(sound.id) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(SoundPadSlotMap.label(forSlot: slot))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(StudioPalette.accent(for: deck))
                    Spacer(minLength: 0)
                    if let sound {
                        Circle().fill(SoundCategoryStyle.color(for: sound.category)).frame(width: 6, height: 6)
                    }
                }
                .frame(height: 14)
                Text(sound.map { SoundPadText.legend(forName: $0.name) } ?? SoundPadText.emptyLegend)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(sound == nil ? CrateStyle.tertiaryText : CrateStyle.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(height: 16, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(targeted ? Color.white.opacity(0.16) : (hovering ? CrateStyle.rowSelected : CrateStyle.cardFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(targeted ? Color.white.opacity(0.55) : CrateStyle.cardStroke, lineWidth: targeted ? 1.25 : 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onDrop(of: [.plainText], isTargeted: $targeted) { providers in
            SoundDrop.handle(providers, onSound: { id in
                viewModel.assignSound(id, toSlot: slot)
                onChange()
            })
        }
        .contextMenu {
            SoundPadMenu.items(viewModel: viewModel, slot: slot, current: sound)
        }
        .help(sound.map { "\(SoundPadSlotMap.label(forSlot: slot)): \($0.name). Click to preview; right-click to change or clear." }
              ?? "\(SoundPadSlotMap.label(forSlot: slot)) is empty. Drag a sound here, or use a sound's Assign menu.")
        .accessibilityLabel("Pad \(SoundPadSlotMap.label(forSlot: slot)): \(sound?.name ?? "empty")")
    }
}

// MARK: - A row of the list

@MainActor
private struct SoundListRow: View {
    let item: SoundItem
    let bank: SoundPadBank
    let viewModel: StudioViewModel
    let onChange: () -> Void
    @State private var hovering = false

    private var isImported: Bool {
        if case .imported = item.source { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 8) {
            FlatIconButton(symbol: "play.fill", help: "Preview \(item.name)") { viewModel.previewSound(item.id) }
            Text(item.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(CrateStyle.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            if isImported {
                FlatTag(text: "yours")
            }
            Spacer(minLength: 8)
            Text(SoundPadText.duration(item.durationSeconds))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(CrateStyle.tertiaryText)
                .monospacedDigit()
            assignMenu
        }
        .padding(.horizontal, 4)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? CrateStyle.rowHover : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onDrag { NSItemProvider(object: SoundDragPayload.text(forSoundID: item.id) as NSString) }
        .help("Drag onto a pad here or on a deck that is in Sounds mode")
    }

    private var assignMenu: some View {
        Menu {
            Section("Assign to Deck A") { slotButtons(0..<SoundPadSlotMap.padsPerDeck) }
            Section("Assign to Deck B") { slotButtons(SoundPadSlotMap.padsPerDeck..<SoundPadSlotMap.slotCount) }
            if isImported {
                Divider()
                Button("Remove", role: .destructive) {
                    viewModel.removeImportedSound(item.id)
                    onChange()
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Assign")
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .flatChrome()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Put this sound on a pad (A1…B4)")
        .accessibilityLabel("Assign \(item.name) to a pad")
    }

    private func slotButtons(_ slots: Range<Int>) -> some View {
        ForEach(Array(slots), id: \.self) { slot in
            let currentID = bank.slots.indices.contains(slot) ? bank.slots[slot] : ""
            let currentName = viewModel.soundCatalogItems.first { $0.id == currentID }?.name
            Button {
                viewModel.assignSound(item.id, toSlot: slot)
                onChange()
            } label: {
                Text(SoundPadSlotMap.label(forSlot: slot) + (currentName.map { " · \($0)" } ?? ""))
            }
        }
    }
}

// MARK: - The ⋯ panel

/// Sounds volume and "Fire on the beat": the two settings of the sound pads. A small flat popover (a menu cannot
/// hold a slider).
@MainActor
private struct SoundsOptionsPanel: View {
    let viewModel: StudioViewModel
    @State private var volume: Double
    @State private var quantize: Bool
    /// True while the slider is being dragged: the engine follows live, the settings are written when it lets go.
    @State private var isDragging = false

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        _volume = State(initialValue: Double(viewModel.settings.soundsVolume))
        _quantize = State(initialValue: viewModel.settings.soundsQuantize)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Sounds volume")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(Int((volume * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(CrateStyle.secondaryText)
                        .monospacedDigit()
                }
                Slider(value: $volume, in: 0...1, onEditingChanged: { editing in
                    isDragging = editing
                    if !editing { viewModel.setSoundsVolume(Float(volume)) }   // the drag ended: save once
                })
                    .controlSize(.small)
                    // Live to the engine while dragging; a change with no drag (a keyboard or VoiceOver step) saves.
                    .onChange(of: volume) { _, newValue in viewModel.setSoundsVolume(Float(newValue), persist: !isDragging) }
                    .accessibilityLabel("Sounds volume")
            }
            Toggle(isOn: $quantize) {
                Text("Fire on the beat")
                    .font(.system(size: 12, weight: .semibold))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .onChange(of: quantize) { _, on in viewModel.setSoundsQuantize(on) }
            Text("A pad press waits for the next beat of the playing deck.")
                .font(.system(size: 10.5))
                .foregroundStyle(CrateStyle.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            Divider().overlay(CrateStyle.divider)
            Text("Keys (a deck in Sounds mode, no text field focused): Z X C V play Deck A's pads, M , . / Deck B's.")
                .font(.system(size: 10.5))
                .foregroundStyle(CrateStyle.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 260)
    }
}
