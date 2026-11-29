import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The crate shell pieces (crate plan §3): the collapsed strip, the sources sidebar and
// (in UpNextColumn.swift) the Up next column with the AI DJ card.
// FROZEN: `CrateCollapsedStrip(viewModel:)`, `CrateSourcesSidebar(viewModel:)`, `UpNextColumn(viewModel:)`.

// MARK: - Collapsed strip

/// One 40 pt line: "Show list", search (⌘K), Up next with the next song's name, BPM, key and fit light, the AI DJ
/// countdown, the counts, and a quiet line while files are being analysed. "Show list" (or Up next, the search field,
/// ⌘K) shows the docked crate when it fits under the decks (`canDock`), else opens Browse.
@MainActor
struct CrateCollapsedStrip: View {
    let viewModel: StudioViewModel
    /// The collapsed Advanced console has room for the docked crate (Lite never docks: its list opens Browse).
    var canDock = false
    @ObservedObject private var shell: CrateShellModel
    @ObservedObject private var queue: QueueModel
    @ObservedObject private var aiDJ: AIDJMergeState
    @ObservedObject private var library: TrackLibraryModel
    /// Bumped (calmly) when the fit inputs change, so the next song's lights stay current.
    @State private var fitTick = 0
    @State private var libraryCount = 0

    init(viewModel: StudioViewModel, canDock: Bool = false) {
        self.viewModel = viewModel
        self.canDock = canDock
        self.shell = viewModel.crateShell
        self.queue = viewModel.queue
        self.aiDJ = viewModel.aiDJMerge
        self.library = viewModel.trackLibrary
        self._libraryCount = State(initialValue: viewModel.localLibraryFiles.count)
    }

    var body: some View {
        let _ = fitTick
        let next = nextRow()
        HStack(spacing: 12) {
            CrateListToggleButton(isListShown: false, docks: canDock) { open(nil) }

            CrateSearchField(text: $shell.searchText, focusRequest: $shell.searchFocusRequested,
                             onFocus: { viewModel.openCrateSearch() },
                             isActive: false)
                .frame(width: 250)
                .tutorialAnchor(.crateSearch)

            Button { open(.upNext) } label: {
                HStack(spacing: 8) {
                    CrateStyle.caption("Up next")
                    if let next {
                        CrateFitLight(light: next.fitLight)
                        Text(CrateStripText.next(next) ?? "")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(CrateStyle.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("Nothing queued")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CrateStyle.tertiaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open Up next")
            .layoutPriority(-1)

            Spacer(minLength: 8)

            aiDJReadout
                .layoutPriority(1)

            if let line = CrateStripText.importLine(library.importProgress) {
                Text(line)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(CrateStyle.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 230, alignment: .trailing)
                    .layoutPriority(-2)
                    .accessibilityLabel(line)
            }

            Text(CrateStripText.counts(songs: libraryCount, queued: queue.upcoming.count))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CrateStyle.tertiaryText)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: CGFloat(CrateBrowseRules.collapsedHeight))
        .background(CratePanelBackground(cornerRadius: 14))
        .tutorialAnchor(.crate)
        .tutorialAnchor(.crateCollapsedStrip)
        .onReceive(viewModel.crateFitInputs) { _ in fitTick &+= 1 }
        .onReceive(viewModel.crateShell.libraryCountChanges(for: viewModel)) { libraryCount = $0 }
        .onReceive(viewModel.crateQueueChanges) { _ in fitTick &+= 1 }
    }

    private func open(_ source: CrateSource?) {
        withCrateRegionSwap { viewModel.showCrateList(source, canDock: canDock) }
    }

    private func nextRow() -> UpNextRow? {
        UpNextBuilder.rows(
            items: queue.items, playedIDs: Set(queue.playedIDs), autoAddedIDs: queue.autoAddedIDs,
            deckTrackIDs: viewModel.crateDeckTrackIDs(), reference: viewModel.mixFitReference(for: nil), limit: 1,
            record: { viewModel.trackLibrary.index.record(id: $0) }).first
    }

    @ViewBuilder
    private var aiDJReadout: some View {
        let card = viewModel.crateAICard(next: nil)
        if card.isOn {
            HStack(spacing: 7) {
                CrateAILight(light: card.light)
                Text(card.countdown.map { "AI DJ · \($0)" } ?? "AI DJ")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CrateStyle.primaryText)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .fixedSize()
            .help(card.detail)
        }
    }
}

// MARK: - Crate header buttons

/// A flat crate control with an icon and a short, always-visible label on a soft fill (the crate's height controls:
/// Show list / Hide list, Expand / Shrink). Flat, like the rest of the crate: no keycap.
struct CrateLabeledButton: View {
    let title: String
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .bold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(CrateStyle.primaryText)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
        }
        .buttonStyle(FlatButtonStyle())
        .fixedSize()
        .help(help)
        .accessibilityLabel(title)
        .accessibilityHint(help)
    }
}

/// The list's show / hide control. The strip's "Show list" (chevron up, on its left) and the open crate's "Hide list"
/// (chevron down, on the header's right) are the same button, mirrored.
struct CrateListToggleButton: View {
    /// The list is on screen (the docked or open crate): the button hides it.
    let isListShown: Bool
    /// Strip only: "Show list" docks the crate under the decks (else it opens Browse).
    var docks = true
    let action: () -> Void

    var body: some View {
        CrateLabeledButton(
            title: isListShown ? "Hide list" : "Show list",
            symbol: isListShown ? "chevron.down" : "chevron.up",
            help: isListShown
                ? "Hide the list and show only the decks (Show list brings it back)"
                : (docks ? "Show the list under the decks (⌘K to search)"
                         : "Open the list: the decks fold into one line (⌘K to search)"),
            action: action)
    }
}

extension StudioViewModel {
    /// The track ID loaded on each deck (what "ON A / ON B" and the deck edges compare).
    func crateDeckTrackIDs() -> [DeckID: String] {
        var ids: [DeckID: String] = [:]
        for deck in DeckID.allCases { if let id = deckState(deck).track?.id { ids[deck] = id } }
        return ids
    }
}

// MARK: - Sources sidebar

/// Find (Search everything, Up next, History, AI DJ picks), My music (Library, crates, folders), Streaming. The
/// selected source has an LED dot, nothing else. Crates: new, rename, delete, drop songs on them.
@MainActor
struct CrateSourcesSidebar: View {
    let viewModel: StudioViewModel
    @ObservedObject private var shell: CrateShellModel
    @ObservedObject private var results: CrateResultsModel
    @ObservedObject private var crates: CrateStore

    @State private var renaming: UUID?
    @State private var creating = false
    @State private var draftName = ""
    @State private var crateToDelete: Crate?
    @FocusState private var nameFocused: Bool
    /// The enabled services, kept current from the settings (the sidebar does not observe the whole view model).
    @State private var services: [StreamingService]

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
        self.crates = viewModel.trackLibrary.crates
        self._services = State(initialValue: viewModel.settings.enabledServices)
    }

    private var sections: [CrateSidebarSection] {
        CrateSidebarBuilder.sections(crates: crates.crates, folders: results.folders, counts: results.counts,
                                     enabledServices: services, includesSounds: true)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(sections) { section in
                    sectionHeader(section)
                    ForEach(section.rows) { row in
                        if case .crate(let id) = row.source, renaming == id {
                            nameField(prompt: "Crate name") { commitRename(id) }
                        } else {
                            SidebarRow(row: row, isSelected: shell.source == row.source,
                                       dropTarget: dropHandler(for: row.source)) {
                                viewModel.selectCrateSource(row.source)
                            }
                            .contextMenu { contextMenu(for: row) }
                        }
                    }
                    if section.kind == .myMusic { newCrateRow }
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 8)
        }
        .tutorialAnchor(.crateSources)
        .onReceive(viewModel.crateShell.enabledServicesChanges(for: viewModel)) { services = $0 }
        .tutorialAnchor(.crateTabs)
        .confirmationDialog("Delete this crate?", isPresented: Binding(
            get: { crateToDelete != nil }, set: { if !$0 { crateToDelete = nil } }), presenting: crateToDelete) { crate in
            Button("Delete \"\(crate.name)\"", role: .destructive) {
                if shell.source == .crate(crate.id) { viewModel.selectCrateSource(.library) }
                crates.delete(crate.id)
            }
        } message: { crate in
            Text("The crate and its order go. The \(crate.tracks.count) song\(crate.tracks.count == 1 ? "" : "s") stay where they are.")
        }
    }

    // MARK: Headers and rows

    @ViewBuilder
    private func sectionHeader(_ section: CrateSidebarSection) -> some View {
        HStack {
            CrateStyle.caption(section.title)
            Spacer()
            if section.kind == .myMusic {
                Menu {
                    Button("Add Files or a Folder…") { addFiles() }
                    Button("New Crate…") { beginCreating() }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 22, height: 20)
                        .flatChrome()
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
                .help("Add music or make a crate")
                .accessibilityLabel("Add music or make a crate")
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, section.kind == .find ? 2 : 14)
        .padding(.bottom, 4)
        .frame(height: section.kind == .find ? 22 : 38, alignment: .bottom)
    }

    private var newCrateRow: some View {
        Group {
            if creating {
                nameField(prompt: "New crate") { commitCreate() }
            } else {
                Button { beginCreating() } label: {
                    HStack(spacing: 8) {
                        Spacer().frame(width: 6)
                        Text("+ New crate")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(CrateStyle.tertiaryText)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Make a crate: a playlist of references to your songs")
                .onDrop(of: CrateDragItem.types, isTargeted: nil) { providers in
                    // A song dropped on "+ New crate" makes the crate and puts it in.
                    CrateDragItem.read(providers) { drag in
                        _ = viewModel.createCrate(named: "New crate", adding: [drag])
                    }
                }
            }
        }
    }

    private func nameField(prompt: String, onSubmit: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 6)
            TextField(prompt, text: $draftName)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($nameFocused)
                .onSubmit(onSubmit)
                .onExitCommand { cancelNaming() }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CrateStyle.fieldFill))
        .onAppear {
            nameFocused = true
            CrateSearchFocus.isNaming = true
        }
        .onDisappear { CrateSearchFocus.isNaming = false }
        // Esc (a hidden key equivalent fires before the field's own handler) asks the field to cancel, not the crate.
        .onReceive(CrateSearchFocus.cancelNamingRequests) { cancelNaming() }
        // Clicking elsewhere keeps what was typed (the commits ignore a second call).
        .onChange(of: nameFocused) { _, focused in if !focused { onSubmit() } }
    }

    @ViewBuilder
    private func contextMenu(for row: CrateSidebarRow) -> some View {
        switch row.source {
        case .crate(let id):
            Button("Rename…") {
                draftName = crates.crate(withID: id)?.name ?? ""
                renaming = id
            }
            Button("Queue All Songs") { queueAll(of: id) }
                .disabled((crates.crate(withID: id)?.tracks.isEmpty) ?? true)
            Button(shell.arrangingCrate == id ? "Done Arranging" : "Arrange Songs") {
                viewModel.selectCrateSource(.crate(id))
                shell.arrangingCrate = shell.arrangingCrate == id ? nil : id
            }
            Divider()
            Button("Delete Crate…", role: .destructive) { crateToDelete = crates.crate(withID: id) }
        case .library:
            Button("Add Files or a Folder…") { addFiles() }
        default:
            EmptyView()
        }
    }

    // MARK: Actions

    private func beginCreating() {
        draftName = ""
        renaming = nil
        creating = true
    }

    private func commitCreate() {
        guard creating else { return }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        creating = false
        guard crates.canCreate else {
            viewModel.statusMessage = "That is the most crates Lyra keeps"
            return
        }
        let crate = crates.create(name: name.isEmpty ? "New crate" : name)
        draftName = ""
        viewModel.selectCrateSource(.crate(crate.id))
    }

    private func commitRename(_ id: UUID) {
        guard renaming == id else { return }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        if !name.isEmpty { crates.rename(id, to: name) }
        draftName = ""
    }

    private func cancelNaming() {
        creating = false
        renaming = nil
        draftName = ""
    }

    private func queueAll(of id: UUID) {
        guard let crate = crates.crate(withID: id) else { return }
        let items = crate.tracks.map { CrateTrackDrag(source: $0.source, title: $0.title, artist: $0.artist,
                                                      durationSeconds: $0.durationSeconds, artworkURL: $0.artworkURL).queueItem }
            .filter { CrateStore.isValid($0.source) }
        QueueIntake.add(items, from: crate.name, to: viewModel)
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
        if panel.runModal() == .OK { viewModel.addLocalFiles(panel.urls) }
    }

    /// Dropping a song on a crate row adds it to that crate.
    private func dropHandler(for source: CrateSource) -> (([NSItemProvider]) -> Bool)? {
        guard case .crate(let id) = source else { return nil }
        return { providers in
            CrateDragItem.read(providers) { drag in viewModel.addToCrate([drag], crate: id) }
        }
    }
}

/// One sidebar row: an LED dot on the selection, the title, the count.
private struct SidebarRow: View {
    let row: CrateSidebarRow
    let isSelected: Bool
    let dropTarget: (([NSItemProvider]) -> Bool)?
    let action: () -> Void
    @State private var hovering = false
    @State private var dropTargeted = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isSelected ? StudioPalette.ledGreen : Color.clear)
                    .frame(width: 6, height: 6)
                Text(row.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? CrateStyle.primaryText : CrateStyle.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let count = row.count {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(CrateStyle.tertiaryText)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(dropTargeted ? Color.white.opacity(0.14)
                          : (isSelected ? CrateStyle.rowSelected : (hovering ? CrateStyle.rowHover : Color.clear)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(row.count.map { "\(row.title), \($0) songs" } ?? row.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .modifier(OptionalDrop(handler: dropTarget, targeted: $dropTargeted))
    }
}

/// `.onDrop` only on rows that take songs.
private struct OptionalDrop: ViewModifier {
    let handler: (([NSItemProvider]) -> Bool)?
    @Binding var targeted: Bool

    func body(content: Content) -> some View {
        if let handler {
            content.onDrop(of: CrateDragItem.types, isTargeted: $targeted, perform: handler)
        } else {
            content
        }
    }
}
