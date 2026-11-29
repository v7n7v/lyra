import SwiftUI
import AppKit
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The open crate's header row (crate plan §3 "Search"): the one search field (⌘K), the
// filter chips, the result line and the crate's height buttons. Flat controls only.

// MARK: - Search field

/// The one search field. `focusRequest` is the shell's "put the cursor here" flag (⌘K, ⌘F): the field takes the focus
/// and clears it. `onFocus` fires when the field gains focus by a click (the collapsed strip opens Browse).
struct CrateSearchField: View {
    @Binding var text: String
    @Binding var focusRequest: Bool
    var prompt = "Search everything"
    var onFocus: (() -> Void)? = nil
    /// False for the collapsed strip once the crate is open: it must not take (and clear) the focus request meant for
    /// the open crate's field.
    var isActive = true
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
                .accessibilityLabel("Search everything")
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
        .onChange(of: focused) { _, now in
            if now { onFocus?() }
            if isActive { CrateSearchFocus.isFocused = now }
        }
        .onDisappear { if isActive, focused { CrateSearchFocus.isFocused = false } }
        .onChange(of: focusRequest) { _, wanted in takeFocus(wanted) }
        .onAppear { takeFocus(focusRequest) }
    }

    private func takeFocus(_ wanted: Bool) {
        guard wanted, isActive else { return }
        focused = true
        focusRequest = false
    }
}

/// Whether the open crate's search field has the keyboard (Esc clears a non-empty search instead of collapsing the crate).
@MainActor
enum CrateSearchFocus {
    static var isFocused = false
    /// A crate name field in the sidebar (rename / new crate) is open: Esc cancels it instead of collapsing the crate.
    static var isNaming = false
    static let cancelNamingRequests = PassthroughSubject<Void, Never>()
}

// MARK: - Header

/// Search field, filter chips, "+ Filter", the result line, the results menu, and the height buttons.
@MainActor
struct CrateSearchHeader: View {
    let viewModel: StudioViewModel
    @ObservedObject var shell: CrateShellModel
    @ObservedObject var results: CrateResultsModel
    @ObservedObject var crates: CrateStore
    let layout: CrateShellLayout
    /// Bumped when the decks change, so "Fits deck A / B" names the deck that is playing now.
    @State private var fitTick = 0

    init(viewModel: StudioViewModel, layout: CrateShellLayout) {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.results = viewModel.crateShell.results
        self.crates = viewModel.trackLibrary.crates
        self.layout = layout
    }

    var body: some View {
        let _ = fitTick
        HStack(spacing: 8) {
            CrateSearchField(text: $shell.searchText, focusRequest: $shell.searchFocusRequested)
                .frame(minWidth: 220, idealWidth: 420, maxWidth: 460)
                .tutorialAnchor(.crateSearch)
                .onChange(of: shell.searchText) { _, text in
                    // One field searches everything: typing while a streaming site is open searches the songs instead.
                    if !text.isEmpty, shell.source.streamingService != nil || shell.source == .sounds {
                        viewModel.selectCrateSource(.searchEverything)
                    }
                }

            // The Sounds pane has its own search and no song filters.
            if shell.source != .sounds {
                ForEach(CrateFilterRules.chips(for: shell.filters)) { chip in
                    filterChip(chip)
                }
                filterMenu
            }

            Spacer(minLength: 8)

            if shell.source.showsSongTable {
                Text(results.resultLine)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(CrateStyle.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                resultsMenu
            }

            heightButtons
        }
        .frame(height: 34)
        .onReceive(viewModel.crateFitInputs) { _ in fitTick &+= 1 }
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

    private var resultsMenu: some View {
        Menu {
            Button("Queue All \(results.rows.count) Shown") {
                QueueIntake.add(results.rows.map { CrateTrackDrag(record: $0.result.record).queueItem }.filter { CrateStore.isValid($0.source) },
                                from: sourceName, to: viewModel)
            }
            .disabled(results.rows.isEmpty)
            Menu("Add All Shown to Crate") {
                ForEach(crates.crates) { crate in
                    Button(crate.name) {
                        viewModel.addToCrate(results.rows.map { CrateTrackDrag(record: $0.result.record) }, crate: crate.id)
                    }
                }
                if !crates.crates.isEmpty { Divider() }
                Button("New Crate…") {
                    viewModel.createCrate(named: sourceName == "Search" ? "New crate" : sourceName,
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
        .help("Queue or save the songs shown")
        .accessibilityLabel("Actions for the songs shown")
    }

    private var sourceName: String {
        switch shell.source {
        case .searchEverything: return shell.searchText.isEmpty ? "Search" : String(shell.searchText.prefix(40))
        case .upNext: return "Up next"
        case .history: return "History"
        case .aiDJPicks: return "AI DJ picks"
        case .library: return "Library"
        case .crate(let id): return crates.crate(withID: id)?.name ?? "Crate"
        case .folder(let path): return CrateSidebarBuilder.folderTitle(path)
        case .streaming(let service): return service.displayName
        case .sounds: return "Sounds"
        }
    }

    // MARK: Height

    /// Expand (Docked -> Browse -> Full) or Shrink (Full -> Browse), then Hide list. Esc still collapses the crate.
    private var heightButtons: some View {
        HStack(spacing: 6) {
            switch layout.presentation {
            case .docked, .strip:
                CrateLabeledButton(
                    title: "Expand", symbol: "arrow.up.left.and.arrow.down.right",
                    help: "Expand the list: the decks fold into one line and the songs fill the window") {
                    viewModel.setCrateHeight(.browse)
                }
            case .browse:
                CrateLabeledButton(
                    title: "Expand", symbol: "arrow.up.left.and.arrow.down.right",
                    help: "Full crate: the waveforms shrink to overviews (Esc goes back to the decks)") {
                    viewModel.setCrateHeight(.full)
                }
            case .full:
                CrateLabeledButton(
                    title: "Shrink", symbol: "arrow.down.right.and.arrow.up.left",
                    help: layout.isForcedFull
                        ? "The window is short, so the crate uses Full: the waveforms shrink to overviews"
                        : "Back to Browse: the waveforms stay on top (Esc goes back to the decks)") {
                    viewModel.setCrateHeight(.browse)
                }
                .disabled(layout.isForcedFull)
            }
            CrateListToggleButton(isListShown: true) { viewModel.hideCrateList() }
        }
    }
}
