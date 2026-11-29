import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2). The header's pieces, shared by the Advanced and the Lite console (plan §4
// Header, docs/mockups/header.png): Lyra, the wide AI DJ key, the A ▸ B centre strip, the compact master block,
// Record, Cast and the ⋯ menu. See docs/plans/overhaul-ownership.md.
//
// Design bar: the AI DJ key and Record are hardware keycaps (instrument controls); the strip is a recessed
// readout window; Cast and ⋯ are flat icon buttons. LIGHT RULE: light stays inside the LED lens and the lit
// legend; nothing glows, nothing washes a key face. Nothing here redraws per frame: the strip's bar moves by
// layer transforms (scale and offset on a static drawing), the meter is the existing render-server meter, and
// the only timers are the 15 Hz transition updates the view model already publishes.

// MARK: - Lyra

struct HeaderLyraMark: View {
    var body: some View {
        HStack(spacing: 9) {
            LyraMark(size: 26)
            Text("Lyra")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .tracking(0.4)
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: HeaderLayoutMetrics.lyraWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lyra")
    }
}

// MARK: - AI DJ key

/// The one wide AI DJ key: a status lamp, "AI DJ" and what it does next ("Ethiopian · mix in 1:25"). It is the same
/// session as the mixer's key (both read `aiDJKeyStatus` through the `aiDJMerge` store). A click opens the setup;
/// a right-click turns the AI DJ on or off or skips to the next mix.
@MainActor
struct HeaderAIDJKey: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var merge: AIDJMergeState
    var isNarrow: Bool
    @State private var showSetup = false
    /// Which tab the setup opens on: Setup from a click, Live when the live strip's "Panel" button asks.
    @State private var openTab: AIDJSetupPanel.Tab = .setup

    private var width: CGFloat { CGFloat(isNarrow ? HeaderLayoutMetrics.aiDJKeyWidthNarrow : HeaderLayoutMetrics.aiDJKeyWidth) }

    var body: some View {
        let status = merge.keyStatus
        let lamp = Self.lamp(for: status.led)
        Button {
            openTab = .setup
            showSetup.toggle()
            if showSetup { viewModel.checkAIDJConnection() }
        } label: {
            HStack(spacing: 10) {
                HardwareLED(color: lamp.color, isOn: lamp.isLit, width: 9, height: 9)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.title)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .tracking(0.2)
                        .foregroundStyle(Color.white.opacity(0.96))
                        .lineLimit(1)
                    Text(HeaderAIDJKeyCopy.subtitle(for: status))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(lamp.isLit ? lamp.color : Color.white.opacity(0.55))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.38))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .frame(width: width, height: CGFloat(HeaderLayoutMetrics.keyHeight))
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: status.isOn ? .latched : .rest)
        .help(HeaderAIDJKeyCopy.help(for: status))
        .accessibilityLabel(status.title)
        .accessibilityValue(status.isOn ? "On. \(HeaderAIDJKeyCopy.subtitle(for: status))" : "Off")
        .accessibilityHint("Opens the AI DJ setup")
        .contextMenu {
            Button(status.isOn ? "Turn AI DJ Off" : "Turn AI DJ On") { viewModel.toggleAIDJ() }
            Button("Skip to Next Mix") { viewModel.skipAIDJ() }
                .disabled(!status.isOn)
            Divider()
            Button("AI DJ Setup…") {
                openTab = .setup
                showSetup = true
            }
        }
        .tutorialAnchor(.aiDJHeaderKey)
        .task { viewModel.checkAIDJConnection() }
        .popover(isPresented: $showSetup, arrowEdge: .top) {
            // The setup panel carries the on / off switch in its own header (the same session as the mixer key) and,
            // while a set runs, the Live tab with Skip, so the popover needs no second switch under it.
            AIDJSetupPanel(viewModel: viewModel, dismiss: { showSetup = false }, initialTab: openTab)
        }
        // The Live Strip's "Panel" button asks for the same setup on its Live tab (only while a set runs).
        .onReceive(NotificationCenter.default.publisher(for: .lyraOpenAIDJPanel)) { _ in
            guard viewModel.aiDJSession.isActive else { return }
            openTab = .live
            showSetup = true
        }
    }

    /// The lamp: dark green when off, then green (the AI answers), amber (working without it) or red (failed).
    static func lamp(for led: AIDJKeyStatus.LED) -> (color: Color, isLit: Bool) {
        switch led {
        case .off: return (StudioPalette.ledGreen, false)
        case .green: return (StudioPalette.ledGreen, true)
        case .amber: return (StudioPalette.ledAmber, true)
        case .red: return (StudioPalette.ledRed, true)
        }
    }
}

// MARK: - Centre strip

/// `A <title> ▸ <title> B` over a thin bar that shows where the mix sits between the decks. Short status messages
/// replace the titles for a few seconds and then fade back.
@MainActor
struct HeaderStatusStripView: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var status: HeaderStatusModel
    @ObservedObject var transition: TransitionVisualModel

    var body: some View {
        let strip = viewModel.headerStatusStrip
        let theme = viewModel.colorTheme
        let crossfader = transition.state.map { Double($0.crossfader) } ?? Double(viewModel.masterParams.crossfader)
        VStack(spacing: 6) {
            ZStack {
                titles(strip, theme: theme)
                    .opacity(strip.message == nil && viewModel.activeStuntLabel == nil ? 1 : 0)
                // A running stunt (Bass Drop, Echo Freeze...) takes the strip while it lasts; then a message.
                if let message = viewModel.activeStuntLabel ?? strip.message {
                    Text(message)
                        .font(.system(size: 12, weight: viewModel.activeStuntLabel == nil ? .medium : .semibold))
                        .foregroundStyle(viewModel.activeStuntLabel == nil ? Color.white.opacity(0.9) : theme.fxAccent)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                }
            }
            .frame(height: 15)
            HeaderMixBar(position: HeaderStatusStrip.markerPosition(crossfader: crossfader),
                         colorA: theme.deckA, colorB: theme.deckB, isMixing: strip.mixProgress != nil)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: CGFloat(HeaderLayoutMetrics.keyHeight))
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape
                .fill(HardwareSurface.recess)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(0.75), Color.white.opacity(0.09)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                }
                .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.28), value: viewModel.activeStuntLabel ?? strip.message)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Now mixing")
        .accessibilityValue(strip.spokenSummary)
        .tutorialAnchor(.headerStatusStrip)
        // The one-time tip after the AI DJ merge: too long for the one-line strip, so a small flat popover under it.
        .popover(isPresented: Binding(
            get: { status.updateTip != nil },
            set: { if !$0 { viewModel.dismissMergeTip() } }
        ), arrowEdge: .bottom) {
            HeaderUpdateTipView(text: status.updateTip ?? "", dismiss: { viewModel.dismissMergeTip() })
        }
    }

    private func titles(_ strip: HeaderStatusStrip, theme: StudioColorTheme) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                deckBadge("A", color: theme.deckA, isLive: strip.liveDeck == .a)
                titleText(strip.deckATitle, isLive: strip.liveDeck == .a)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrowtriangle.right.fill")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(Color.white.opacity(strip.mixProgress != nil ? 0.9 : 0.34))
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                titleText(strip.deckBTitle, isLive: strip.liveDeck == .b)
                deckBadge("B", color: theme.deckB, isLive: strip.liveDeck == .b)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func deckBadge(_ letter: String, color: Color, isLive: Bool) -> some View {
        Text(letter)
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .foregroundStyle(color.opacity(isLive ? 1 : 0.62))
    }

    @ViewBuilder
    private func titleText(_ title: String, isLive: Bool) -> some View {
        if title.isEmpty {
            Text("Empty")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.3))
                .lineLimit(1)
        } else {
            Text(title)
                .font(.system(size: 11.5, weight: isLive ? .semibold : .medium))
                .foregroundStyle(Color.white.opacity(isLive ? 0.94 : 0.6))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// The one-time update tip: plain text and one button. Flat, no glow.
private struct HeaderUpdateTipView: View {
    var text: String
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What moved")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Got it", action: dismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

/// The bar: deck A's colour up to the marker, deck B's (dim) after it. Only layer transforms move (scale and
/// offset on static shapes), animated on the render server, so a crossfader drag or a transition costs no redraw.
private struct HeaderMixBar: View {
    var position: Double
    var colorA: Color
    var colorB: Color
    var isMixing: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.08))
                Rectangle().fill(colorA.opacity(isMixing ? 0.95 : 0.82))
                    .scaleEffect(x: max(0.0001, position), y: 1, anchor: .leading)
                Rectangle().fill(colorB.opacity(isMixing ? 0.55 : 0.28))
                    .scaleEffect(x: max(0.0001, 1 - position), y: 1, anchor: .trailing)
            }
            .clipShape(Capsule())
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white.opacity(0.96))
                    .frame(width: 2.5, height: 9)
                    .offset(x: min(max(position * width - 1.25, 0), max(0, width - 2.5)))
            }
        }
        .frame(height: 4)
        .animation(.linear(duration: 0.12), value: position)
        .animation(.easeOut(duration: 0.2), value: isMixing)
        .accessibilityHidden(true)
    }
}

// MARK: - Master

/// One compact block: level meter, volume and percent.
@MainActor
struct HeaderMasterBlock: View {
    @ObservedObject var viewModel: StudioViewModel
    var isNarrow: Bool
    /// The fader's value while it is being dragged. The view model publishes the master volume only when the drag
    /// ends (publishing every tick re-renders the console), so the percent follows this instead, live.
    @State private var dragVolume: Float?

    var body: some View {
        let volume = viewModel.masterParams.masterVolume
        let shown = dragVolume ?? volume
        HStack(spacing: 10) {
            LevelMeter(
                leftLevel: 0,
                rightLevel: 0,
                segmentCount: 9,
                accentColor: StudioPalette.ledGreen,
                isHorizontal: false,
                telemetry: viewModel.telemetry
            )
            .frame(width: 20, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("MASTER")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
                    .fixedSize()
                HStack(spacing: 8) {
                    HardwareLinearFader(
                        orientation: .horizontal,
                        value: volume,
                        range: 0...1.25,
                        defaultValue: 0.9,
                        enableCenterDetent: false
                    ) { newValue, isFinal in
                        dragVolume = isFinal ? nil : newValue
                        viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.masterVolume = newValue }
                    }
                    .frame(height: 20)
                    .help("Master volume (double-click resets to 90%)")
                    Text("\(Int((shown * 100).rounded()))%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .contentTransition(.identity)
                        .foregroundStyle(shown > 1.0 ? StudioPalette.ledAmber : Color.white.opacity(0.85))
                        .frame(width: 36, alignment: .trailing)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(width: CGFloat(isNarrow ? HeaderLayoutMetrics.masterWidthNarrow : HeaderLayoutMetrics.masterWidth),
               height: CGFloat(HeaderLayoutMetrics.keyHeight))
        .hardwarePill(tint: nil, interactive: false)
        .tutorialAnchor(.masterVolume)
    }
}

// MARK: - Record

/// Record as a keycap with a red lamp that lights while recording; the time replaces the word while it runs.
@MainActor
struct HeaderRecordKey: View {
    @ObservedObject var telemetry: TelemetryStore
    var isRecording: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                HardwareLED(color: StudioPalette.ledRed, isOn: isRecording, width: 9, height: 9)
                    .frame(width: 9, height: 9)
                Text(isRecording ? MainConsoleView.format(telemetry.recordingDuration) : "Rec")
                    .font(.system(size: 12.5, weight: .semibold, design: isRecording ? .monospaced : .default))
                    .foregroundStyle(isRecording ? StudioPalette.ledRed : Color.white.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: CGFloat(HeaderLayoutMetrics.recordKeyWidth), height: CGFloat(HeaderLayoutMetrics.keyHeight))
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: isRecording ? .latched : .rest)
        .help(isRecording ? "Stop Recording" : "Record Mix (Cmd+R)")
        .accessibilityLabel(isRecording ? "Stop recording" : "Record mix")
        .tutorialAnchor(.recordButton)
    }
}

// MARK: - Cast and ⋯

/// A square, flat icon button for the header (Cast, ⋯): a quiet outline, the icon lights with its LED colour.
private struct HeaderIconFace: View {
    let symbol: String
    var lit: Color?

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(lit ?? Color.white.opacity(0.72))
            .frame(width: CGFloat(HeaderLayoutMetrics.iconKeySize), height: CGFloat(HeaderLayoutMetrics.iconKeySize))
            .background {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                shape
                    .fill(Color.white.opacity(lit == nil ? 0.04 : 0.09))
                    .overlay { shape.strokeBorder(Color.white.opacity(lit == nil ? 0.10 : 0.16), lineWidth: 1) }
            }
            .contentShape(Rectangle())
    }
}

/// Cast: one icon that lights while casting.
@MainActor
struct TopBarCastButtonHost: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var castManager: GoogleCastManager
    @State private var showCast = false

    var body: some View {
        let isCasting = castManager.activeDevice != nil
        Button { showCast.toggle() } label: {
            HeaderIconFace(symbol: "tv.and.hifispeaker.fill", lit: isCasting ? StudioPalette.ledGreen : nil)
        }
        .buttonStyle(FlatButtonStyle(isOn: false))
        .popover(isPresented: $showCast, arrowEdge: .top) {
            GoogleCastPopover(viewModel: viewModel)
        }
        .help(isCasting ? "Casting the live mix: open Cast" : "Cast Live Mix to Google Home / Chromecast")
        .accessibilityLabel("Cast")
        .accessibilityValue(isCasting ? "Casting" : "Not casting")
    }
}

/// The ⋯ menu: View (Lite / Advanced), Routing, Compact, Settings and Learn Lyra. The Learn Lyra spotlight for the
/// moved controls (mode switch, routing, settings, Learn) lands here, on the menu button.
@MainActor
struct HeaderMenuButton: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var status: HeaderStatusModel
    @State private var showRouting = false

    var body: some View {
        Menu {
            ForEach(Array(viewModel.headerMenuGroups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group) { entry in
                    row(entry)
                }
            }
        } label: {
            HeaderIconFace(symbol: "ellipsis", lit: nil)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatButtonStyle(isOn: false))
        .fixedSize()
        .help("View, Routing, Compact, Settings and Learn Lyra")
        .accessibilityLabel("More")
        .tutorialAnchor(.headerMenu)
        // The controls that moved into the menu keep their Learn Lyra anchors on the closest surviving control.
        .tutorialAnchor(.modeSwitch)
        .tutorialAnchor(.routingButton)
        .tutorialAnchor(.settingsButton)
        .tutorialAnchor(.learnButton)
        .popover(isPresented: $showRouting, arrowEdge: .top) {
            AudioRoutingPopover(viewModel: viewModel)
        }
    }

    /// The rows show their shortcut (⌘1, ⌘2, ⌘,) as a hint in the title but register no key equivalent: the
    /// main menu (`LyraStudioApp`) owns those keys, so each runs exactly once and obeys the main menu's
    /// first-launch lock (a second copy here would let ⌘1 skip the Lite / Advanced choice and its Lite defaults).
    @ViewBuilder
    private func row(_ entry: HeaderMenuEntry) -> some View {
        let locked = viewModel.needsInterfaceModeChoice
        switch entry.item {
        case .viewLite, .viewAdvanced:
            checked(entry)
                .disabled(locked)
        case .compact:
            checked(entry)
        case .settings:
            Button(Self.title(entry)) { viewModel.performHeaderMenu(entry.item) }
        case .routing:
            Button(entry.title) {
                // Let the menu finish closing, then open the routing popover on the same button.
                DispatchQueue.main.async { showRouting = true }
            }
        case .learn:
            Button(entry.title) { viewModel.performHeaderMenu(entry.item) }
                .disabled(locked)
        }
    }

    private func checked(_ entry: HeaderMenuEntry) -> some View {
        Toggle(Self.title(entry), isOn: Binding(
            get: { entry.isChecked },
            set: { _ in
                // The first-launch choice sets the mode itself (with the Lite defaults); never bypass it.
                if entry.item == .viewLite || entry.item == .viewAdvanced, viewModel.needsInterfaceModeChoice { return }
                viewModel.performHeaderMenu(entry.item)
            }
        ))
    }

    /// The row title with its shortcut hint ("Lite   ⌘1"), text only.
    static func title(_ entry: HeaderMenuEntry) -> String {
        guard let shortcut = entry.shortcut, !shortcut.isEmpty else { return entry.title }
        return "\(entry.title)   \(shortcut)"
    }
}

// MARK: - The bar

/// The header both consoles share: Lyra, AI DJ, the strip, master, (Record,) Cast and ⋯.
@MainActor
struct HeaderBar: View {
    @ObservedObject var viewModel: StudioViewModel
    var isNarrow: Bool
    /// Record is an Advanced control; Lite's header leaves it out as before.
    var showsRecord: Bool

    var body: some View {
        HStack(spacing: CGFloat(HeaderLayoutMetrics.spacing)) {
            HeaderLyraMark()
            HeaderAIDJKey(viewModel: viewModel, merge: viewModel.aiDJMerge, isNarrow: isNarrow)
            HeaderStatusStripView(viewModel: viewModel, status: viewModel.headerStatus, transition: viewModel.transitionVisual)
                .frame(minWidth: CGFloat(HeaderLayoutMetrics.stripMinWidth))
                .layoutPriority(-1)
            HeaderMasterBlock(viewModel: viewModel, isNarrow: isNarrow)
            if showsRecord {
                HeaderRecordKey(
                    telemetry: viewModel.telemetry,
                    isRecording: viewModel.isRecording,
                    action: { viewModel.toggleRecording() }
                )
            }
            TopBarCastButtonHost(viewModel: viewModel, castManager: viewModel.castManager)
            HeaderMenuButton(viewModel: viewModel, status: viewModel.headerStatus)
        }
        .padding(.horizontal, CGFloat(HeaderLayoutMetrics.sidePadding))
        .frame(height: CGFloat(HeaderLayoutMetrics.height))
        .hardwarePanel(tint: nil, cornerRadius: 20, glowIntensity: 0.08)
    }
}
