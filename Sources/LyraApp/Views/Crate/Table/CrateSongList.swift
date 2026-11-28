import SwiftUI
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). A song list over one crate source: the search bar and chips row on top, the song
// table below (`CrateSongList`). The Library and History lists (`CrateLibraryLists`) are two of these; L1's Lite
// crate can use one with `showsWaveform: false, showsEnergy: false`.
//
// `CrateSongListModel` keeps the rows: it searches the track index (`searchTracks(_:in:)`), builds the table rows
// and rebuilds them only when something that shows in them changed: the text, the chips, the order, the index, the
// history, the queue, or what plays (the playing song's tempo, key and energy, the songs on the decks).

@MainActor
final class CrateSongListModel: ObservableObject {
    struct Inputs: Equatable {
        var source: CrateSource
        var text: String
        var filters: TrackFilters
        var sort: TrackSort
    }

    @Published private(set) var rows: [SongTableRow] = []

    private weak var viewModel: StudioViewModel?
    private var inputs: Inputs?
    private var lastSignature: Int?
    private var cancellables = Set<AnyCancellable>()
    private var searchTask: Task<Void, Never>?

    /// Starts following the view model (once).
    func attach(_ viewModel: StudioViewModel) {
        guard self.viewModel == nil else { return }
        self.viewModel = viewModel
        let library = viewModel.trackLibrary
        library.$index.dropFirst()
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        library.crates.objectWillChange
            .receive(on: DispatchQueue.main)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        viewModel.$history.dropFirst()
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        viewModel.queue.objectWillChange
            .receive(on: DispatchQueue.main)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        // Everything else (the decks) changes the rows only through the signature; look twice a second at most.
        viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refreshIfSignatureChanged() }.store(in: &cancellables)
    }

    /// New text, chips, order or source. Typing waits a moment so a fast typist searches once.
    func setInputs(_ new: Inputs, debounced: Bool) {
        guard new != inputs else { return }
        let textOnly = inputs.map { $0.source == new.source && $0.filters == new.filters && $0.sort == new.sort } ?? false
        inputs = new
        searchTask?.cancel()
        if debounced && textOnly {
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        } else {
            refresh()
        }
    }

    private func refreshIfSignatureChanged() {
        guard let viewModel, viewModel.crateTableSignature() != lastSignature else { return }
        refresh()
    }

    func refresh() {
        guard let viewModel, let inputs else { return }
        let query = TrackSearchQuery(text: inputs.text, filters: inputs.filters, sort: inputs.sort)
        var results = viewModel.searchTracks(query, in: inputs.source)
        Self.applySampleNames(&results)
        let built = SongTableRows.build(results, context: viewModel.crateTableContext())
        lastSignature = viewModel.crateTableSignature()
        if built != rows { rows = built }
    }

    /// A bundled sample shows its real title and artist, not its file name.
    private static func applySampleNames(_ results: inout [TrackSearchResult]) {
        for index in results.indices {
            guard case .local(let path) = results[index].record.source, path.contains("/Samples/"),
                  let sample = TutorialSampleLibrary.sample(forFileURL: URL(fileURLWithPath: path)) else { continue }
            results[index].record.title = String(sample.title.prefix(TrackRecord.maxTextLength))
            results[index].record.artist = String(sample.artist.prefix(TrackRecord.maxTextLength))
        }
    }
}

@MainActor
struct CrateSongList<Accessory: View>: View {
    @ObservedObject var viewModel: StudioViewModel
    var source: CrateSource
    @Binding var searchText: String
    var prompt = "Search everything"
    var showsWaveform = true
    var showsEnergy = true
    var showsPlayedTime = false
    var emptyTitle = "No Songs"
    var emptyDetail = ""
    /// Buttons beside the search bar (Add Files, Queue All); gets the rows now shown.
    var accessory: ([SongTableRow]) -> Accessory

    @StateObject private var model = CrateSongListModel()
    @State private var filters = TrackFilters()
    @State private var sort: TrackSort

    init(viewModel: StudioViewModel, source: CrateSource, searchText: Binding<String>, defaultSort: TrackSort = TrackSort(),
         prompt: String = "Search everything", showsWaveform: Bool = true, showsEnergy: Bool = true, showsPlayedTime: Bool = false,
         emptyTitle: String = "No Songs", emptyDetail: String = "", @ViewBuilder accessory: @escaping ([SongTableRow]) -> Accessory) {
        self.viewModel = viewModel
        self.source = source
        self._searchText = searchText
        self.prompt = prompt
        self.showsWaveform = showsWaveform
        self.showsEnergy = showsEnergy
        self.showsPlayedTime = showsPlayedTime
        self.emptyTitle = emptyTitle
        self.emptyDetail = emptyDetail
        self.accessory = accessory
        self._sort = State(initialValue: defaultSort)
    }

    private var inputs: CrateSongListModel.Inputs {
        .init(source: source, text: searchText, filters: filters, sort: sort)
    }

    private var isFiltered: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty || !filters.isEmpty }

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                CrateSearchBar(viewModel: viewModel, text: $searchText, filters: $filters, sort: $sort,
                               prompt: prompt, resultCount: model.rows.count)
                accessory(model.rows)
            }
            SongTableView(viewModel: viewModel, rows: model.rows, sort: $sort, showsWaveform: showsWaveform,
                          showsEnergy: showsEnergy, showsPlayedTime: showsPlayedTime,
                          emptyTitle: isFiltered ? "No Matches" : emptyTitle,
                          emptyDetail: isFiltered ? "Try other words, or remove a filter." : emptyDetail,
                          scrollResetKey: "\(searchText)|\(filters.hashValue)|\(source.hashValue)")
        }
        .onAppear {
            model.attach(viewModel)
            model.setInputs(inputs, debounced: false)
        }
        .onChange(of: searchText) { model.setInputs(inputs, debounced: true) }
        .onChange(of: filters) { model.setInputs(inputs, debounced: false) }
        .onChange(of: sort) { model.setInputs(inputs, debounced: false) }
        .onChange(of: source) { model.setInputs(inputs, debounced: false) }
    }
}

extension CrateSongList where Accessory == EmptyView {
    init(viewModel: StudioViewModel, source: CrateSource, searchText: Binding<String>, defaultSort: TrackSort = TrackSort(),
         prompt: String = "Search everything", showsWaveform: Bool = true, showsEnergy: Bool = true, showsPlayedTime: Bool = false,
         emptyTitle: String = "No Songs", emptyDetail: String = "") {
        self.init(viewModel: viewModel, source: source, searchText: searchText, defaultSort: defaultSort, prompt: prompt,
                  showsWaveform: showsWaveform, showsEnergy: showsEnergy, showsPlayedTime: showsPlayedTime,
                  emptyTitle: emptyTitle, emptyDetail: emptyDetail, accessory: { _ in EmptyView() })
    }
}
