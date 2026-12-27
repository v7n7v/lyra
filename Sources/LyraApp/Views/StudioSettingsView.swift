import SwiftUI
import LyraCore
import LyraDSP

enum SettingsTab: Hashable {
    case general, aiDJ
}

extension StudioViewModel {
    /// Opens Settings on `tab`.
    func openSettings(_ tab: SettingsTab = .general) {
        settingsTab = tab
        showSettings = true
    }
}

/// Settings (⌘,). Only what has no better place: how the AI DJ picks and mixes is in its setup (the sliders on the AI DJ
/// key), and a deck's effects are picked on the deck.
@MainActor
struct StudioSettingsView: View {
    @ObservedObject var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab: SettingsTab

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        _tab = State(initialValue: viewModel.settingsTab)
    }

    private var settings: StudioSettings { viewModel.settings }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Text("Settings").font(.system(size: 18, weight: .semibold, design: .rounded))
                FlatTabGroup {
                    FlatTab(title: "General", isOn: tab == .general) { tab = .general }
                    FlatTab(title: "AI DJ", isOn: tab == .aiDJ) { tab = .aiDJ }
                }
                Spacer()
                FlatTextButton(title: "Done", prominent: true) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            switch tab {
            case .general: general
            case .aiDJ: AIDJSettingsView(viewModel: viewModel)
            }
        }
        .padding([.horizontal, .top], 18)
        // Tall enough that the next card shows under the fold: there is no scroll bar to say that there is more.
        .frame(width: 620, height: 700, alignment: .top)
        .background(HardwareSurface.panel)
        .sheetAllowsQuitting()
        .preferredColorScheme(.dark)
    }

    private var general: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                loading
                streaming
                WaveformSettingsSection(viewModel: viewModel)
                mixing
                credit
            }
            .padding(.bottom, 18)
        }
        .scrollIndicators(.never)
    }

    // MARK: Sections

    private var loading: some View {
        let choice = SongStartChoice(settings)
        return SettingsSection("Start a song when you load it") {
            SettingsChoice(options: SongStartChoice.allCases, selection: choice, name: \.title, caption: choice.caption) { choice in
                viewModel.updateSettings { choice.apply(to: &$0) }
            }
            HStack(spacing: 12) {
                Text("Start at")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 84, alignment: .leading)
                // Half seconds, without the slider's `step`: that would draw 120 tick marks.
                Slider(value: Binding(get: { settings.defaultStartOffsetSeconds },
                                      set: { seconds in viewModel.updateSettings { $0.defaultStartOffsetSeconds = (seconds * 2).rounded() / 2 } }),
                       in: 0...60)
                    .controlSize(.small)
                    .accessibilityLabel("Start songs this many seconds in")
                Text(settings.defaultStartOffsetSeconds == 0
                     ? "The beginning" : String(format: "%.1f seconds in", settings.defaultStartOffsetSeconds))
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .frame(width: 112, alignment: .trailing)
            }
        }
    }

    private var streaming: some View {
        SettingsSection("Streaming songs") {
            SettingsToggle(title: "Read songs ahead",
                           detail: "Before you need a song, Lyra plays it once by itself, silently and faster, so its whole waveform, beat and key are ready. This uses more data, and the song can show up an extra time in your listening history.",
                           isOn: Binding(get: { settings.scanUpcomingStreams },
                                         set: { on in viewModel.updateSettings { $0.scanUpcomingStreams = on } }))
        }
    }

    private var mixing: some View {
        let curve = viewModel.userCrossfaderCurve
        return SettingsSection("Mixing") {
            SettingsChoice(label: ConsoleWords.matchSpeed, options: [SyncMode.auto, .tempo, .tempoAndBeat], selection: settings.syncMode,
                           name: Self.syncName, caption: Self.syncCaption(settings.syncMode)) { viewModel.setSyncMode($0) }
            SettingsChoice(label: "Crossfader", options: CrossfaderCurve.allCases, selection: curve, name: \.rawValue,
                           caption: CrossfaderCurveEntry.caption(for: curve)) { viewModel.setUserCrossfaderCurve($0) }
        }
    }

    private static func syncName(_ mode: SyncMode) -> String {
        switch mode {
        case .auto: return "Automatic"
        case .tempo: return "Speed"
        case .tempoAndBeat: return "Speed and beat"
        }
    }

    private static func syncCaption(_ mode: SyncMode) -> String {
        switch mode {
        case .auto: return "Speed and beat for your own files, speed only for streaming songs."
        case .tempo: return "Plays the song at the other deck's speed."
        case .tempoAndBeat: return "Plays the song at the other deck's speed and puts the beats on top of each other."
        }
    }

    private var credit: some View {
        HStack(spacing: 6) {
            Text("Sample songs: Tricks & Traps, CC0 (opengameart.org)")
            if let url = URL(string: "https://opengameart.org/content/free-rhythm-game-music-pack-1") {
                Link("Source", destination: url)
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }
}
