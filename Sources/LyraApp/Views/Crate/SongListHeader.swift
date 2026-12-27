import SwiftUI
import AppKit
import Combine
import LyraCore
import LyraDSP

// The song list's top row: where the songs come from, the one search field, the filters, how many songs there are, and
// the size of the list. Flat controls only.

// MARK: - Search field

/// The one search field. `focusRequest` is the "put the cursor here" flag (⌘K, ⌘F): the field takes the focus and
/// clears it.
struct CrateSearchField: View {
    @Binding var text: String
    @Binding var focusRequest: Bool
    var prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CrateStyle.secondaryText)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .accessibilityLabel(prompt)
            if text.isEmpty {
                Text("⌘K")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(CrateStyle.tertiaryText)
            } else {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(CrateStyle.tertiaryText)
                }
                .buttonStyle(.plain)
                .help("Clear the search")
                .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CrateStyle.fieldFill))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(focused ? Color.white.opacity(0.24) : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onChange(of: focused) { _, now in CrateSearchFocus.isFocused = now }
        .onDisappear { if focused { CrateSearchFocus.isFocused = false } }
        .onChange(of: focusRequest) { _, wanted in takeFocus(wanted) }
        .onAppear { takeFocus(focusRequest) }
    }

    private func takeFocus(_ wanted: Bool) {
        guard wanted else { return }
        focused = true
        focusRequest = false
    }
}

/// Whether the search field has the keyboard (Esc clears a search before it brings the decks back).
@MainActor
enum CrateSearchFocus {
    static var isFocused = false
    /// A crate name field in the sidebar (rename / new crate) is open: Esc cancels that first.
    static var isNaming = false
    static let cancelNamingRequests = PassthroughSubject<Void, Never>()
}

// MARK: - Header

@MainActor
struct SongListHeader: View {
    let viewModel: StudioViewModel
    @ObservedObject var shell: CrateShellModel
    @ObservedObject var results: CrateResultsModel
    @ObservedObject var crates: CrateStore
    /// The bigger list: the sources are a sidebar there, and the actions for all songs shown have their menu.
    let isBig: Bool
    /// Bumped when the decks change, so "Fits deck A / B" names the deck that is playing now.
    @State private var fitTick = 0
    /// The enabled services, kept current from the settings (the row does not observe the whole view model).
    @State private var services: [StreamingService]

    init(viewModel: StudioViewModel, isBig: Bool) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
        self.crates = viewModel.trackLibrary.crates
        self.isBig = isBig
        self._services = State(initialValue: viewModel.settings.enabledServices)
    }

    private var sections: [CrateSidebarSection] {
        ConsoleWords.sources(CrateSidebarBuilder.sections(crates: crates.crates, folders: results.folders,
                                                          counts: results.counts, enabledServices: services,
                                                          includesSounds: true))
    }

    var body: some View {
        let _ = fitTick
        let sections = sections
        let title = ConsoleWords.sourceTitle(shell.source, in: sections)
        HStack(spacing: 8) {
            if !isBig { sourceMenu(sections, title: title) }

            CrateSearchField(text: $shell.searchText, focusRequest: $shell.searchFocusRequested,
                             prompt: ConsoleWords.searchPrompt(shell.source, title: title))
                .frame(minWidth: 240, idealWidth: 420, maxWidth: 460)
                .tutorialAnchor(.crateSearch)
                .onChange(of: shell.searchText) { _, text in
                    // One field searches everything: typing while a site or the sounds are open searches the songs.
                    if !text.isEmpty, !shell.source.showsSongTable { viewModel.selectCrateSource(.searchEverything) }
                }

            if shell.source.showsSongTable {
                ForEach(CrateFilterRules.chips(for: shell.filters)) { chip in filterChip(chip) }
                filterMenu
            }

            Spacer(minLength: 8)

            if shell.source.showsSongTable {
                Text(results.resultLine)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CrateStyle.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                if isBig { resultsMenu(title: title) }
            }

            FlatTextButton(title: isBig ? "Show decks" : "Bigger list",
                           symbol: isBig ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: isBig ? "Bring the decks and the mixer back (Esc)"
                                       : "More room for songs: the decks fold into one line (⌘L)") {
                viewModel.setListBig(!isBig)
            }
            .tutorialAnchor(.crateCollapsedStrip)
        }
        .frame(height: 34)
        .onReceive(viewModel.crateFitInputs) { _ in fitTick &+= 1 }
        .onReceive(viewModel.crateShell.enabledServicesChanges(for: viewModel)) { services = $0 }
    }

    // MARK: Sources

    /// Where the songs come from, as one menu that names what is shown now.
    private func sourceMenu(_ sections: [CrateSidebarSection], title: String) -> some View {
        Menu {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        Button { viewModel.selectCrateSource(row.source) } label: {
                            if shell.source == row.source {
                                Label(LiteCrateSources.menuTitle(for: row), systemImage: "checkmark")
                            } else {
                                Text(LiteCrateSources.menuTitle(for: row))
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Add Files or a Folder…") { viewModel.chooseMusicToAdd() }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CrateStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(CrateStyle.secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(width: 176, height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CrateStyle.fieldFill))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("What the list shows: all your songs, one crate or folder, or a streaming site")
        .accessibilityLabel("Songs from")
        .accessibilityValue(title)
        .tutorialAnchor(.crateSources)
    }

    // MARK: Chips

    private func filterChip(_ chip: CrateFilterChip) -> some View {
        Button {
            shell.filters = CrateFilterRules.removing(chip.kind, from: shell.filters)
        } label: {
            HStack(spacing: 6) {
                if chip.kind == .fitsDeck { CrateFitLight(light: .fits) }
                Text(chip.label)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(CrateStyle.tertiaryText)
            }
            .foregroundStyle(CrateStyle.primaryText)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Capsule().fill(CrateStyle.fieldFill))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help("Remove the \(chip.label) filter")
        .accessibilityLabel("\(chip.label) filter, remove")
    }

    private var filterMenu: some View {
        Menu {
            let target = CrateFilterRules.fitsTarget(
                onAir: viewModel.onAirDeckForKeys,
                loaded: Set(DeckID.allCases.filter { viewModel.deckState($0).track != nil }))
            Toggle(CrateFilterRules.fitsLabel(target), isOn: Binding(
                get: { shell.filters.fitsDeck != nil },
                set: { shell.filters.fitsDeck = $0 ? target : nil }))
            if let window = CrateFilterRules.bpmWindow(around: results.referenceBPM) {
                Toggle("Tempo within 4 % (\(CrateFilterRules.bpmLabel(window)))", isOn: Binding(
                    get: { shell.filters.bpmRange != nil },
                    set: { shell.filters.bpmRange = $0 ? window : nil }))
            }
            Menu("Genre") {
                if results.genres.isEmpty {
                    Text("No genres yet")
                } else {
                    ForEach(results.genres, id: \.self) { genre in
                        Toggle(genre, isOn: Binding(
                            get: { shell.filters.genre?.caseInsensitiveCompare(genre) == .orderedSame },
                            set: { shell.filters.genre = $0 ? genre : nil }))
                    }
                }
            }
            Menu("Energy") {
                ForEach(CrateEnergyBand.allCases, id: \.self) { band in
                    Toggle(band.label, isOn: Binding(
                        get: { shell.filters.energyRange.flatMap(CrateEnergyBand.band(for:)) == band },
                        set: { shell.filters.energyRange = $0 ? band.range : nil }))
                }
            }
            Menu("Source") {
                ForEach(TrackOrigin.allCases, id: \.self) { origin in
                    Toggle(CrateFilterRules.sourceName(origin), isOn: Binding(
                        get: { shell.filters.origins.contains(origin) },
                        set: { on in
                            if on { shell.filters.origins.insert(origin) } else { shell.filters.origins.remove(origin) }
                        }))
                }
            }
            Divider()
            Button("Clear Filters") { shell.filters = TrackFilters() }
                .disabled(shell.filters.isEmpty)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 9.5, weight: .bold))
                Text("Filter").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(CrateStyle.secondaryText)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Filter by fit, tempo, genre, energy or source")
        .accessibilityLabel("Add a filter")
    }

    // MARK: Results menu

    private func resultsMenu(title: String) -> some View {
        Menu {
            Button("Add All \(results.rows.count) to Up Next") {
                QueueIntake.add(results.rows.map { CrateTrackDrag(record: $0.result.record).queueItem }.filter { CrateStore.isValid($0.source) },
                                from: title, to: viewModel)
            }
            .disabled(results.rows.isEmpty)
            Menu("Add All to a Crate") {
                ForEach(crates.crates) { crate in
                    Button(crate.name) {
                        viewModel.addToCrate(results.rows.map { CrateTrackDrag(record: $0.result.record) }, crate: crate.id)
                    }
                }
                if !crates.crates.isEmpty { Divider() }
                Button("New Crate…") {
                    viewModel.createCrate(named: shell.searchText.isEmpty ? "New crate" : String(shell.searchText.prefix(40)),
                                          adding: results.rows.map { CrateTrackDrag(record: $0.result.record) })
                }
            }
            .disabled(results.rows.isEmpty)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .frame(width: 26, height: 24)
                .flatChrome()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Add the songs shown to Up next or to a crate")
        .accessibilityLabel("Actions for the songs shown")
    }
}
