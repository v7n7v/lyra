import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The Up next column (crate plan §3 "Up next (right), always visible"): the AI DJ
// card (its light, the countdown, the planned transition), the queue rows with BPM, key and fit light and a pin, a
// drop zone, and "When it ends: keep going · <genre>" at the bottom. It replaces the old Queue tab (QueuePanelView
// stays for the Lite console): Smart Order, the energy arc, Remove Played, Clear, reordering, pinning and the per-row
// actions are all here.
// FROZEN: `UpNextColumn(viewModel:)`.

extension StudioViewModel {
    /// The AI DJ card's content from what the key shows and the Autopilot's phase and plan (read, not observed: the
    /// views redraw from the key status, which publishes at most twice a second).
    func crateAICard(next: String?) -> AIDJCardModel {
        AIDJCardModel.make(status: aiDJMerge.keyStatus, phase: autopilot.phase, planSummary: autopilot.planSummary,
                           nextTitle: next ?? autopilot.nextItem?.title)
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
    /// Not observed here: the AI DJ card and the When it ends row observe it themselves, so the key status
    /// (about twice a second) does not rebuild up to 200 queue rows.
    private let aiDJ: AIDJMergeState
    @ObservedObject private var shell: CrateShellModel

    @State private var fitTick = 0
    /// Bumped when the settings or the colour theme change (the column does not observe the whole view model).
    @State private var settingsTick = 0
    @State private var selection = Set<UUID>()
    @State private var isOrdering = false
    @State private var showClearConfirm = false
    @State private var dropTargeted = false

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
            AIDJCard(viewModel: viewModel, aiDJ: aiDJ, nextTitle: rows.first?.title)
            queueList(rows)
            dropZone
            WhenItEndsRow(viewModel: viewModel, aiDJ: aiDJ)
        }
        .padding(.leading, 14)
        .tutorialAnchor(.crateUpNext)
        .onReceive(viewModel.crateFitInputs) { _ in fitTick &+= 1 }
        .onReceive(viewModel.crateSettingsChanges) { _ in settingsTick &+= 1 }
        .onReceive(viewModel.crateThemeChanges) { _ in settingsTick &+= 1 }
        .confirmationDialog("Clear the whole queue?", isPresented: $showClearConfirm) {
            Button("Clear Queue", role: .destructive) {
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
            CrateStyle.caption("Up next")
            Spacer(minLength: 6)
            Text(UpNextBuilder.summary(upcoming: queue.upcoming))
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(CrateStyle.tertiaryText)
                .lineLimit(1)
                .monospacedDigit()
            HStack(spacing: 0) {
                FlatIconButton(symbol: "wand.and.stars", help: "Smart Order: reorder the waiting songs by tempo, key and energy. Pinned songs keep their place.",
                               isOn: isOrdering) { runSmartOrder() }
                    .disabled(isOrdering || queue.upcoming.count < 2)
                moreMenu
                FlatIconButton(symbol: "sidebar.right", help: "Fold Up next into a rail") {
                    withoutCrateAnimation { shell.upNextFolded = true }
                }
            }
            .tutorialAnchor(.smartOrder)
        }
        .frame(height: 26)
    }

    private var moreMenu: some View {
        Menu {
            Button("Smart Order") { runSmartOrder() }
                .disabled(isOrdering || queue.upcoming.count < 2)
            Picker("Energy Arc", selection: Binding(
                get: { viewModel.autopilot.settings.arc },
                set: { arc in viewModel.updateAutopilotSettings { $0.arc = arc } })) {
                Text("Steady").tag(EnergyArc.steady)
                Text("Build").tag(EnergyArc.build)
                Text("Peak → Cool").tag(EnergyArc.peakThenCool)
            }
            Divider()
            if !queue.playedIDs.isEmpty {
                Button("Remove \(queue.playedIDs.count) Played") { queue.removePlayed() }
            }
            Button("Clear Queue…", role: .destructive) {
                if queue.items.count > 1 { showClearConfirm = true } else { queue.clear() }
            }
            .disabled(queue.items.isEmpty)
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
        .help("Energy arc, remove played songs, clear the queue")
        .accessibilityLabel("Queue actions")
    }

    // MARK: Rows

    @ViewBuilder
    private func queueList(_ rows: [UpNextRow]) -> some View {
        if rows.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "list.number")
                    .font(.system(size: 18))
                    .foregroundStyle(CrateStyle.tertiaryText)
                Text("Nothing queued")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CrateStyle.secondaryText)
                Text("Drag songs here, press Return on a row, or use + on a song.")
                    .font(.system(size: 11))
                    .foregroundStyle(CrateStyle.tertiaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 12)
            .tutorialAnchor(.queueList)
            .onDrop(of: CrateDragItem.types, isTargeted: nil) { providers in dropAtEnd(providers) }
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

    private var dropZone: some View {
        Text(dropTargeted ? "Release to queue it" : "Drop songs here to queue them")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(dropTargeted ? CrateStyle.secondaryText : CrateStyle.tertiaryText)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(dropTargeted ? Color.white.opacity(0.07) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(dropTargeted ? 0.30 : 0.14), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .onDrop(of: CrateDragItem.types, isTargeted: $dropTargeted) { providers in dropAtEnd(providers) }
            .accessibilityLabel("Drop songs here to queue them")
    }

    // MARK: Actions

    private func dropAtEnd(_ providers: [NSItemProvider]) -> Bool {
        CrateDragItem.read(providers) { drag in viewModel.queueCrateTrack(drag, at: nil) }
    }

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
        let chosenArc = viewModel.autopilot.settings.arc
        Task { @MainActor in
            await queue.smartOrder(using: viewModel.analysisService, arc: chosenArc)
            isOrdering = false
            viewModel.statusMessage = "Smart Order applied (\(QueuePanelView.arcName(chosenArc)))"
            viewModel.reportTutorial(.smartOrdered)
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

// MARK: - AI DJ card

/// The AI DJ's light, the countdown and the planned transition ("AI DJ · mix in 1:25" over "Echo out into Blue Nile
/// Tizita"), with Skip while it runs and "Turn on" while it does not.
@MainActor
private struct AIDJCard: View {
    let viewModel: StudioViewModel
    @ObservedObject var aiDJ: AIDJMergeState
    let nextTitle: String?

    var body: some View {
        let card = viewModel.crateAICard(next: nextTitle)
        HStack(alignment: .top, spacing: 8) {
            CrateAILight(light: card.light)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.headline)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CrateStyle.primaryText)
                    .lineLimit(1)
                    .monospacedDigit()
                Text(card.detail)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(CrateStyle.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if card.isOn {
                FlatTextButton(title: "Skip", symbol: "forward.end.fill", help: "Mix into the next song at the next phrase") {
                    viewModel.skipAIDJ()
                }
            } else {
                FlatTextButton(title: "Turn on", help: "Turn the AI DJ on: it mixes the queue for you") {
                    viewModel.setAIDJ(on: true)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CrateStyle.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(CrateStyle.cardStroke, lineWidth: 0.75))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - When it ends

/// "When it ends: keep going · Ethiopian". One click flips it between keeping going and stopping (the setup panel
/// holds the same choice).
@MainActor
private struct WhenItEndsRow: View {
    let viewModel: StudioViewModel
    /// The genre the continuation heard last (published by the AI DJ store).
    @ObservedObject var aiDJ: AIDJMergeState
    @State private var settingsTick = 0
    @State private var hovering = false

    var body: some View {
        let _ = settingsTick
        let behavior = viewModel.aiDJSetup.whenQueueEnds
        Button {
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
        .help(WhenItEndsLine.help(behavior))
        .accessibilityLabel("When the queue ends")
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
                    CrateFitLight(light: row.fitLight)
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
                CrateTagLabel(text: "ON \(deck.rawValue)", tint: deckColor)
            } else if row.isPinned {
                CrateTagLabel(text: "PINNED")
            } else if row.isAutoAdded {
                CrateTagLabel(text: "AI")
                    .help("Added by the AI DJ")
            }

            if hovering || row.isPinned {
                FlatIconButton(symbol: row.isPinned ? "pin.fill" : "pin",
                               help: row.isPinned ? "Unpin: Smart Order may move this song" : "Pin: Smart Order keeps this song in its slot",
                               isOn: row.isPinned, action: onPin)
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
            Button("Load on Deck A") { onLoad(.a) }
            Button("Load on Deck B") { onLoad(.b) }
            Button("Play Next", action: onPlayNext)
            Button(row.isPinned ? "Unpin" : "Pin", action: onPin)
            Divider()
            Button("Remove from Queue", role: .destructive, action: onRemove)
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

/// Up next folded into a thin rail (narrow windows, or by choice): the count, the AI DJ's light, and a way back.
@MainActor
struct UpNextRail: View {
    let viewModel: StudioViewModel
    @ObservedObject private var queue: QueueModel
    @ObservedObject private var aiDJ: AIDJMergeState
    @ObservedObject private var shell: CrateShellModel
    /// The window is too narrow for the column: the way back is not offered.
    let isForced: Bool

    init(viewModel: StudioViewModel, isForced: Bool) {
        self.viewModel = viewModel
        self.queue = viewModel.queue
        self.aiDJ = viewModel.aiDJMerge
        self.shell = viewModel.crateShell
        self.isForced = isForced
    }

    var body: some View {
        let card = viewModel.crateAICard(next: nil)
        VStack(spacing: 10) {
            if !isForced {
                FlatIconButton(symbol: "sidebar.right", help: "Open Up next") {
                    withoutCrateAnimation { shell.upNextFolded = false }
                }
            }
            Text("\(queue.upcoming.count)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CrateStyle.primaryText)
                .monospacedDigit()
            Text("UP NEXT")
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(CrateStyle.tertiaryText)
                .fixedSize()
                .rotationEffect(.degrees(-90))
                .frame(width: 14, height: 62)
            CrateAILight(light: card.light)
                .help(card.countdown.map { "AI DJ · \($0)" } ?? "AI DJ")
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
        .frame(width: CGFloat(CrateBrowseRules.upNextRailWidth))
        .tutorialAnchor(.crateUpNext)
        .tutorialAnchor(.queueList)
        .onDrop(of: CrateDragItem.types, isTargeted: nil) { providers in
            CrateDragItem.read(providers) { drag in viewModel.queueCrateTrack(drag, at: nil) }
        }
    }
}
