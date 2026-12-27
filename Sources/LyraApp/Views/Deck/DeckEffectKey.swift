import SwiftUI
import LyraCore
import LyraDSP

// The deck's one effect key ("Echo Out · ½ beat", with a chevron) and the effect menu it opens: how much of the effect
// you hear, its beat length, the four slots, the 20 effects and the XY pad. The key's main area switches the effect on
// and off, its chevron zone opens the menu. The key is a hardware keycap (it is on the deck); the menu is a plain list in
// flat controls. LIGHT RULE: no glow anywhere; the only light is the key's LED lens and the backlit name.

// MARK: - The key

/// One keycap with two zones: the main area switches the effect on and off (its LED lens shows which), and a chevron
/// zone on the right edge (a hairline divider between) opens the effect menu. Pressing either zone sinks the key.
@MainActor
struct DeckEffectKey: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @Binding var isMenuOpen: Bool
    var height: CGFloat = 48
    /// Which tab the menu opens on (the lessons open the XY pad directly).
    @Binding var menuTab: DeckEffectMenu.Tab

    /// The chevron zone's width.
    static let chevronZoneWidth: CGFloat = 32

    private var params: DeckChannelParams { viewModel.deckState(deck).params }
    private var isOn: Bool { params.fxEnabled }
    private var text: DeckEffectKeyText {
        DeckEffectKeyText.make(mode: params.fxMode, beatFraction: params.fxBeatFraction, isOn: isOn)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button { viewModel.toggleDeckEffect(deck) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(text.title)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .ledLegend(StudioPalette.ledBlue, isOn: isOn, offColor: Color.white.opacity(0.95))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(text.detail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(Hardware3DButtonStyle())
            .help(text.toggleHelp)
            .accessibilityLabel("Effect on/off")
            .accessibilityValue(text.stateSummary)

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1)
                .padding(.vertical, 11)
                .allowsHitTesting(false)

            Button { isMenuOpen.toggle() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(isMenuOpen ? 0.95 : 0.6))
                    .frame(width: Self.chevronZoneWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(Hardware3DButtonStyle())
            .help(DeckEffectKeyText.menuHelp)
            .accessibilityLabel("Effect menu")
            .accessibilityHint("Beat length, your 4 slots, all 20 effects and the XY pad")
        }
        .offset(y: -3)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .hardwareKeycap(led: StudioPalette.ledBlue, pose: isOn ? .latched : .rest)
        .popover(isPresented: $isMenuOpen, arrowEdge: .top) {
            DeckEffectMenu(deck: deck, viewModel: viewModel, tab: $menuTab, onDismiss: { isMenuOpen = false })
        }
        .tutorialAnchor(.deckEffectKey(deck))
    }
}

// MARK: - The menu

@MainActor
struct DeckEffectMenu: View {
    enum Tab: String, CaseIterable, Identifiable {
        case effects = "Effects"
        case xyPad = "XY Pad"
        var id: String { rawValue }
    }

    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @Binding var tab: Tab
    let onDismiss: () -> Void

    /// The slot a tap in the bank assigns to.
    @State private var targetSlot: Int = 0

    private var params: DeckChannelParams { viewModel.deckState(deck).params }
    private var slots: [DeckFXMode] { viewModel.deckEffectSlots }
    private var accent: Color { viewModel.colorTheme.accent(for: deck) }
    private var secondary: Color { viewModel.colorTheme.secondary(for: deck) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch tab {
            case .effects: effectsTab
            case .xyPad: xyPadTab
            }
        }
        .padding(14)
        .frame(width: 452)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(HardwareSurface.panelMid)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                }
        )
        .onAppear {
            targetSlot = DeckEffectBank.targetSlot(current: params.fxMode, slots: slots, previous: targetSlot)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(accent).frame(width: 7, height: 7)
            Text("Effects · Deck \(deck.rawValue)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.95))
            Spacer(minLength: 8)
            FlatTabGroup {
                ForEach(Tab.allCases) { item in
                    FlatTab(title: item.rawValue, isOn: tab == item) { tab = item }
                }
            }
            FlatTextButton(title: "Done", help: "Close the effect menu", action: onDismiss)
        }
    }

    // MARK: Effects tab (beat length, slots, the bank)

    private var effectsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                sectionLabel("BEAT")
                FlatTabGroup {
                    ForEach(DeckBeatFraction.options, id: \.self) { option in
                        FlatTab(
                            title: DeckBeatFraction.symbol(for: option),
                            isOn: DeckBeatFraction.nearestOption(to: params.fxBeatFraction) == option
                        ) { viewModel.setDeckBeatFraction(deck, option) }
                        .help("Effect length: \(DeckBeatFraction.label(for: option))")
                    }
                }
                Spacer(minLength: 12)
                sectionLabel("AMOUNT")
                HardwareLinearFader(orientation: .horizontal, value: params.fxWet, range: 0...1, defaultValue: 0.35, enableCenterDetent: false) { amount, isFinal in
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.fxWet = amount }
                }
                .frame(width: 120, height: 22)
                .help("How much of the effect you hear")
                .accessibilityLabel("Effect amount")
                .accessibilityValue("\(Int((params.fxWet * 100).rounded())) percent")
                Text("\(Int((params.fxWet * 100).rounded()))%")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 36, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 6) {
                sectionLabel("YOUR 4 SLOTS")
                HStack(spacing: 4) {
                    ForEach(0..<DeckEffectBank.slotCount, id: \.self) { index in
                        slotChip(index)
                    }
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(DeckEffectBank.sections(slots: slots, current: params.fxMode)) { section in
                        VStack(alignment: .leading, spacing: 4) {
                            sectionLabel(section.category.rawValue.uppercased())
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 4)], spacing: 4) {
                                ForEach(section.entries) { entry in
                                    bankButton(entry)
                                }
                            }
                        }
                    }
                }
            }
            .frame(height: 262)

            Text("Click an effect to use it. It takes the place of slot \(targetSlot + 1): click another slot to change that one.")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func slotChip(_ index: Int) -> some View {
        let mode = slots[index]
        let isTarget = targetSlot == index
        return Button {
            targetSlot = index
            viewModel.pressDeckEffectSlot(deck, slot: index)
        } label: {
            HStack(spacing: 6) {
                Text("\(index + 1)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(isTarget ? accent : Color.white.opacity(0.45))
                Image(systemName: mode.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                Text(mode.shortName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: isTarget))
        .help("Slot \(index + 1): \(mode.rawValue). Click to use it and to change this slot.")
    }

    private func bankButton(_ entry: DeckEffectBankEntry) -> some View {
        Button {
            viewModel.chooseDeckEffect(deck, mode: entry.mode, assigningToSlot: targetSlot)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: entry.mode.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(entry.isCurrent ? accent : Color.white.opacity(0.7))
                    .frame(width: 15)
                Text(entry.mode.rawValue)
                    .font(.system(size: 11.5, weight: entry.isCurrent ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let slot = entry.slotIndex {
                    Text("\(slot + 1)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.4))
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: entry.isCurrent))
        .help(entry.slotIndex.map { "\(entry.mode.rawValue) (in slot \($0 + 1))" } ?? entry.mode.rawValue)
    }

    // MARK: XY pad tab

    private var xyPadTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionLabel("EFFECT")
                Menu {
                    ForEach(DeckFXCategory.allCases, id: \.self) { category in
                        Section(category.rawValue) {
                            ForEach(DeckFXMode.allCases.filter { $0.category == category }, id: \.self) { mode in
                                Button {
                                    viewModel.chooseDeckEffect(deck, mode: mode, assigningToSlot: nil)
                                } label: {
                                    Label(mode.rawValue, systemImage: mode.symbolName)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(params.fxMode.rawValue)
                            .font(.system(size: 11.5, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .flatChrome()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer(minLength: 0)
                Text("Filter ◂ ▸ · Amount ▴ ▾")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.45))
            }

            PrismXYPadTelemetryHost(
                telemetry: viewModel.telemetry,
                deck: deck,
                accentColor: accent,
                secondaryColor: secondary,
                filterValue: Binding(
                    get: { params.filter },
                    set: { newVal in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.filter = newVal } }
                ),
                fxWet: Binding(
                    get: { params.fxWet },
                    set: { newVal in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.fxWet = newVal } }
                ),
                fxEnabled: Binding(
                    get: { params.fxEnabled },
                    set: { newVal in viewModel.updateDeckParamsLive(deck, isFinal: true) { $0.fxEnabled = newVal } }
                ),
                onLivePadChange: { newFilter, newWet, enabled, isFinal in
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { p in
                        p.filter = newFilter
                        p.fxWet = newWet
                        p.fxEnabled = enabled
                    }
                }
            )
            .frame(height: 250)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(Color.white.opacity(0.42))
    }
}

// MARK: - The XY pad with its live meter

/// Reads the deck's meter for the pad's energy ring. A small view, so only it re-renders with the telemetry.
@MainActor
struct PrismXYPadTelemetryHost: View {
    let telemetry: TelemetryStore
    let deck: DeckID
    let accentColor: Color
    let secondaryColor: Color
    @Binding var filterValue: Float
    @Binding var fxWet: Float
    @Binding var fxEnabled: Bool
    let onLivePadChange: (Float, Float, Bool, Bool) -> Void

    var body: some View {
        let meter = telemetry.meter(for: deck)
        let energy = min(1, max(0, meter.lowEnergy * 0.5 + meter.midEnergy * 0.3 + meter.highEnergy * 0.2))
        PrismXYPadView(
            deck: deck,
            accentColor: accentColor,
            secondaryColor: secondaryColor,
            filterValue: $filterValue,
            fxWet: $fxWet,
            fxEnabled: $fxEnabled,
            audioEnergy: energy,
            onLivePadChange: onLivePadChange
        )
    }
}

// MARK: - Learn Lyra anchors

extension View {
    /// `.tutorialAnchor(_:)` for one of several identical views (e.g. only Deck A's): publishes nothing otherwise.
    func tutorialAnchorIf(_ condition: Bool, _ anchor: TutorialAnchor) -> some View {
        transformAnchorPreference(key: TutorialAnchorFramesKey.self, value: .bounds) { if condition { $0[anchor] = $1 } }
    }
}
