import SwiftUI
import AppKit
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). The search field and the filter chips row (crate plan §3 Search, concept image
// `crate.png`): one field that searches everything, chips for Fits deck A / B, a BPM range, a genre, an energy band
// and the sources, "+ Filter" for the rest, the sort menu and the result count.
// U5's shell embeds `CrateShellSearchBar(viewModel:resultCount:)` (bound to `viewModel.crateShell`); the Library
// and History lists use `CrateSearchBar` with their own state. What the chips do lives in `CrateFilterChips`
// (LyraCore, tested). Flat controls only: no glow, no blur; the only light is the fit chip's LED.

extension Notification.Name {
    /// Post it to put the cursor in the crate's search field (⌘K / ⌘F). The visible search bar takes the focus.
    static let crateSearchShouldFocus = Notification.Name("lyra.crate.search.focus")
}

// MARK: - The bar

@MainActor
struct CrateSearchBar: View {
    @ObservedObject var viewModel: StudioViewModel
    @Binding var text: String
    @Binding var filters: TrackFilters
    @Binding var sort: TrackSort
    var prompt = "Search everything"
    var resultCount: Int
    var showsSort = true

    @FocusState private var focused: Bool

    private var isSearching: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty || !filters.isEmpty }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                field.frame(minWidth: 200, idealWidth: 300, maxWidth: 340)
                chips
                Spacer(minLength: 6)
                trailing
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    field
                    trailing
                }
                ScrollView(.horizontal, showsIndicators: false) { chips }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .crateSearchShouldFocus)) { _ in focused = true }
    }

    // MARK: The field

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onKeyPress(.escape) {
                    if !text.isEmpty {
                        text = ""
                    } else if focused {
                        focused = false
                        viewModel.collapseCrate()
                    }
                    return .handled
                }
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.38))
                }
                .buttonStyle(.plain)
                .help("Clear the search")
                .accessibilityLabel("Clear the search")
            } else if !focused {
                Text("⌘K")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.3))
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.055))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(focused ? 0.20 : 0.07), lineWidth: 1)
        }
    }

    // MARK: Chips

    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(CrateFilterChips.chips(for: filters)) { chip in
                CrateChipView(chip: chip) { filters = CrateFilterChips.removing(chip, from: filters) }
            }
            CrateFilterMenu(viewModel: viewModel, library: viewModel.trackLibrary, filters: $filters)
        }
        .fixedSize()
    }

    // MARK: Count and sort

    private var trailing: some View {
        HStack(spacing: 10) {
            if showsSort { sortMenu }
            Text(CrateFilterChips.resultCountText(resultCount, isSearching: isSearching))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(SongTableSortRule.menuKeys, id: \.self) { key in
                Button {
                    sort = TrackSort(key: key, ascending: sort.key == key ? sort.ascending : key != .energy)
                } label: {
                    if sort.key == key { Label(SongTableSortRule.name(of: key), systemImage: "checkmark") } else { Text(SongTableSortRule.name(of: key)) }
                }
            }
            // Best fit has one meaningful direction (the best match first).
            if sort.key != .bestFit {
                Divider()
                Button(sort.ascending ? "Reverse Order" : "Original Direction") { sort.ascending.toggle() }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Sort: \(SongTableSortRule.name(of: sort.key))")
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .flatChrome()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose how the songs are ordered")
    }
}

/// The bar bound to the crate shell's own state (U5's header row embeds this one).
@MainActor
struct CrateShellSearchBar: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var shell: CrateShellModel
    var resultCount: Int
    var prompt = "Search everything"

    init(viewModel: StudioViewModel, resultCount: Int, prompt: String = "Search everything") {
        self.viewModel = viewModel
        self.shell = viewModel.crateShell
        self.resultCount = resultCount
        self.prompt = prompt
    }

    var body: some View {
        CrateSearchBar(viewModel: viewModel, text: $shell.searchText, filters: $shell.filters, sort: $shell.sort,
                       prompt: prompt, resultCount: resultCount)
    }
}

// MARK: - One chip

private struct CrateChipView: View {
    let chip: CrateChip
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 6) {
                if chip.showsLight {
                    HardwareLED(color: StudioPalette.ledGreen, isOn: true, width: 6, height: 6)
                }
                Text(chip.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.4))
            }
            .foregroundStyle(Color.white.opacity(0.9))
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background { Capsule().fill(Color.white.opacity(0.07)) }
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Remove this filter")
        .accessibilityLabel("\(chip.title) filter. Remove")
    }
}

// MARK: - + Filter

private struct CrateFilterMenu: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var library: TrackLibraryModel
    @Binding var filters: TrackFilters
    @State private var genres: [String] = []

    private var loadedDecks: [DeckID] { DeckID.allCases.filter { viewModel.deckState($0).track != nil } }

    var body: some View {
        Menu {
            let playing = viewModel.mixFitReference(for: nil)
            ForEach(loadedDecks) { deck in
                Button {
                    filters = CrateFilterChips.togglingFit(filters, deck: deck)
                } label: {
                    if filters.fitsDeck == deck { Label("Fits deck \(deck.rawValue)", systemImage: "checkmark") } else { Text("Fits deck \(deck.rawValue)") }
                }
            }
            Button {
                filters = CrateFilterChips.togglingTempo(filters, referenceBPM: playing?.bpm)
            } label: {
                if filters.bpmRange != nil { Label("Tempo ±4 % of the playing song", systemImage: "checkmark") } else { Text("Tempo ±4 % of the playing song") }
            }
            .disabled(filters.bpmRange == nil && playing?.bpm == nil)
            Divider()
            Menu("Genre") {
                if genres.isEmpty { Text("No genres yet") }
                ForEach(genres, id: \.self) { genre in
                    Button {
                        filters = CrateFilterChips.togglingGenre(filters, genre: genre)
                    } label: {
                        if filters.genre?.caseInsensitiveCompare(genre) == .orderedSame { Label(genre, systemImage: "checkmark") } else { Text(genre) }
                    }
                }
            }
            Menu("Energy") {
                ForEach(CrateEnergyBand.allCases) { band in
                    Button {
                        filters = CrateFilterChips.togglingEnergy(filters, band: band)
                    } label: {
                        if filters.energyRange.flatMap(CrateEnergyBand.init(range:)) == band { Label(band.title, systemImage: "checkmark") } else { Text(band.title) }
                    }
                }
            }
            Menu("Source") {
                ForEach(TrackOrigin.allCases, id: \.self) { origin in
                    Button {
                        filters = CrateFilterChips.togglingOrigin(filters, origin: origin)
                    } label: {
                        if filters.origins.contains(origin) { Label(CrateFilterChips.originName(origin), systemImage: "checkmark") } else { Text(CrateFilterChips.originName(origin)) }
                    }
                }
            }
            if !filters.isEmpty {
                Divider()
                Button("Clear All Filters") { filters = TrackFilters() }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 9.5, weight: .bold))
                Text("Filter").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color.white.opacity(0.6))
            .padding(.horizontal, 11)
            .frame(height: 28)
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a filter: fits a deck, tempo, genre, energy, source")
        // The genre list reads the whole index: refreshed a moment after the library settles, never per change.
        .task(id: library.index.count / 50) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            genres = library.index.topGenres(limit: 16)
        }
    }
}
