import SwiftUI
import GlassDeckCore
import GlassDeckDSP

private enum StudioSettingsTab: String, CaseIterable, Identifiable {
    case playback = "Playback & Cue"
    case autoMix = "Auto-Mix Curve"
    case fxBank = "20-FX Studio Bank"

    var id: String { rawValue }
}

/// Pure macOS 27 Liquid Glass Studio Settings sheet (`660 × 540pt`).
@MainActor
public struct StudioSettingsView: View {
    @ObservedObject public var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: StudioSettingsTab = .playback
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
                case .playback: playbackTab
                case .autoMix: autoMixTab
                case .fxBank: fxBankTab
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
            .liquidGlassPill(tint: theme.deckA.opacity(0.22), interactive: true)
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Tab 1: Playback & Cue

    private var playbackTab: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                        .liquidGlassPill(tint: theme.deckA.opacity(0.18), interactive: false)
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
                        .liquidGlassPill(tint: isSelected ? theme.deckA.opacity(0.26) : nil, interactive: true)
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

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
            .liquidGlassCard(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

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
            .liquidGlassCard(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            Spacer()
        }
    }

    // MARK: - Tab 2: Auto-Mix Curve

    private var autoMixTab: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("3-Phase Crossfader Trajectory")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(String(format: "%.1fs total", settings.totalAutoMixSeconds))
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlassPill(tint: theme.fxAccent.opacity(0.22), interactive: false)
                }

                AutoMixCurveCanvas(
                    fadeIn: settings.autoMixFadeInSeconds,
                    hold: settings.autoMixCenterHoldSeconds,
                    fadeOut: settings.autoMixFadeOutSeconds,
                    deckAColor: theme.deckA,
                    deckBColor: theme.deckB
                )
                .frame(height: 112)
            }
            .padding(12)
            .liquidGlassCard(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            VStack(spacing: 10) {
                curveSlider(
                    title: "Fade Into Center",
                    value: Binding(
                        get: { settings.autoMixFadeInSeconds },
                        set: { val in viewModel.updateSettings { $0.autoMixFadeInSeconds = val } }
                    ),
                    range: 1.0...12.0
                )
                curveSlider(
                    title: "Hold in Middle",
                    value: Binding(
                        get: { settings.autoMixCenterHoldSeconds },
                        set: { val in viewModel.updateSettings { $0.autoMixCenterHoldSeconds = val } }
                    ),
                    range: 0.0...6.0
                )
                curveSlider(
                    title: "Fade to Next Deck",
                    value: Binding(
                        get: { settings.autoMixFadeOutSeconds },
                        set: { val in viewModel.updateSettings { $0.autoMixFadeOutSeconds = val } }
                    ),
                    range: 1.0...12.0
                )
            }
            .padding(12)
            .liquidGlassCard(tint: nil, cornerRadius: 18, glowIntensity: 0.06)

            HStack(spacing: 14) {
                Toggle("Progressive Bass Swap", isOn: Binding(
                    get: { settings.autoMixBassSwap },
                    set: { val in viewModel.updateSettings { $0.autoMixBassSwap = val } }
                ))
                Toggle("Echo-Out Tail on Exit", isOn: Binding(
                    get: { settings.autoMixEchoTail },
                    set: { val in viewModel.updateSettings { $0.autoMixEchoTail = val } }
                ))
                Toggle("Auto-Pause Outgoing Deck", isOn: Binding(
                    get: { settings.autoMixAutoPauseOutgoing },
                    set: { val in viewModel.updateSettings { $0.autoMixAutoPauseOutgoing = val } }
                ))
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .liquidGlassCard(tint: nil, cornerRadius: 14, glowIntensity: 0.04)
        }
    }

    private func curveSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 132, alignment: .leading)
            Slider(value: value, in: range, step: 0.5)
                .tint(theme.fxAccent)
            Text(String(format: "%.1fs", value.wrappedValue))
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .frame(width: 48, alignment: .trailing)
        }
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
                        .liquidGlassCard(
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
                                        .liquidGlassPill(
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

/// Live 3-phase Auto-Mix crossfader trajectory visualizer (`Fade In → Center Hold → Fade Out`).
@MainActor
private struct AutoMixCurveCanvas: View {
    var fadeIn: Double
    var hold: Double
    var fadeOut: Double
    var deckAColor: Color
    var deckBColor: Color

    var body: some View {
        Canvas { context, size in
            let total = max(0.1, fadeIn + hold + fadeOut)
            let padX: CGFloat = 14
            let padY: CGFloat = 14
            let w = max(1, size.width - padX * 2)
            let h = max(1, size.height - padY * 2)

            let x1 = padX + w * CGFloat(fadeIn / total)
            let x2 = padX + w * CGFloat((fadeIn + hold) / total)
            let x3 = padX + w
            let topY = padY
            let midY = padY + h * 0.5
            let botY = padY + h

            // Center hold plateau shaded region
            let holdRect = CGRect(x: x1, y: topY, width: max(2, x2 - x1), height: h)
            context.fill(Path(roundedRect: holdRect, cornerRadius: 4), with: .color(Color.white.opacity(0.08)))

            // Center 50/50 dashed reference line
            var centerLine = Path()
            centerLine.move(to: CGPoint(x: padX, y: midY))
            centerLine.addLine(to: CGPoint(x: x3, y: midY))
            context.stroke(centerLine, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

            // Outgoing Deck A curve (1.0 -> 0.5 -> hold -> 0.0)
            var pathA = Path()
            pathA.move(to: CGPoint(x: padX, y: topY))
            pathA.addCurve(
                to: CGPoint(x: x1, y: midY),
                control1: CGPoint(x: padX + (x1 - padX) * 0.45, y: topY),
                control2: CGPoint(x: padX + (x1 - padX) * 0.55, y: midY)
            )
            pathA.addLine(to: CGPoint(x: x2, y: midY))
            pathA.addCurve(
                to: CGPoint(x: x3, y: botY),
                control1: CGPoint(x: x2 + (x3 - x2) * 0.45, y: midY),
                control2: CGPoint(x: x2 + (x3 - x2) * 0.55, y: botY)
            )
            context.stroke(pathA, with: .color(deckAColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))

            // Incoming Deck B curve (0.0 -> 0.5 -> hold -> 1.0)
            var pathB = Path()
            pathB.move(to: CGPoint(x: padX, y: botY))
            pathB.addCurve(
                to: CGPoint(x: x1, y: midY),
                control1: CGPoint(x: padX + (x1 - padX) * 0.45, y: botY),
                control2: CGPoint(x: padX + (x1 - padX) * 0.55, y: midY)
            )
            pathB.addLine(to: CGPoint(x: x2, y: midY))
            pathB.addCurve(
                to: CGPoint(x: x3, y: topY),
                control1: CGPoint(x: x2 + (x3 - x2) * 0.45, y: midY),
                control2: CGPoint(x: x2 + (x3 - x2) * 0.55, y: topY)
            )
            context.stroke(pathB, with: .color(deckBColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottom) {
            HStack {
                Text(String(format: "In %.1fs", fadeIn))
                Spacer()
                Text(String(format: "Hold %.1fs", hold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(String(format: "Out %.1fs", fadeOut))
            }
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 5)
        }
    }
}
