import SwiftUI
import AppKit
import AVFoundation
import LyraCore
import LyraDSP

/// The Lite console (M2): "put on music and let Lyra DJ".
///
/// Same engine, the same AI DJ and the same ambient backdrop and hardware theme as `MainConsoleView`; only what is on
/// screen changes. Collapsed: two simple deck cards around the AI DJ panel, the crossfader, an Up next strip and the
/// crate's one-line strip. Open (overhaul wave 3): the decks fold into one line and the crate (`LiteCrateBrowse`:
/// search, one source menu, the song list and Up next) fills the rest. Platters, EQ, filter, trim, FX, XY pad, moves,
/// hot cues, CUE, the headphone device, MIDI and the waveform stage are not shown.
///
/// Per-frame readouts (time left, progress) read `TelemetryStore` through small host views, so the
/// cards never re-render at 60 Hz.
@MainActor
public struct LiteConsoleView: View {
    @ObservedObject public var viewModel: StudioViewModel

    public init(viewModel: StudioViewModel) { self.viewModel = viewModel }

    private var theme: StudioColorTheme { viewModel.colorTheme }

    /// The console starts with the crate collapsed (the decks and the AI DJ are the instrument); applied once per launch.
    private static var appliedLaunchState = false

    /// The deck / AI DJ row never drops below this; above it, the row fills the window (no cap, no centring spacers).
    private static let rowMinHeight: CGFloat = 340
    private static let stripHeight: CGFloat = 92

    public var body: some View {
        GeometryReader { proxy in
            let layout = LiteCrateLayout.make(requested: viewModel.crateBrowseState)
            ZStack {
                AmbientBackdropHost(
                    telemetry: viewModel.telemetry,
                    crossfader: viewModel.masterParams.crossfader,
                    isPlayingA: viewModel.deckA.isPlaying,
                    isPlayingB: viewModel.deckB.isPlaying,
                    theme: theme
                )

                VStack(spacing: 10) {
                    LiteTopBar(viewModel: viewModel, isNarrow: proxy.size.width < 1480)
                        .layoutPriority(2)

                    // Every branch fills this region, so a change of height swaps views (opacity and a small scale on
                    // the render server) and never animates the song table's frame.
                    ZStack(alignment: .top) {
                        if layout.showsDecks {
                            collapsedRegion
                                .transaction(value: layout.showsDecks) { $0.animation = nil }
                                .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                        } else {
                            openRegion(layout)
                                .transaction(value: layout.showsDecks) { $0.animation = nil }
                                .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                        }
                    }
                    .animation(.easeInOut(duration: 0.22), value: layout.showsDecks)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transaction { $0.animation = nil }
                }
                .padding(.top, 26)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
        }
        .frame(minWidth: 1320, minHeight: 840)
        // ⌘K / ⌘F open the crate with the cursor in the search field, Esc collapses it (as in the Advanced console).
        .background(ConsoleShortcutButtons(viewModel: viewModel, blocksTransportInFull: false))
        .sheet(isPresented: $viewModel.showSettings) {
            StudioSettingsView(viewModel: viewModel)
        }
        .tutorialOverlay(viewModel: viewModel)
        .onAppear(perform: applyLaunchState)
        // A write to the old tab from outside (the menu's Show Queue, a lesson, adding a service) moves the crate.
        .onReceive(viewModel.crateTabChanges) { viewModel.crateShellFollowsLibraryTab($0) }
        // The menu's "Hide Library" only writes `isLibraryExpanded`: in Full that has to collapse the crate too.
        .onChange(of: viewModel.isLibraryExpanded) { _, expanded in
            if !expanded, viewModel.showFullLibrarySheet { withCrateRegionSwap { viewModel.collapseCrate() } }
        }
        // The "YouTube Music Sign-In Studio" menu command opens the full crate on the site it names.
        .onChange(of: viewModel.showFullLibrarySheet) { _, isFull in
            guard isFull else { return }
            let shell = viewModel.crateShell
            if shell.fullRequestedFromShell {
                shell.fullRequestedFromShell = false
            } else if let service = viewModel.selectedLibraryTab.streamingService, shell.source.streamingService == nil {
                shell.select(.streaming(service))
            }
        }
    }

    private func applyLaunchState() {
        guard !Self.appliedLaunchState else { return }
        Self.appliedLaunchState = true
        if viewModel.crateBrowseState == .browse { viewModel.crateBrowseState = .collapsed }
    }

    // MARK: Regions

    /// The two deck cards around the AI DJ panel, the Up next tiles (or the AI DJ's live strip) and the crate's strip.
    private var collapsedRegion: some View {
        // No spacers: the deck row starts right under the header (the same 10 pt rhythm as the Advanced console) and
        // takes every point the fixed strips leave, so Up next always sits directly on the crate strip. The cards
        // spend a taller row on bigger artwork and title (`LiteDeckCard`), the AI DJ panel on its status window.
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                LiteDeckCard(deck: .a, viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .tutorialAnchor(.liteDeck(.a))
                LiteCenterColumn(viewModel: viewModel)
                    .frame(width: 412)
                LiteDeckCard(deck: .b, viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .tutorialAnchor(.liteDeck(.b))
            }
            .frame(minHeight: Self.rowMinHeight, maxHeight: .infinity)

            LiteUpNextSlot(viewModel: viewModel)
                .frame(height: Self.stripHeight)
                .layoutPriority(1)
                .tutorialAnchor(.liteUpNext)

            CrateCollapsedStrip(viewModel: viewModel)
                .layoutPriority(2)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The folded decks (Browse) and the open crate. A set the AI DJ runs shows its slim live strip above the crate.
    private func openRegion(_ layout: LiteCrateLayout) -> some View {
        VStack(spacing: 10) {
            if layout.showsFoldedDecks {
                LiteFoldedDecks(viewModel: viewModel)
                    .frame(height: LiteFoldedDecks.height)
            }

            AIDJStripDock(session: viewModel.aiDJSession, isCrateExpanded: true) {
                LiteCrateBrowse(viewModel: viewModel, isFull: layout.state == .full)
            }
        }
    }
}

// MARK: - Shared clock formatting

private enum LiteClock {
    /// `m:ss` for a time in seconds; "--:--" when unknown.
    static func format(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Deck card

/// A simple deck: artwork, title and artist, a progress bar with time left, a BPM badge with
/// half/double-time keys, and play / pause.
@MainActor
private struct LiteDeckCard: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    private var state: DeckUIState { viewModel.deckState(deck) }
    private var accent: Color { viewModel.colorTheme.accent(for: deck) }

    private var isOnAir: Bool {
        let (gainA, gainB) = CrossfaderMath.gains(
            position: viewModel.masterParams.crossfader,
            curve: viewModel.masterParams.crossfaderCurve
        )
        let gain = deck == .a ? gainA : gainB
        return gain > 0.08 && state.params.channelFader > 0.05
    }

    private var isNextUp: Bool {
        if let preview = viewModel.autopilotReadoutPreview { return preview.nextDeck == deck }
        guard viewModel.autopilotIsEnabled,
              let nextID = viewModel.autopilotNextTrackID,
              let trackID = state.track?.id else { return false }
        return nextID == trackID && !isOnAir
    }

    private var statusCaption: String {
        if state.isPlaying { return "NOW PLAYING" }
        guard state.track != nil else { return "EMPTY" }
        return isNextUp ? "UP NEXT" : "CUED"
    }

    var body: some View {
        let hasTrack = state.track != nil && state.track?.title.isEmpty == false
        let title = hasTrack ? (state.track?.title ?? "Untitled Track") : "No Track Loaded"
        let artist: String = {
            if let status = viewModel.deckAdapterStatus[deck] { return status }
            guard let track = state.track else { return "Pick a song from the crate below" }
            return track.artist.isEmpty ? "Unknown Artist" : track.artist
        }()
        let adapterProblem = viewModel.deckAdapterStatus[deck] != nil

        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .opacity(state.isPlaying && isOnAir ? 1 : 0.7)
                Text(deck.displayName)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer(minLength: 6)
                if state.isPlaying && isOnAir {
                    HStack(spacing: 5) {
                        HardwareLED(color: StudioPalette.ledRed, isOn: true, width: 6, height: 6)
                            .frame(width: 6, height: 6)
                        Text("ON AIR")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .tracking(0.6)
                            .foregroundStyle(Color.white.opacity(0.9))
                    }
                }
                Text(statusCaption)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.0)
                    .foregroundStyle(state.isPlaying ? Color.white.opacity(0.92) : Color.white.opacity(0.5))
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .hardwarePill(tint: nil, interactive: false)
            }
            .frame(height: 24)

            // Artwork + title and artist take whatever height the row gives the card (layout-time only).
            GeometryReader { proxy in
                LiteNowPlaying(
                    track: state.track,
                    title: title,
                    artist: artist,
                    hasTrack: hasTrack,
                    adapterProblem: adapterProblem,
                    accent: accent,
                    size: proxy.size
                )
            }
            .padding(.top, 12)
            .padding(.bottom, 14)

            // Progress and time left (telemetry-driven, no card re-render)
            LiteProgressHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                fallbackTime: state.currentTime,
                fallbackDuration: state.duration,
                isPlaying: state.isPlaying,
                accent: accent,
                onSeek: { [weak viewModel] seconds in viewModel?.seek(deck, to: seconds) }
            )
            .frame(height: 28)
            .padding(.bottom, 14)

            // Play / pause and the BPM badge
            HStack(spacing: 10) {
                Button { viewModel.togglePlayPause(deck) } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .ledLegend(StudioPalette.ledGreen, isOn: state.isPlaying, offColor: Color.white.opacity(0.92))
                        .offset(y: -3)
                        .frame(width: 72, height: 50)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: state.isPlaying, cornerRadius: 13)
                .disabled(state.track == nil)
                .help(state.isPlaying ? "Pause" : "Play")
                .accessibilityLabel(state.isPlaying ? "Pause \(deck.displayName)" : "Play \(deck.displayName)")

                Spacer(minLength: 6)

                bpmBadge
            }
            .frame(height: 50)
        }
        .padding(18)
        .frame(maxHeight: .infinity)
        .hardwarePanel(tint: nil, cornerRadius: 26)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(accent.opacity(0.8), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        // A song dragged from the crate (or a file) onto the card loads on this deck.
        .onDrop(of: DeckDrop.types, isTargeted: $isDropTargeted) { providers in
            DeckDrop.handle(providers, on: deck, viewModel: viewModel)
        }
    }

    // MARK: BPM badge with half/double keys

    private var bpmBadge: some View {
        let multiplier = viewModel.tempoMultiplier(for: deck)
        let bpm = viewModel.effectiveBPM(deck)
        let hasTrack = state.track != nil
        return HStack(spacing: 6) {
            tempoKey("/2", .half, current: multiplier)
                .disabled(!hasTrack)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(bpm.map { $0 > 0 ? String(format: "%.1f", $0) : "—" } ?? "—")
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                Text("BPM")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .hardwarePill(tint: nil, interactive: false)
            .help("Tempo of this song. If it reads half or double, tap /2 or ×2. Lyra remembers it for this song.")

            tempoKey("×2", .double, current: multiplier)
                .disabled(!hasTrack)
        }
        .tutorialAnchor(.liteTempoFix(deck))
    }

    private func tempoKey(_ label: String, _ key: TempoFixKey, current: Double) -> some View {
        let lit = key.isLit(for: current)
        return Button {
            viewModel.setTempoMultiplier(deck, key.multiplier(afterPressingFrom: viewModel.tempoMultiplier(for: deck)))
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .black, design: .rounded))
                .ledLegend(StudioPalette.ledAmber, isOn: lit, offColor: Color.white.opacity(0.82))
                .offset(y: -2)
                .frame(width: 42, height: 40)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledAmber, isActive: lit, cornerRadius: 10)
        .help(key == .half ? "Tempo reads double: halve it" : "Tempo reads half: double it")
        .accessibilityLabel(key == .half ? "Halve tempo" : "Double tempo")
    }
}

// MARK: - Now playing (artwork, title, artist)

/// The middle of a deck card, laid out for the space it is given. A roomy card (every window from 1320×840 up)
/// stacks large square artwork over a centred title and artist; the art fills the height, capped by the card's
/// width (and 560 pt), and any remaining slack is split evenly above and below. A short card falls back to the original row:
/// artwork beside the text.
@MainActor
private struct LiteNowPlaying: View {
    let track: TrackMetadata?
    let title: String
    let artist: String
    let hasTrack: Bool
    let adapterProblem: Bool
    let accent: Color
    let size: CGSize

    /// Height kept for the title (two lines) and artist under the artwork, so the art never jumps with the title.
    private static let stackedTextHeight: CGFloat = 84
    private static let stackedGap: CGFloat = 14
    /// Below this the stacked art would be smaller than the side-by-side layout reads well.
    private static let stackedMinArt: CGFloat = 190
    /// Past this a cover only gets blurrier (most artwork is 600 px or less); a very large window centres it instead.
    private static let stackedMaxArt: CGFloat = 560

    private var stackedArt: CGFloat {
        min(Self.stackedMaxArt, size.width, size.height - Self.stackedTextHeight - Self.stackedGap).rounded(.down)
    }

    var body: some View {
        if stackedArt >= Self.stackedMinArt {
            stacked(art: stackedArt)
        } else {
            sideBySide(art: max(64, min(160, size.height, size.width * 0.4)).rounded(.down))
        }
    }

    private func stacked(art: CGFloat) -> some View {
        VStack(spacing: Self.stackedGap) {
            LiteArtworkView(track: track, size: art, accent: accent)

            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .tracking(-0.3)
                    .foregroundStyle(hasTrack ? Color.white : Color.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                artistText(size: 15, lines: 1)
                    .multilineTextAlignment(.center)
            }
            .frame(width: size.width, height: Self.stackedTextHeight, alignment: .top)
        }
        .frame(width: size.width, height: size.height)
    }

    private func sideBySide(art: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 16) {
            LiteArtworkView(track: track, size: art, accent: accent)

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .tracking(-0.3)
                    .foregroundStyle(hasTrack ? Color.white : Color.white.opacity(0.62))
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                artistText(size: 14, lines: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: size.width, height: size.height)
    }

    private func artistText(size: CGFloat, lines: Int) -> some View {
        Text(artist)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(adapterProblem ? StudioPalette.amber : Color.white.opacity(0.74))
            .lineLimit(lines)
            .truncationMode(.tail)
            .help(artist)
    }
}

// MARK: - Telemetry host

/// Progress bar with elapsed and time-left labels. Reads `TelemetryStore` directly (like the main
/// console's progress host), redrawing at 4 Hz only while the deck plays.
@MainActor
private struct LiteProgressHost: View {
    let telemetry: TelemetryStore
    let deck: DeckID
    let fallbackTime: Double
    let fallbackDuration: Double
    let isPlaying: Bool
    let accent: Color
    /// Click or drag on the bar to jump to a point in the song.
    var onSeek: ((Double) -> Void)? = nil

    var body: some View {
        if isPlaying {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in row }
        } else {
            row
        }
    }

    @ViewBuilder
    private var row: some View {
        let live = telemetry.playhead(for: deck)
        let current = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : fallbackTime
        let duration = live.duration > 0 ? live.duration : fallbackDuration
        let progress = duration > 0 ? min(1, max(0, current / duration)) : 0

        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(LinearGradient(colors: [Color.white.opacity(0.88), accent.opacity(0.9)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: duration > 0 ? max(6, geo.size.width * progress) : 0)
                }
            }
            .frame(height: 5)
            .deckSeekable(duration: onSeek == nil ? 0 : duration, accent: accent) { onSeek?($0) }

            HStack {
                Text(duration > 0 ? LiteClock.format(current) : "--:--")
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer()
                Text("LEFT")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.4))
                Text(duration > 0 ? "−" + LiteClock.format(max(0, duration - current)) : "--:--")
                    .foregroundStyle(Color.white.opacity(0.88))
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
    }
}

// MARK: - Artwork

/// Square artwork: embedded art for local files, the https artwork URL otherwise, a note placeholder
/// when there is none. Loads off the main thread; nothing is written to disk.
@MainActor
private struct LiteArtworkView: View {
    let track: TrackMetadata?
    let size: CGFloat
    let accent: Color

    @State private var localImage: NSImage?

    private var taskID: String { "\(track?.id ?? "")|\(track?.artworkURL ?? "")" }

    private var remoteURL: URL? {
        guard let url = DeckView.highResArtworkURL(from: track?.artworkURL), url.scheme == "https" else { return nil }
        return url
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Color.clear
            .frame(width: size, height: size)
            .overlay {
                if let localImage {
                    Image(nsImage: localImage).resizable().scaledToFill()
                } else if let remoteURL {
                    AsyncImage(url: remoteURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(shape)
            .background(Color.white.opacity(0.05), in: shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.4), Color.white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.75
                )
            }
            .shadow(color: .black.opacity(0.45), radius: 12, y: 5)
            .task(id: taskID) { await loadLocalArtwork() }
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.09), accent.opacity(0.10), Color.black.opacity(0.28)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: max(28, size * 0.24), weight: .light))
                .foregroundStyle(Color.white.opacity(0.48))
        }
    }

    private func loadLocalArtwork() async {
        localImage = nil
        guard let track, case .localFile(let path) = track.source else { return }
        let data: Data? = await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
            for item in metadata where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue) { return data }
            }
            return nil
        }.value
        if !Task.isCancelled, let data { localImage = NSImage(data: data) }
    }
}

// MARK: - Centre column: AI DJ panel + crossfader

@MainActor
private struct LiteCenterColumn: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: 10) {
            LiteAIDJPanel(viewModel: viewModel)
                .frame(maxHeight: .infinity)
            LiteCrossfaderCard(viewModel: viewModel)
                .tutorialAnchor(.liteCrossfader)
        }
    }
}

@MainActor
private struct LiteCrossfaderCard: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: 10) {
            Text("A")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledBlue)
                .frame(width: 14)

            TransitionVisualReader(model: viewModel.transitionVisual) { visual in
                HardwareLinearFader(
                    orientation: .horizontal,
                    value: visual?.crossfader ?? viewModel.masterParams.crossfader,
                    range: -1...1,
                    defaultValue: 0,
                    enableCenterDetent: true,
                    glideSeconds: visual == nil ? 0 : StudioViewModel.transitionVisualInterval
                ) { newPosition, isFinal in
                    viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.crossfader = newPosition }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)

            Text("B")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(StudioPalette.ledAmber)
                .frame(width: 14)
        }
        .padding(.horizontal, 18)
        .frame(height: 64)
        .hardwarePanel(tint: nil, cornerRadius: 22)
        .help("Crossfader (double-click centers)")
    }
}

// MARK: - Up next strip

/// The Up Next slot below the decks: the AI DJ Live Strip while a set is active (the same 92 pt), otherwise the
/// queue strip. It observes the session itself, so only this slot re-renders when the set changes.
@MainActor
private struct LiteUpNextSlot: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var session: AIDJSessionController

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self._session = ObservedObject(wrappedValue: viewModel.aiDJSession)
    }

    var body: some View {
        if session.isActive {
            AIDJLiveStrip(session: session, style: .stacked)
                .frame(maxWidth: .infinity)
                .frame(height: 92)
                .hardwarePanel(tint: nil, cornerRadius: 22)
        } else {
            LiteUpNextStrip(viewModel: viewModel)
        }
    }
}

/// The queue as a horizontal strip of tiles. Reorder, pinning and Smart Order stay in the crate's Up next ("Manage").
@MainActor
private struct LiteUpNextStrip: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var queue: QueueModel

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self._queue = ObservedObject(wrappedValue: viewModel.queue)
    }

    var body: some View {
        let upcoming = queue.upcoming
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("UP NEXT")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.85))
                Text(upcoming.isEmpty ? "Empty" : "\(upcoming.count) song\(upcoming.count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                Button {
                    withCrateRegionSwap { viewModel.selectCrateSource(.upNext) }
                } label: {
                    Text("Manage")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: nil, interactive: true)
                .help("Reorder, pin or clear the queue in the crate")
            }
            .frame(width: 84, alignment: .leading)

            if upcoming.isEmpty {
                emptyState
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(upcoming.prefix(40).enumerated()), id: \.element.id) { index, item in
                            LiteQueueTile(index: index + 1, item: item) {
                                queue.remove(ids: [item.id])
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: 92)
        .hardwarePanel(tint: nil, cornerRadius: 22)
    }

    private var emptyState: some View {
        let keepsGoing = viewModel.settings.autopilot.continueWhenQueueEnds
        return HStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.4))
            Text(keepsGoing
                 ? "Nothing queued. Add songs from the crate and press the AI DJ key; Lyra keeps playing when they run out."
                 : "Nothing queued. Add songs from the crate, then press the AI DJ key.")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(HardwareSurface.recess.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.vertical, 10)
    }
}

@MainActor
private struct LiteQueueTile: View {
    let index: Int
    let item: QueueItem
    let onRemove: () -> Void

    private var artworkURL: URL? {
        guard let raw = item.artworkURL, let url = URL(string: raw), url.scheme == "https" else { return nil }
        return url
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(spacing: 10) {
            Group {
                if let artworkURL {
                    AsyncImage(url: artworkURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            art
                        }
                    }
                } else {
                    art
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(alignment: .topLeading) {
                Text("\(index)")
                    .font(.system(size: 9, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Color.black.opacity(0.7), in: Capsule())
                    .padding(2)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(item.artist.isEmpty ? "Unknown Artist" : item.artist)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
                if let seconds = item.durationSeconds {
                    Text(LiteClock.format(seconds))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.4))
                }
            }
            .frame(width: 150, alignment: .leading)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove from the queue")
            .accessibilityLabel("Remove \(item.title) from the queue")
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(width: 262, height: 62)
        .background(Color.black.opacity(0.26), in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75) }
    }

    private var art: some View {
        ZStack {
            Color.white.opacity(0.07)
            Image(systemName: "music.note")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}
