import Foundation
import LyraCore
import LyraWinAudio

// The non-drawing half of the consoles' root views and the header on the Mac, so the Windows UI asks the model.
//   Views/MainConsoleView.swift          (the layout, the stage layout, the launch state, the followers)
//   Views/LiteConsoleView.swift          (the Lite layout and the same launch state / followers)
//   Views/CompactCollapsedRegion.swift   (`CompactConsoleRole` and where each part sits)
//   AIDJ/AIDJLiveStrip.swift             (`AIDJStripDock` / `AIDJCollapsedStripSlot`: when the strip shows)
//   Views/ConsoleShortcutButtons.swift   (the keyboard shortcuts and their gating)
//   Views/Header/TopBarControls.swift    (the AI DJ key, the ⋯ menu rows and their first-launch lock)

// MARK: - MainConsoleView.swift / LiteConsoleView.swift

extension StudioViewModel {
    /// Compact as the user's own choice: only that hides the waveforms. Compact never switches on by itself any more
    /// (`windowHeightChanged`); short windows get the compact stage. The automatic check stays as a guard for a
    /// Compact that an older build switched on by itself.
    public var userChoseCompact: Bool {
        isCompactMode && !headerStatus.isCompactAutomatic
    }

    /// The Advanced console's layout for a window of this size (what the console shows, never the stored request).
    public func advancedConsoleLayout(width: Double, height: Double) -> CrateShellLayout {
        CrateShellLayout.make(requested: crateBrowseState, width: width, height: height, isCompactMode: userChoseCompact)
    }

    /// The Lite console's layout (it has no stage, and Browse and Full are both its open crate).
    public func liteConsoleLayout() -> LiteCrateLayout {
        LiteCrateLayout.make(requested: crateBrowseState)
    }

    /// The waveform stage's layout for a crate layout's stage choice.
    public nonisolated static func waveformStageLayout(for stage: CrateStageChoice) -> WaveformStageLayout {
        switch stage {
        case .hidden, .standard: return .standard
        case .compact: return .compact
        case .expanded: return .expanded
        case .overviewsOnly: return .overviewsOnly
        }
    }

    /// The console starts with the crate collapsed (the decks are the instrument); applied once per launch, by the
    /// first console that appears (either one).
    public func applyConsoleLaunchState() {
        guard !crateShell.launchStateApplied else { return }
        crateShell.launchStateApplied = true
        if crateBrowseState == .browse { crateBrowseState = .collapsed }
    }

    /// Windows only, called by the app host right after `applyConsoleLaunchState`: a brand-new install (no songs,
    /// nothing queued or played) opens the crate, because its empty state is what tells the user how to get music in
    /// (add files, add a folder, sign in to YouTube Music). Everyone else keeps the collapsed launch state.
    public func openCrateForBrandNewInstall() {
        guard isBrandNewInstall, crateBrowseState == .collapsed else { return }
        crateBrowseState = .browse
    }

    /// No songs in the library, nothing queued, nothing ever played.
    var isBrandNewInstall: Bool {
        trackLibrary.index.count == 0 && queue.items.isEmpty && history.isEmpty
    }

    /// The menu's "Hide Library" only writes `isLibraryExpanded`: in Full that has to collapse the crate too. The
    /// console calls this when `isLibraryExpanded` changes.
    public func libraryExpandedDidChange(_ expanded: Bool) {
        if !expanded, showFullLibrarySheet { withCrateRegionSwap { collapseCrate() } }
    }

    /// The "YouTube Music Sign-In Studio" menu command opens the full crate on the site it names. The console calls
    /// this when `showFullLibrarySheet` changes.
    public func fullLibrarySheetDidChange(_ isFull: Bool) {
        guard isFull else { return }
        let shell = crateShell
        if shell.fullRequestedFromShell {
            shell.fullRequestedFromShell = false
        } else if let service = selectedLibraryTab.streamingService, shell.source.streamingService == nil {
            shell.select(.streaming(service))
        }
    }

    /// A write to the old tab from outside (the menu's Show Queue, a lesson, adding a service) moves the crate. The
    /// console calls this for each `crateTabChanges` value.
    public func libraryTabDidChange(_ tab: LibraryTab) { crateShellFollowsLibraryTab(tab) }
}

// MARK: - CompactCollapsedRegion.swift

/// The parts of the collapsed console on a short window.
public enum CompactConsoleRole: Sendable { case stage, decks, strip, dock }

/// Where each part of the compact collapsed region sits (Mac: `CompactConsoleLayout.placeSubviews`). The stage is at
/// the top with the room the others leave, the decks under it, the crate strip at the bottom with the live strip just
/// above it.
public enum CompactConsolePlacement {
    public struct Frame: Equatable, Sendable {
        public var y: Double
        public var height: Double
    }

    /// `deckRowHeight` and `dockHeight` are the parts' own heights at the region's width. `setActive` adds the slim
    /// live strip (`AIDJStripModel.slimStripHeight`).
    public static func place(regionHeight: Double, deckRowHeight: Double, dockHeight: Double,
                             setActive: Bool) -> [CompactConsoleRole: Frame] {
        let strip: Double? = setActive ? AIDJStripModel.slimStripHeight : nil
        let plan = CrateShellLayout.compactPlan(regionHeight: regionHeight, deckRowHeight: deckRowHeight,
                                                dockHeight: dockHeight, stripHeight: strip)
        var frames: [CompactConsoleRole: Frame] = [
            .stage: Frame(y: 0, height: plan.stageHeight),
            .decks: Frame(y: plan.decksY, height: deckRowHeight),
            .dock: Frame(y: plan.dockY, height: dockHeight),
        ]
        if let strip { frames[.strip] = Frame(y: plan.stripY ?? plan.dockY, height: strip) }
        return frames
    }

    /// The region's height with no height proposed: the decks, the strip and the crate strip with their gaps
    /// (no stage).
    public static func idealHeight(deckRowHeight: Double, dockHeight: Double, setActive: Bool) -> Double {
        let below = setActive
            ? CrateShellLayout.compactStripTopGap + AIDJStripModel.slimStripHeight + AIDJStripModel.stripGap
            : CrateShellLayout.compactDockGap
        return deckRowHeight + below + dockHeight
    }
}

// MARK: - AIDJLiveStrip.swift placement

extension StudioViewModel {
    /// The live strip's height in the slim style (Mac: `AIDJLiveStrip.slimHeight`).
    public nonisolated static let aiDJLiveStripSlimHeight: Double = AIDJStripModel.slimStripHeight

    /// `AIDJStripDock`: the slim strip above the crate while a set is active, when the region can hold it plus the
    /// crate's floor.
    public func aiDJStripShowsAboveCrate(regionHeight: Double, isCrateExpanded: Bool) -> Bool {
        AIDJStripModel.showsStripAboveCrate(regionHeight: regionHeight, setActive: aiDJSession.isActive,
                                            crateOpen: isCrateExpanded)
    }

    /// `AIDJCollapsedStripSlot`: the strip sits in the gap above the collapsed dock when the gap has room; a short
    /// window keeps the plain gap.
    public func aiDJCollapsedSlotShowsStrip(gapHeight: Double) -> Bool {
        aiDJSession.isActive && gapHeight >= Self.aiDJLiveStripSlimHeight + 4
    }
}

// MARK: - ConsoleShortcutButtons.swift

/// The console's keyboard shortcuts (Mac: the hidden buttons of `ConsoleShortcutButtons`).
public enum ConsoleShortcut: Sendable, Equatable, CaseIterable {
    /// Space: play / pause deck A.
    case playPauseA
    /// Shift+Space: play / pause deck B.
    case playPauseB
    /// `[`: crossfader left.
    case nudgeLeft
    /// `]`: crossfader right.
    case nudgeRight
    /// ⌘R.
    case toggleRecording
    /// ⌘L.
    case toggleLibrary
    /// ⌘K (Advanced only).
    case openSearchK
    /// ⌘F (Advanced only).
    case openSearchF
    /// ⇧⌘M.
    case mixNow
    /// Esc.
    case escape
    /// ⌘,.
    case settings

    /// The song table's key this one yields to while the table has focus.
    var tableKey: CrateTableConsoleKey? {
        switch self {
        case .playPauseA: return .space
        case .playPauseB: return .shiftSpace
        case .nudgeLeft: return .nudgeLeft
        case .nudgeRight: return .nudgeRight
        default: return nil
        }
    }

    /// Transport keys are only live while the decks are on screen.
    var isTransport: Bool { tableKey != nil }
}

/// What the Windows host knows about the keyboard focus when a shortcut arrives.
public struct ConsoleShortcutContext: Sendable {
    /// Lite: the full crate sheet hides the decks, so the transport keys stay off while it is open (and ⌘L toggles
    /// `isLibraryExpanded`). The Advanced console keeps its transport keys in the open crate.
    public var blocksTransportInFull: Bool
    /// A text field (or an editable web page) has the keyboard: it keeps its keys (Mac: `isTypingInTextInput`).
    public var isTypingInTextInput: Bool
    /// A streaming site's page has the keyboard: its own Esc is not the console's.
    public var isWebViewFocused: Bool

    public init(blocksTransportInFull: Bool, isTypingInTextInput: Bool = false, isWebViewFocused: Bool = false) {
        self.blocksTransportInFull = blocksTransportInFull
        self.isTypingInTextInput = isTypingInTextInput
        self.isWebViewFocused = isWebViewFocused
    }
}

extension StudioViewModel {
    /// Whether the shortcut exists at all right now (the Mac only builds the hidden buttons that apply).
    public func isConsoleShortcutAvailable(_ shortcut: ConsoleShortcut, blocksTransportInFull: Bool) -> Bool {
        // The first-launch choice owns the keyboard until the user picks a mode.
        if needsInterfaceModeChoice { return false }
        if shortcut.isTransport { return !(blocksTransportInFull && showFullLibrarySheet) }
        switch shortcut {
        case .openSearchK, .openSearchF: return !blocksTransportInFull
        default: return true
        }
    }

    /// Runs a shortcut. Returns true when the key was used (the host swallows it).
    @discardableResult
    public func performConsoleShortcut(_ shortcut: ConsoleShortcut, context: ConsoleShortcutContext) -> Bool {
        guard isConsoleShortcutAvailable(shortcut, blocksTransportInFull: context.blocksTransportInFull) else { return false }
        switch shortcut {
        case .playPauseA, .playPauseB, .nudgeLeft, .nudgeRight:
            guard !context.isTypingInTextInput, let key = shortcut.tableKey, !CrateTableKeyFocus.route(key),
                  isActionAllowed(shortcut == .nudgeLeft || shortcut == .nudgeRight ? .crossfaderNudge : .playPause)
            else { return true }
            switch shortcut {
            case .playPauseA: togglePlayPause(.a)
            case .playPauseB: togglePlayPause(.b)
            case .nudgeLeft: nudgeCrossfader(delta: -0.08)
            default: nudgeCrossfader(delta: 0.08)
            }
        case .toggleRecording:
            guard isActionAllowed(.recording) else { return true }
            toggleRecording()
        case .toggleLibrary:
            guard isActionAllowed(.library) else { return true }
            if context.blocksTransportInFull {
                isLibraryExpanded.toggle()
            } else {
                // Advanced: ⌘L opens the crate (Browse) or collapses it from any height, never animating layout.
                withCrateRegionSwap { crateBrowseState = crateBrowseState == .collapsed ? .browse : .collapsed }
            }
        case .openSearchK, .openSearchF:
            guard isActionAllowed(.library) else { return true }
            withCrateRegionSwap { openCrateSearch() }
        case .mixNow:
            guard isActionAllowed(.mixNow) else { return true }
            mixNow()
        case .escape:
            performConsoleEscape(context: context)
        case .settings:
            showSettings.toggle()
        }
        return true
    }

    /// Esc, in the Mac's order: the tour offer, then Learn Lyra, then the crate (Lite: the full crate sheet).
    private func performConsoleEscape(context: ConsoleShortcutContext) {
        if tourOffer.isVisible {
            tourOffer.decline()
            return
        }
        switch tutorial.state {
        case .running, .finished:
            tutorial.stopDemo()
            tutorial.exit()
            return
        case .idle, .picker:
            break
        }
        if context.blocksTransportInFull {
            // Lite: Esc closes the full crate sheet, as it always did.
            if showFullLibrarySheet { showFullLibrarySheet = false }
        } else if CrateSearchFocus.isNaming {
            // A crate name is being typed in the sidebar: Esc cancels that, not the crate.
            CrateSearchFocus.requestCancelNaming()
        } else if CrateSearchFocus.isFocused, !crateShell.searchText.isEmpty {
            // The search field has the keyboard and text in it: Esc clears the search first.
            crateShell.searchText = ""
        } else if crateBrowseState != .collapsed, !context.isWebViewFocused {
            // Advanced: Esc collapses the crate (a streaming page that has the keyboard keeps its own Esc).
            withCrateRegionSwap { collapseCrate() }
        }
    }
}

// MARK: - TopBarControls.swift

/// The header AI DJ key's lamp (Mac: `HeaderAIDJKey.lamp(for:)`): dark green when off, then green (the AI answers),
/// amber (working without it) or red (failed). The UI maps the colour to its LED palette.
public struct HeaderAIDJLamp: Equatable, Sendable {
    public enum Colour: Sendable { case green, amber, red }
    public var colour: Colour
    public var isLit: Bool

    public static func make(for led: AIDJKeyStatus.LED) -> HeaderAIDJLamp {
        switch led {
        case .off: return HeaderAIDJLamp(colour: .green, isLit: false)
        case .green: return HeaderAIDJLamp(colour: .green, isLit: true)
        case .amber: return HeaderAIDJLamp(colour: .amber, isLit: true)
        case .red: return HeaderAIDJLamp(colour: .red, isLit: true)
        }
    }
}

extension StudioViewModel {
    /// The ⋯ menu row title with its shortcut hint ("Lite   ⌘1"), text only. The rows show the hint but register no
    /// key equivalent: the main menu owns those keys, so each runs once and obeys the first-launch lock.
    public nonisolated static func headerMenuTitle(_ entry: HeaderMenuEntry) -> String {
        guard let shortcut = entry.shortcut, !shortcut.isEmpty else { return entry.title }
        return "\(entry.title)   \(shortcut)"
    }

    /// Whether a ⋯ menu row can be used: the first-launch Lite / Advanced choice locks the view rows and Learn Lyra.
    public func isHeaderMenuItemEnabled(_ item: HeaderMenuItem) -> Bool {
        switch item {
        case .viewLite, .viewAdvanced, .learn: return !needsInterfaceModeChoice
        case .compact, .settings, .routing: return true
        }
    }

    /// A tap on a ⋯ menu row. The first-launch choice sets the mode itself (with the Lite defaults); a view row never
    /// bypasses it. Returns false for rows the header presents itself (Routing opens a popover).
    @discardableResult
    public func chooseHeaderMenuItem(_ item: HeaderMenuItem) -> Bool {
        if item == .viewLite || item == .viewAdvanced, needsInterfaceModeChoice { return true }
        if item == .learn, needsInterfaceModeChoice { return true }
        return performHeaderMenu(item)
    }

    /// The header AI DJ key's lamp for the current key status.
    public var headerAIDJLamp: HeaderAIDJLamp { HeaderAIDJLamp.make(for: aiDJMerge.keyStatus.led) }

    /// The header AI DJ key's subtitle and help.
    public var headerAIDJKeyCopy: (subtitle: String, help: String) {
        let status = aiDJMerge.keyStatus
        return (HeaderAIDJKeyCopy.subtitle(for: status), HeaderAIDJKeyCopy.help(for: status))
    }
}
