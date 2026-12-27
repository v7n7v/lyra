import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Up next, beside the songs: what plays after this one, in order. Drag to reorder, pin a song to keep its place, drop
// songs anywhere on it. The AI DJ mixes this list; its own key and status are in the top bar.

extension StudioViewModel {
    /// Orders the waiting songs by tempo, key and energy. Pinned songs keep their places.
    func putUpNextInOrder() async {
        await queue.smartOrder(using: analysisService, arc: autopilot.settings.arc)
        statusMessage = "Up next is in a good order now"
        reportTutorial(.smartOrdered)
    }

    /// The genre "When it ends" names: the set's own genre when it picks songs for you, else what the continuation
    /// heard in the last songs.
    func crateWhenItEndsGenre() -> String? {
        let setup = aiDJSetup
        if setup.source == .pickForMe { return setup.request.genre.displayName }
        return aiDJMerge.lastGenreGuess.genre?.displayName
    }
}

// MARK: - Column

@MainActor
struct UpNextColumn: View {
    let viewModel: StudioViewModel
    @ObservedObject private var queue: QueueModel
    /// Not observed here: the last row observes it itself, so the AI DJ's status (about twice a second) does not rebuild
    /// up to 200 rows.
    private let aiDJ: AIDJMergeState
    @ObservedObject private var shell: CrateShellModel

    @State private var fitTick = 0
    /// Bumped when the settings or the colour theme change (the column does not observe the whole view model).
    @State private var settingsTick = 0
    @State private var selection = Set<UUID>()
    @State private var isOrdering = false
    @State private var showClearConfirm = false
    @State private var isDropTargeted = false

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.queue = viewModel.queue
        self.aiDJ = viewModel.aiDJMerge
        self.shell = viewModel.crateShell
    }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    private var rows: [UpNextRow] {
        UpNextBuilder.rows(items: queue.items, playedIDs: Set(queue.playedIDs), autoAddedIDs: queue.autoAddedIDs,
                           deckTrackIDs: viewModel.crateDeckTrackIDs(), reference: viewModel.mixFitReference(for: nil),
                           record: { viewModel.trackLibrary.index.record(id: $0) })
    }

    var body: some View {
        let _ = fitTick
        let _ = settingsTick
        let rows = rows
        VStack(alignment: .leading, spacing: 10) {
            header
            queueList(rows)
            WhenItEndsRow(viewModel: viewModel, aiDJ: aiDJ)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: CrateDragItem.types, isTargeted: $isDropTargeted) { providers in
            CrateDragItem.read(providers) { drag in viewModel.queueCrateTrack(drag, at: nil) }
        }
        .padding(.leading, 14)
        .tutorialAnchor(.crateUpNext)
        .onReceive(viewModel.crateFitInputs) { _ in fitTick &+= 1 }
        .onReceive(viewModel.crateSettingsChanges) { _ in settingsTick &+= 1 }
        .onReceive(viewModel.crateThemeChanges) { _ in settingsTick &+= 1 }
        .confirmationDialog("Clear all of Up next?", isPresented: $showClearConfirm) {
            Button("Clear Up Next", role: .destructive) {
                queue.clear()
                selection = []
            }
        } message: {
            Text("\(queue.items.count) songs will be removed. This can't be undone.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            Text("Up next")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CrateStyle.primaryText)
            Text(UpNextBuilder.summary(upcoming: queue.upcoming))
                .font(.system(size: 12))
                .foregroundStyle(CrateStyle.tertiaryText)
                .lineLimit(1)
                .monospacedDigit()
                .padding(.leading, 4)
            Spacer(minLength: 6)
            editMenu
            FlatTextButton(title: "Hide") { withoutCrateAnimation { shell.upNextFolded = true } }
                .hint(ConsoleHints.upNextHide)
        }
        .frame(height: 26)
    }

    private var editMenu: some View {
        Menu {
            Button("Put in a Good Order") { runSmartOrder() }
                .disabled(isOrdering || queue.upcoming.count < 2)
            Picker("Energy of That Order", selection: Binding(
                get: { viewModel.autopilot.settings.arc },
                set: { arc in viewModel.updateAutopilotSettings { $0.arc = arc } })) {
                ForEach(AIDJSetupPanelModel.arcs, id: \.self) { Text(ConsoleWords.energy($0)).tag($0) }
            }
            Divider()
            if !queue.playedIDs.isEmpty {
                Button("Remove \(queue.playedIDs.count) Played") { queue.removePlayed() }
            }
            Button("Clear Up Next…", role: .destructive) {
                if queue.items.count > 1 { showClearConfirm = true } else { queue.clear() }
            }
            .disabled(queue.items.isEmpty)
        } label: {
            FlatMenuLabel(title: "Edit")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .hint(ConsoleHints.upNextMenu)
        .accessibilityLabel("Edit Up next")
        .tutorialAnchor(.smartOrder)
    }

    // MARK: Rows

    @ViewBuilder
    private func queueList(_ rows: [UpNextRow]) -> some View {
        if rows.isEmpty {
            Text("Press + on a song, or drag songs here. The AI DJ plays them in this order.")
                .font(.system(size: 12.5))
                .foregroundStyle(CrateStyle.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .contentShape(Rectangle())
                .tutorialAnchor(.queueList)
        } else {
            List(selection: $selection) {
                ForEach(rows) { row in
                    UpNextRowView(
                        row: row, theme: theme,
                        onPin: { queue.setPinned(row.id, !row.isPinned) },
                        onRemove: { queue.remove(ids: [row.id]); selection.remove(row.id) },
                        onLoad: { deck in load(row, on: deck) },
                        onLoadIdle: { load(row, on: viewModel.crateLoadTarget()) },
                        onPlayNext: { playNext(row) })
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                        .tag(row.id)
                }
                .onMove { source, destination in move(rows: rows, from: source, to: destination) }
                .onInsert(of: CrateDragItem.types) { index, providers in insert(providers, atVisible: index) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 40)
            .onDeleteCommand {
                queue.remove(ids: selection)
                selection = []
            }
            .tutorialAnchor(.queueList)
        }
    }

    // MARK: Actions

    private func insert(_ providers: [NSItemProvider], atVisible index: Int) {
        let played = Set(queue.playedIDs)
        let target = UpNextBuilder.queueIndex(forVisibleIndex: index, items: queue.items, playedIDs: played)
        CrateDragItem.read(providers) { drag in viewModel.queueCrateTrack(drag, at: target) }
    }

    /// Reorders within the waiting songs; played songs keep their slots.
    private func move(rows: [UpNextRow], from source: IndexSet, to destination: Int) {
        let played = Set(queue.playedIDs)
        let waiting = queue.items.enumerated().filter { !played.contains($0.element.id) }.map(\.offset)
        guard !waiting.isEmpty else { return }
        let sources = IndexSet(source.compactMap { $0 < waiting.count ? waiting[$0] : nil })
        let target = destination < waiting.count ? waiting[destination] : (waiting.last ?? 0) + 1
        queue.move(fromOffsets: sources, toOffset: target)
    }

    private func runSmartOrder() {
        guard !isOrdering else { return }
        isOrdering = true
        Task { @MainActor in
            await viewModel.putUpNextInOrder()
            isOrdering = false
        }
    }

    private func load(_ row: UpNextRow, on deck: DeckID) {
        viewModel.loadCrateTrack(CrateTrackDrag(source: row.source, title: row.title, artist: row.artist,
                                                durationSeconds: row.durationSeconds, artworkURL: row.artworkURL), on: deck)
    }

    /// Moves the song to the front of the waiting run (after the one on a deck, when that one is still queued).
    private func playNext(_ row: UpNextRow) {
        guard let item = queue.item(withID: row.id) else { return }
        viewModel.playCrateTrackNext(CrateTrackDrag(source: item.source, title: item.title, artist: item.artist,
                                                    durationSeconds: item.durationSeconds, artworkURL: item.artworkURL))
    }
}

// MARK: - When it ends

/// "When it ends: keep going · Ethiopian", while the AI DJ is on. One click flips it between keeping going and stopping
/// (the AI DJ setup holds the same choice).
@MainActor
private struct WhenItEndsRow: View {
    let viewModel: StudioViewModel
    /// The genre the continuation heard last (published by the AI DJ store).
    @ObservedObject var aiDJ: AIDJMergeState
    @State private var settingsTick = 0
    @State private var hovering = false

    var body: some View {
        if aiDJ.keyStatus.isOn { row }
    }

    private var row: some View {
        let _ = settingsTick
        let behavior = viewModel.aiDJSetup.whenQueueEnds
        return Button {
            viewModel.updateAIDJSetup { $0.whenQueueEnds = WhenItEndsLine.toggled($0.whenQueueEnds) }
        } label: {
            HStack(spacing: 8) {
                Text(WhenItEndsLine.text(behavior, genre: viewModel.crateWhenItEndsGenre()))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(hovering ? CrateStyle.primaryText : CrateStyle.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Circle()
                    .fill(behavior == .keepGoing ? StudioPalette.ledGreen : Color.white.opacity(0.22))
                    .frame(width: 6, height: 6)
            }
            .padding(.horizontal, 2)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onReceive(viewModel.crateSettingsChanges) { _ in settingsTick &+= 1 }
        .hint(ConsoleHints.whenSongsRunOut(keepsGoing: behavior == .keepGoing))
        .accessibilityLabel("When Up next ends")
        .accessibilityValue(behavior == .keepGoing ? "Keep going" : "Stop")
        .tutorialAnchor(.crateWhenQueueEnds)
        .tutorialAnchor(.keepPlaying)
    }
}

// MARK: - Row

private struct UpNextRowView: View {
    let row: UpNextRow
    let theme: StudioColorTheme
    let onPin: () -> Void
    let onRemove: () -> Void
    let onLoad: (DeckID) -> Void
    let onLoadIdle: () -> Void
    let onPlayNext: () -> Void
    @State private var hovering = false

    private var deckColor: Color? { row.onDeck.map { theme.accent(for: $0) } }

    var body: some View {
        HStack(spacing: 8) {
            Text("\(row.position)")
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(CrateStyle.tertiaryText)
                .monospacedDigit()
                .frame(width: 14, alignment: .trailing)

            CrateArtwork(urlString: row.artworkURL, isLocal: row.source.isLocal, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CrateStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    if row.fitLight != .unknown { CrateFitLight(light: row.fitLight) }
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(CrateStyle.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 4)

            if let deck = row.onDeck {
                CrateTagLabel(text: "On Deck \(deck.rawValue)", tint: deckColor)
            } else if row.isPinned {
                CrateTagLabel(text: "Pinned")
            } else if row.isAutoAdded {
                CrateTagLabel(text: "AI DJ")
                    .hint(ConsoleHints.addedByAIDJ)
            }

            if hovering || row.isPinned {
                FlatIconButton(symbol: row.isPinned ? "pin.fill" : "pin", help: row.isPinned ? "Unpin" : "Pin",
                               isOn: row.isPinned, action: onPin)
                    .hint(ConsoleHints.pin(isPinned: row.isPinned))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? CrateStyle.rowSelected : CrateStyle.cardFill))
        .overlay(alignment: .leading) {
            // The deck's own colour as a flat edge: this song is on that deck.
            if let deckColor {
                Rectangle().fill(deckColor).frame(width: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onLoadIdle)
        .contextMenu {
            Button("Play on Deck A") { onLoad(.a) }
            Button("Play on Deck B") { onLoad(.b) }
            Button("Play Next", action: onPlayNext)
            Button(row.isPinned ? "Unpin" : "Pin", action: onPin)
            Divider()
            Button("Remove from Up Next", role: .destructive, action: onRemove)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.position). \(row.title)")
    }

    private var subtitle: String {
        let detail = row.detailText
        if !detail.isEmpty { return detail }
        if !row.artist.isEmpty { return row.artist }
        return row.source.service?.displayName ?? "Local file"
    }
}

// MARK: - Rail

/// Up next folded into a thin rail: how many songs wait. A click anywhere on it brings the list back; where there is no
/// room for it, in the bigger list.
@MainActor
struct UpNextRail: View {
    let viewModel: StudioViewModel
    @ObservedObject private var queue: QueueModel
    @ObservedObject private var shell: CrateShellModel
    /// There is no room for the column here.
    let isForced: Bool
    @State private var hovering = false

    init(viewModel: StudioViewModel, isForced: Bool) {
        self.viewModel = viewModel
        self.queue = viewModel.queue
        self.shell = viewModel.crateShell
        self.isForced = isForced
    }

    var body: some View {
        Button {
            withoutCrateAnimation { shell.upNextFolded = false }
            if isForced { viewModel.setListBig(true) }
        } label: {
            VStack(spacing: 10) {
                Image(systemName: "chevron.left.2")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CrateStyle.secondaryText)
                    .frame(height: 24)
                Text("\(queue.upcoming.count)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CrateStyle.primaryText)
                    .monospacedDigit()
                // Left out where a short window has no room for it (an open drawer).
                ViewThatFits(in: .vertical) {
                    Text("Up next")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(CrateStyle.secondaryText)
                        .fixedSize()
                        .rotationEffect(.degrees(-90))
                        .frame(width: 16, height: 56)
                    Color.clear.frame(width: 16, height: 0)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
            .frame(width: CGFloat(CrateBrowseRules.upNextRailWidth))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? CrateStyle.rowSelected : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .hint(ConsoleHints.upNextShow)
        .accessibilityLabel("Show Up next, \(queue.upcoming.count) songs")
        .tutorialAnchor(.crateUpNext)
        .tutorialAnchor(.queueList)
        .onDrop(of: CrateDragItem.types, isTargeted: nil) { providers in
            CrateDragItem.read(providers) { drag in viewModel.queueCrateTrack(drag, at: nil) }
        }
    }
}
