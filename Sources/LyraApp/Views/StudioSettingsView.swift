import SwiftUI
import LyraCore
import LyraDSP

private enum StudioSettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case autopilot = "Autopilot"
    case fxBank = "20-FX Studio Bank"
    case aiDJ = "AI DJ"

    var id: String { rawValue }
}

/// Studio Settings sheet (`660 × 540pt`).
@MainActor
public struct StudioSettingsView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: StudioSettingsTab = .general
    @State private var selectedSlotIndex: Int = 0

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    private var theme: StudioColorTheme { viewModel.colorTheme }
    private var settings: StudioSettings { viewModel.settings }

    public var body: some View {
        VStack(spacing: 14) {
            headerBar

            Picker("Settings Section", selection: $selectedTab) {
                ForEach(StudioSettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch selectedTab {
                case .general: generalTab
                case .autopilot: autopilotTab
                case .fxBank: fxBankTab
                case .aiDJ: AIDJSettingsView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(18)
        .frame(width: 660, height: 540)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.09),
                    Color(red: 0.09, green: 0.10, blue: 0.13)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            Label("Studio Settings", systemImage: "gearshape.fill")
                .font(.system(size: 16, weight: .bold, design: .rounded))
            Spacer()
            Button("Done") {
                dismiss()
            }
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 16)
            .frame(height: 32)
            .hardwarePill(tint: theme.deckA.opacity(0.22), interactive: true)
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Tab 1: General (interface mode, playback and cue)

    private var generalTab: some View {
        ScrollView {
            generalContent
                .padding(.trailing, 4)
        }
        .scrollIndicators(.automatic)
    }

    private var generalContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Interface")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Lite: put on music and Lyra mixes it. Advanced: the full console with decks, EQ, FX and cues. Switching never stops the music.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                InterfaceModeSwitch(viewModel: viewModel, height: 30)
                    .frame(width: 176)
            }
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default Start Position")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("Tracks cue cleanly to this timestamp on load instead of 00:00.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Self.formatMMSS(settings.defaultStartOffsetSeconds))
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .hardwarePill(tint: theme.deckA.opacity(0.18), interactive: false)
                }

                Slider(
                    value: Binding(
                        get: { settings.defaultStartOffsetSeconds },
                        set: { val in viewModel.updateSettings { $0.defaultStartOffsetSeconds = val } }
                    ),
                    in: 0...60,
                    step: 0.5
                )
                .tint(theme.deckA)

                HStack(spacing: 8) {
                    Text("Quick Presets")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach([0.0, 4.0, 7.0, 12.0, 16.0, 30.0], id: \.self) { preset in
                        let isSelected = abs(settings.defaultStartOffsetSeconds - preset) < 0.1
                        Button("\(Int(preset))s") {
                            viewModel.updateSettings { $0.defaultStartOffsetSeconds = preset }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .hardwarePill(tint: isSelected ? theme.deckA.opacity(0.26) : nil, interactive: true)
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            Toggle(isOn: Binding(
                get: { !settings.autoPlayOnLoad },
                set: { stayPaused in viewModel.updateSettings { $0.autoPlayOnLoad = !stayPaused } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stay Paused on Track Load (Wait for Play)")
                        .font(.system(size: 13, weight: .semibold))
                    Text("When enabled, loading from Library, Search, or Drag-and-Drop cues the track silently until you press Play.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            Toggle(isOn: Binding(
                get: { settings.platterShowsAlbumArt },
                set: { show in viewModel.updateSettings { $0.platterShowsAlbumArt = show } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show Album Art on Platter")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Off keeps a clean black vinyl. You can also right-click a platter to switch.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            // M7: what the deck SYNC key matches (also on the SYNC key's right-click menu).
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deck SYNC")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Tempo only matches the speed. Tempo + beat also moves the deck so its beats land on the other deck's. Auto does both for local files and tempo only when a deck is a stream (a stream can't be nudged as cleanly). Beat matching needs both decks playing with a confident beat grid.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HardwareSegmented(
                    selection: Binding(
                        get: { settings.syncMode },
                        set: { viewModel.setSyncMode($0) }
                    ),
                    options: [
                        (value: SyncMode.tempo, label: "Tempo only"),
                        (value: SyncMode.tempoAndBeat, label: "Tempo + beat"),
                        (value: SyncMode.auto, label: "Auto")
                    ],
                    ledColor: StudioPalette.ledBlue,
                    height: 30
                )
            }
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            // Overhaul (U4): waveform style, default zoom, bar numbers, mix window. Empty until U4 builds it.
            WaveformSettingsSection(viewModel: viewModel)

            // Credits: the Learn Lyra sample songs (flat text, no panel).
            HStack(spacing: 6) {
                Image(systemName: "music.note")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Sample songs: Tricks & Traps, CC0 (opengameart.org)")
                    .font(.system(size: 11))
                if let url = URL(string: "https://opengameart.org/content/free-rhythm-game-music-pack-1") {
                    Link("Source", destination: url)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)

        }
    }

    // MARK: - Tab 2: Autopilot

    private var autopilotTab: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(
                get: { settings.autopilot.continueWhenQueueEnds },
                set: { on in viewModel.updateAutopilotSettings { $0.continueWhenQueueEnds = on } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep playing when the queue ends")
                        .font(.system(size: 13, weight: .semibold))
                    Text("When the queue runs out, Autopilot carries on from what you played and your library instead of stopping.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            Toggle(isOn: Binding(
                get: { settings.autopilot.skipSilence },
                set: { on in viewModel.updateAutopilotSettings { $0.skipSilence = on } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Skip silence and mix out of dead air")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Autopilot ignores silent starts and ends of tracks when it picks where to mix.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Transition length")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("How long a blend lasts, in bars. The planner may shorten it when the tracks don't have room.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HardwareSegmented(
                    selection: Binding(
                        get: { DeckControlMath.snappedBlendLength(settings.autopilot.preferredLengthBeats) },
                        set: { beats in viewModel.updateAutopilotSettings { $0.preferredLengthBeats = beats } }
                    ),
                    options: DeckControlMath.blendLengthOptionsBeats.map { (value: $0, label: "\(Int($0 / 4)) bars") },
                    ledColor: StudioPalette.ledBlue,
                    height: 30
                )
            }
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tempo mode")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Hold tempo never changes a track's tempo: only tracks already at the same tempo are beat-matched. Sync matches the next track and stays at that tempo. Sync, then glide back matches, then eases the new track back to its own tempo after the transition.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HardwareSegmented(
                    selection: Binding(
                        get: { settings.autopilot.tempoMode },
                        set: { mode in viewModel.updateAutopilotSettings { $0.tempoMode = mode } }
                    ),
                    options: [
                        (value: AutopilotTempoMode.holdNative, label: "Hold tempo"),
                        (value: AutopilotTempoMode.sync, label: "Sync"),
                        (value: AutopilotTempoMode.syncThenGlide, label: "Sync, then glide back")
                    ],
                    ledColor: StudioPalette.ledGreen,
                    height: 30
                )
            }
            .padding(14)
            .hardwarePanel(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            Text("Transition style and energy arc are on the mixer (Advanced) and in the Lite Autopilot panel.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
        .padding(.trailing, 4)
        }
        .scrollIndicators(.automatic)
    }

    // MARK: - Tab 3: 20-FX Studio Bank

    private var fxBankTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { index in
                    let mode = settings.favoriteFXSlots.indices.contains(index)
                        ? settings.favoriteFXSlots[index]
                        : DeckFXMode.defaultFavoriteSlots[index]
                    let isSelected = selectedSlotIndex == index
                    Button {
                        selectedSlotIndex = index
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("SLOT \(index + 1)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isSelected ? theme.deckA : .primary)
                            }
                            Text(mode.rawValue)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hardwarePanel(
                            tint: isSelected ? theme.deckA.opacity(0.24) : nil,
                            cornerRadius: 14,
                            glowIntensity: isSelected ? 0.14 : 0.04
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(isSelected ? theme.deckA.opacity(0.75) : .clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("Click any effect below to assign it to Slot \(selectedSlotIndex + 1):")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(DeckFXCategory.allCases, id: \.self) { category in
                        let items = DeckFXMode.allCases.filter { $0.category == category }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(category.rawValue.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8)], spacing: 8) {
                                ForEach(items) { mode in
                                    let assignedSlot = settings.favoriteFXSlots.firstIndex(of: mode)
                                    let inActiveSlot = assignedSlot == selectedSlotIndex
                                    Button {
                                        viewModel.setFXSlot(index: selectedSlotIndex, mode: mode)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: mode.symbolName)
                                                .font(.system(size: 11, weight: .semibold))
                                            Text(mode.rawValue)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .lineLimit(1)
                                            Spacer(minLength: 2)
                                            if let assignedSlot {
                                                Text("\(assignedSlot + 1)")
                                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.white.opacity(0.18)))
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(height: 34)
                                        .hardwarePill(
                                            tint: inActiveSlot ? theme.deckA.opacity(0.24) : (assignedSlot != nil ? Color.white.opacity(0.10) : nil),
                                            interactive: true
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.trailing, 4)
            }
        }
    }

    private static func formatMMSS(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
