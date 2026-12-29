import SwiftUI
import LyraCore
import LyraDSP

// The deck's one effect key ("Effect", "Echo Out · off", with an arrow) and the effect menu it opens: the 20 effects, how
// strong the effect is and how long it lasts, and the touch pad. The key's main area switches the effect on and off, its
// arrow opens the menu; a click on an effect there plays it at once.

// MARK: - The key

/// One key with two halves: the main area switches the effect on and off (the whole key is blue while it is on), the arrow
/// at the right opens the effect menu.
@MainActor
struct DeckEffectKey: View {
    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @Binding var isMenuOpen: Bool
    var height = KeyLook.drawerKeyHeight
    /// Which tab the menu opens on (the lessons open the XY pad directly).
    @Binding var menuTab: DeckEffectMenu.Tab

    private var params: DeckChannelParams { viewModel.deckState(deck).params }
    private var isOn: Bool { params.fxEnabled }

    var body: some View {
        HStack(spacing: 0) {
            Button { viewModel.toggleDeckEffect(deck) } label: {
                KeyLines(title: "Effect", detail: ConsoleWords.effect(params.fxMode, isOn: isOn), alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .buttonStyle(KeyHalfStyle())
            .hint(ConsoleHints.effect(params.fxMode, isOn: isOn))
            .accessibilityLabel("Effect, deck \(deck.rawValue)")
            .accessibilityValue(ConsoleWords.effect(params.fxMode, isOn: isOn))

            Rectangle()
                .fill(.secondary)
                .opacity(0.3)
                .frame(width: 1)
                .padding(.vertical, 9)
                .allowsHitTesting(false)

            Button { isMenuOpen.toggle() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32)
                    .frame(maxHeight: .infinity)
            }
            .buttonStyle(KeyHalfStyle())
            .hint(ConsoleHints.effectMenu)
            .accessibilityLabel("Effect menu")
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .clipShape(RoundedRectangle(cornerRadius: KeyLook.radius, style: .continuous))
        .keyPlate(color: KeyLook.blue, isOn: isOn, reactsToPointer: false)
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
        case xyPad = "Touch pad"
        var id: String { rawValue }
    }

    let deck: DeckID
    @ObservedObject var viewModel: StudioViewModel
    @Binding var tab: Tab
    let onDismiss: () -> Void

    /// The effect under the pointer: the line at the bottom says what it sounds like.
    @State private var explained: DeckFXMode?

    private var params: DeckChannelParams { viewModel.deckState(deck).params }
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
        .background(HardwareSurface.panel)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(accent).frame(width: 7, height: 7)
            Text("Effects on Deck \(deck.rawValue)")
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

    // MARK: Effects tab

    private var effectsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(DeckFXCategory.allCases, id: \.self) { category in
                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel(ConsoleWords.effectGroup(category))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                            ForEach(DeckFXMode.allCases.filter { $0.category == category }) { mode in effectButton(mode) }
                        }
                    }
                }
            }

            Text(ConsoleHints.effectMeaning(explained ?? params.fxMode))
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                sectionLabel("Strength")
                HardwareLinearFader(kind: .level(NSColor(KeyLook.blue)), value: params.fxWet, range: 0...1, defaultValue: 0.35) { amount, isFinal in
                    viewModel.updateDeckParamsLive(deck, isFinal: isFinal) { $0.fxWet = amount }
                }
                .frame(height: 22)
                .accessibilityLabel("Effect strength")
                .accessibilityValue("\(Int((params.fxWet * 100).rounded())) percent")
                Text("\(Int((params.fxWet * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 40, alignment: .trailing)
            }

            HStack(spacing: 10) {
                sectionLabel("Length in beats")
                FlatTabGroup {
                    ForEach(DeckBeatFraction.options, id: \.self) { option in
                        FlatTab(title: DeckBeatFraction.symbol(for: option),
                                isOn: DeckBeatFraction.nearestOption(to: params.fxBeatFraction) == option) {
                            viewModel.setDeckBeatFraction(deck, option)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Blue while you hear it. A click plays it, another click switches it off.
    private func effectButton(_ mode: DeckFXMode) -> some View {
        let isChosen = params.fxMode == mode, isOn = isChosen && params.fxEnabled
        return Button { viewModel.playDeckEffect(deck, mode: mode) } label: {
            HStack(spacing: 7) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 15)
                Text(mode.rawValue)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(KeyButtonStyle(color: isOn ? KeyLook.blue : nil, isOn: isChosen))
        .onHover { inside in if inside { explained = mode } else if explained == mode { explained = nil } }
        .help(ConsoleHints.effectMeaning(mode))
        .accessibilityValue(isOn ? "on" : "off")
    }

    // MARK: XY pad tab

    private var xyPadTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionLabel("Effect")
                Menu {
                    ForEach(DeckFXCategory.allCases, id: \.self) { category in
                        Section(ConsoleWords.effectGroup(category)) {
                            ForEach(DeckFXMode.allCases.filter { $0.category == category }, id: \.self) { mode in
                                Button { viewModel.setDeckEffect(deck, mode: mode) } label: {
                                    Label(mode.rawValue, systemImage: mode.symbolName)
                                }
                            }
                        }
                    }
                } label: {
                    FlatMenuLabel(title: params.fxMode.rawValue)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer(minLength: 0)
                Text("Drag in the square and listen")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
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
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.6))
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
