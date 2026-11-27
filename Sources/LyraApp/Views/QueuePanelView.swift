import SwiftUI
import Combine
import AVFoundation
import LyraCore
import LyraDSP

// MARK: - Queue intake

/// Adds tracks to the queue from the library (local files) and from the YouTube Music bridge.
/// Skips tracks that are already waiting in the queue and keeps the status line informative.
@MainActor
enum QueueIntake {
    /// Upper bound on the whole queue, so a runaway import can't grow it without limit.
    static let maxQueueSize = 2000

    /// Appends items that are not already upcoming. `source` is an optional playlist / album name.
    static func add(_ items: [QueueItem], from source: String = "", to viewModel: StudioViewModel) {
        guard !items.isEmpty else {
            viewModel.statusMessage = "No playable tracks found on this page. Open a playlist or album first."
            return
        }
        let queue = viewModel.queue
        var waiting = Set(queue.upcoming.map(\.trackID))
        var fresh: [QueueItem] = []
        for item in items where waiting.insert(item.trackID).inserted { fresh.append(item) }
        let room = max(0, maxQueueSize - queue.items.count)
        let accepted = Array(fresh.prefix(room))
        queue.append(accepted)

        let skipped = items.count - accepted.count
        var message = accepted.isEmpty
            ? "Already in the queue"
            : "Queued \(accepted.count) track\(accepted.count == 1 ? "" : "s")"
        if !source.isEmpty, !accepted.isEmpty { message += " from \(source)" }
        if skipped > 0, !accepted.isEmpty { message += " (\(skipped) skipped: already queued or queue full)" }
        viewModel.statusMessage = message
    }

    /// Reads title / artist / duration from the files (falling back to the file name) and queues them in order.
    static func addLocal(_ urls: [URL], to viewModel: StudioViewModel) {
        guard !urls.isEmpty else { return }
        if urls.count > 8 { viewModel.statusMessage = "Reading \(urls.count) files…" }
        Task { @MainActor in
            var items: [QueueItem] = []
            for url in urls {
                items.append(await localItem(for: url))
            }
            add(items, to: viewModel)
        }
    }

    static func localItem(for url: URL) async -> QueueItem {
        let fallback = filenameParts(url)
        var title = fallback.title
        var artist = fallback.artist
        var seconds: Double?

        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) {
            let value = duration.seconds
            if value.isFinite, value > 0 { seconds = value }
        }
        if let metadata = try? await asset.load(.commonMetadata) {
            if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle).first,
               let value = try? await item.load(.stringValue), !value.isEmpty {
                title = value
            }
            if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtist).first,
               let value = try? await item.load(.stringValue), !value.isEmpty {
                artist = value
            }
        }
        return QueueItem(source: .local(path: url.path), title: title, artist: artist, durationSeconds: seconds)
    }

    /// "Artist - Title.mp3" → (artist, title); anything else → ("", file name).
    static func filenameParts(_ url: URL) -> (artist: String, title: String) {
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2, let first = parts.first, !first.trimmingCharacters(in: .whitespaces).isEmpty {
            let rest = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (first.trimmingCharacters(in: .whitespaces), rest) }
        }
        return ("", name)
    }
}

// MARK: - Queue panel

/// The set list: reorderable rows with key / BPM badges, deck LEDs for what is playing now,
/// and Smart Order with an energy-arc selector. Hardware styling, no glass.
@MainActor
struct QueuePanelView: View {
    let viewModel: StudioViewModel
    @ObservedObject private var queue: QueueModel
    /// Track IDs currently loaded on each deck (passed in so this view re-renders only when they change).
    let nowPlayingA: String?
    let nowPlayingB: String?

    @State private var arc: EnergyArc
    @State private var selection = Set<UUID>()
    @State private var isOrdering = false
    @State private var showClearConfirm = false
    @State private var analysisCache: [UUID: TrackAnalysis] = [:]
    /// Mirror of `settings.autopilot.continueWhenQueueEnds` ("Keep playing when the queue ends").
    @State private var keepPlaying: Bool

    init(viewModel: StudioViewModel, nowPlayingA: String?, nowPlayingB: String?) {
        self.viewModel = viewModel
        self._queue = ObservedObject(wrappedValue: viewModel.queue)
        self.nowPlayingA = nowPlayingA
        self.nowPlayingB = nowPlayingB
        self._arc = State(initialValue: viewModel.autopilot.settings.arc)
        self._keepPlaying = State(initialValue: viewModel.autopilot.settings.continueWhenQueueEnds)
    }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    var body: some View {
        VStack(spacing: 10) {
            toolbar

            if queue.items.isEmpty {
                ContentUnavailableView(
                    "Queue Is Empty",
                    systemImage: "list.number",
                    description: Text("Add local tracks from Local Files, or open a playlist in a streaming tab and press Queue Playlist.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(queue.items) { item in
                        QueueRow(
                            item: item,
                            position: position(of: item),
                            isPlayed: queue.isPlayed(item.id),
                            isAutoAdded: queue.isAutoAdded(item.id),
                            playingDeck: playingDeck(for: item),
                            badges: badges(for: item),
                            theme: theme,
                            onPinToggle: { queue.setPinned(item.id, !item.pinned) },
                            onRemove: { queue.remove(ids: [item.id]); selection.remove(item.id) },
                            onLoad: { deck in load(item, on: deck) },
                            onPlayNext: { playNext(item) }
                        )
                        .listRowBackground(Color.white.opacity(0.03))
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
                        .tag(item.id)
                    }
                    .onMove { source, destination in
                        queue.move(fromOffsets: source, toOffset: destination)
                    }
                }
                .scrollContentBackground(.hidden)
                .onDeleteCommand {
                    queue.remove(ids: selection)
                    selection = []
                }
            }

            footer
        }
        .onReceive(viewModel.$settings.map(\.autopilot.continueWhenQueueEnds).removeDuplicates()) { keepPlaying = $0 }
        .task(id: queue.items.map(\.id)) { refreshAnalysis() }
        .task {
            // Analysis can land after a row appears (autopilot prep, live beat tracking): keep badges fresh.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                refreshAnalysis()
            }
        }
        .confirmationDialog("Clear the whole queue?", isPresented: $showClearConfirm) {
            Button("Clear Queue", role: .destructive) {
                queue.clear()
                selection = []
            }
        } message: {
            Text("\(queue.items.count) tracks will be removed. This can't be undone.")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Label("Set List", systemImage: "list.number")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .hardwarePill(tint: nil, interactive: false)

            Button {
                runSmartOrder()
            } label: {
                HStack(spacing: 6) {
                    if isOrdering {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "wand.and.stars")
                    }
                    Text(isOrdering ? "Ordering…" : "Smart Order")
                }
                .font(.system(size: 12, weight: .semibold))
                .ledLegend(StudioPalette.ledBlue, isOn: isOrdering, offColor: Color.white.opacity(0.88))
                .padding(.horizontal, 14)
                .offset(y: -1.5)
                .frame(height: 32)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: isOrdering, cornerRadius: 9)
            .disabled(isOrdering || queue.upcoming.count < 2)
            .help("Reorder the unplayed tracks by tempo, key and energy. Pinned tracks keep their place.")

            HardwareSegmented(
                selection: arcBinding,
                options: [
                    (value: EnergyArc.steady, label: "Steady"),
                    (value: EnergyArc.build, label: "Build"),
                    (value: EnergyArc.peakThenCool, label: "Peak → Cool")
                ],
                ledColor: StudioPalette.ledAmber,
                height: 26
            )
            .frame(maxWidth: 330)
            .help("Energy arc Smart Order aims for")

            Spacer(minLength: 6)

            if queue.playedIDs.count > 0 {
                Button {
                    queue.removePlayed()
                } label: {
                    Label("Remove Played", systemImage: "checkmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
            }

            Button {
                if queue.items.count > 1 { showClearConfirm = true } else { queue.clear() }
            } label: {
                Label("Clear", systemImage: "trash")
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
            }
            .buttonStyle(.plain)
            .hardwarePill(tint: nil, interactive: true)
            .disabled(queue.items.isEmpty)
        }
    }

    private var arcBinding: Binding<EnergyArc> {
        Binding(
            get: { arc },
            set: { newValue in
                arc = newValue
                viewModel.autopilot.settings.arc = newValue
            }
        )
    }

    private var footer: some View {
        let upcoming = queue.upcoming
        let totalSeconds = upcoming.compactMap(\.durationSeconds).reduce(0, +)
        let unknown = upcoming.filter { $0.durationSeconds == nil }.count
        return HStack(spacing: 14) {
            HStack(spacing: 6) {
                HardwareLED(color: StudioPalette.ledGreen, isOn: !upcoming.isEmpty, width: 12, height: 3)
                Text("\(upcoming.count) up next")
            }
            Text("\(queue.playedIDs.count) played")
            if totalSeconds > 0 {
                Text("\(QueueRow.formatDuration(totalSeconds))\(unknown > 0 ? "+" : "") remaining")
            }
            Spacer()
            Text("Drag to reorder · Delete removes · pin to hold a slot")
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .layoutPriority(-1)
            keepPlayingToggle
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    /// "Keep playing when the queue ends": Autopilot tops the queue up from history and the library.
    private var keepPlayingToggle: some View {
        Button {
            let value = !keepPlaying
            keepPlaying = value
            viewModel.updateAutopilotSettings { $0.continueWhenQueueEnds = value }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "infinity")
                Text("Keep playing")
            }
            .font(.system(size: 11.5, weight: .semibold))
            .ledLegend(StudioPalette.ledGreen, isOn: keepPlaying, offColor: Color.white.opacity(0.88))
            .padding(.horizontal, 12)
            .offset(y: -1)
            .frame(height: 28)
            .fixedSize()
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: keepPlaying, cornerRadius: 9)
        .help("Keep playing when the queue ends: Autopilot adds tracks from your history and library so the music never stops")
        .accessibilityLabel("Keep playing when the queue ends")
        .accessibilityValue(keepPlaying ? "On" : "Off")
    }

    // MARK: Row data

    /// 1-based position among upcoming items (nil for played items).
    private func position(of item: QueueItem) -> Int? {
        guard !queue.isPlayed(item.id) else { return nil }
        var n = 0
        for candidate in queue.items where !queue.isPlayed(candidate.id) {
            n += 1
            if candidate.id == item.id { return n }
        }
        return nil
    }

    private func playingDeck(for item: QueueItem) -> DeckID? {
        if let a = nowPlayingA, a == item.trackID { return .a }
        if let b = nowPlayingB, b == item.trackID { return .b }
        return nil
    }

    private func badges(for item: QueueItem) -> QueueRow.Badges {
        guard let analysis = analysisCache[item.id] else { return QueueRow.Badges() }
        return QueueRow.Badges(
            key: analysis.key.map { $0.camelot },
            bpm: analysis.grid.map { $0.bpm }
        )
    }

    private func refreshAnalysis() {
        var next = analysisCache
        var changed = false
        let ids = Set(queue.items.map(\.id))
        for id in next.keys where !ids.contains(id) {
            next.removeValue(forKey: id)
            changed = true
        }
        for item in queue.items {
            guard let found = viewModel.analysisService.cachedAnalysis(for: item) else { continue }
            if next[item.id] != found {
                next[item.id] = found
                changed = true
            }
        }
        if changed { analysisCache = next }
    }

    // MARK: Actions

    private func runSmartOrder() {
        guard !isOrdering else { return }
        isOrdering = true
        let chosenArc = arc
        Task { @MainActor in
            await queue.smartOrder(using: viewModel.analysisService, arc: chosenArc)
            refreshAnalysis()
            isOrdering = false
            viewModel.statusMessage = "Smart Order applied (\(Self.arcName(chosenArc)))"
        }
    }

    static func arcName(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "steady"
        case .build: return "build"
        case .peakThenCool: return "peak then cool"
        }
    }

    private func load(_ item: QueueItem, on deck: DeckID) {
        switch item.source {
        case .local(let path):
            viewModel.loadLocalFile(deck: deck, url: URL(fileURLWithPath: path), autoPlay: nil)
        case .youtube(let videoID):
            viewModel.loadYouTubeTrack(
                deck: deck, videoID: videoID, title: item.title, artist: item.artist,
                artworkURL: item.artworkURL, autoPlay: nil
            )
        case .stream(let service, let trackID):
            viewModel.loadStreamTrack(deck: deck, service: service, trackID: trackID, title: item.title,
                                      artist: item.artist, artworkURL: item.artworkURL, autoPlay: nil)
        }
    }

    /// Moves the item to the front of the upcoming run (after the track that is playing now, if it is still queued first).
    private func playNext(_ item: QueueItem) {
        let upcoming = queue.upcoming
        guard let first = upcoming.first, first.id != item.id,
              let from = queue.items.firstIndex(where: { $0.id == item.id }),
              let firstIndex = queue.items.firstIndex(where: { $0.id == first.id }) else { return }
        let target = playingDeck(for: first) != nil ? firstIndex + 1 : firstIndex
        if from + 1 == target { return }
        queue.move(fromOffsets: IndexSet(integer: from), toOffset: target)
    }
}

// MARK: - Row

private struct QueueRow: View {
    struct Badges: Equatable {
        var key: String?
        var bpm: Double?
    }

    let item: QueueItem
    let position: Int?
    let isPlayed: Bool
    /// Added by the never-dry queue rather than by the user (shows an "Auto" tag).
    let isAutoAdded: Bool
    let playingDeck: DeckID?
    let badges: Badges
    let theme: StudioColorTheme
    let onPinToggle: () -> Void
    let onRemove: () -> Void
    let onLoad: (DeckID) -> Void
    let onPlayNext: () -> Void

    private var accent: Color? { playingDeck.map { theme.accent(for: $0) } }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 12)

            Text(position.map { String($0) } ?? "✓")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)

            artwork

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title.isEmpty ? "Unknown Track" : item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if isAutoAdded {
                        Text("Auto")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .frame(height: 14)
                            .hardwarePill(tint: nil, interactive: false)
                            .fixedSize()
                            .help("Added automatically by Keep playing")
                    }
                }
                HStack(spacing: 4) {
                    if let service = item.source.service {
                        // Streaming rows carry their service's symbol (and name when the artist is unknown).
                        Image(systemName: service.symbolName)
                            .font(.system(size: 9.5, weight: .semibold))
                            .help(service.displayName)
                    }
                    Text(item.artist.isEmpty ? (item.source.service?.displayName ?? "Local file") : item.artist)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if let deck = playingDeck {
                HStack(spacing: 6) {
                    HardwareLED(color: theme.accent(for: deck), isOn: true, width: 14, height: 3)
                    Text("DECK \(deck.rawValue)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .ledLegend(theme.accent(for: deck), isOn: true)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .hardwarePill(tint: nil, interactive: false)
            }

            if let key = badges.key { badge(key) }
            if let bpm = badges.bpm { badge(String(format: "%.0f BPM", bpm)) }

            Text(item.durationSeconds.map(Self.formatDuration) ?? "–:––")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)

            Button(action: onPinToggle) {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .semibold))
                    .ledLegend(StudioPalette.ledAmber, isOn: item.pinned, offColor: Color.white.opacity(0.7))
                    .offset(y: -1)
                    .frame(width: 28, height: 22)
            }
            .buttonStyle(Hardware3DButtonStyle())
            .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: item.pinned, cornerRadius: 7)
            .help(item.pinned ? "Unpin: Smart Order may move this track" : "Pin: Smart Order keeps this track in its slot")

            Menu {
                Button("Load on Deck A") { onLoad(.a) }
                Button("Load on Deck B") { onLoad(.b) }
                if !isPlayed { Button("Play Next", action: onPlayNext) }
                Divider()
                Button("Remove", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .hardwarePill(tint: nil, interactive: true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
        .padding(.vertical, 3)
        .opacity(isPlayed ? 0.45 : 1)
        .background {
            if let accent {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(accent.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(accent.opacity(0.45), lineWidth: 1)
                    )
                    .padding(.horizontal, -4)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Load on Deck A") { onLoad(.a) }
            Button("Load on Deck B") { onLoad(.b) }
            if !isPlayed { Button("Play Next", action: onPlayNext) }
            Button(item.pinned ? "Unpin" : "Pin", action: onPinToggle)
            Divider()
            Button("Remove from Queue", role: .destructive, action: onRemove)
        }
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(HardwareSurface.recess)
            if let urlString = item.artworkURL, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                    default: placeholder
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                placeholder
            }
        }
        .frame(width: 34, height: 34)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        )
    }

    private var placeholder: some View {
        Image(systemName: item.source.isLocal ? "waveform" : "music.note")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.horizontal, 8)
            .frame(height: 20)
            .hardwarePill(tint: nil, interactive: false)
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
