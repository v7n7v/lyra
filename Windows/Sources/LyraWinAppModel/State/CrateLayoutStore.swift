import Foundation
import LyraCore

// Mac: Views/Crate/CratePaneHeader.swift (`CrateLayoutStore`, the slot <-> page bridge) and
// Views/Crate/CrateStreamingSource.swift (the layout bookkeeping). The web views themselves are the Windows helper's
// (WebView2); this is the persisted layout of the Streaming crate and the rules that keep it aligned with the
// service the sidebar shows.

/// The shared, persisted layout of the Streaming crate (the inline crate and the full-height crate read the same
/// store, so both show the same panes).
///
/// Mac: a `shared` singleton over `UserDefaults.standard`; here each view model owns one over its own preferences.
@MainActor
public final class CrateLayoutStore: ObservableObject {
    @Published public private(set) var layouts: LibraryCrateLayouts
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        self.layouts = LibraryCrateLayouts.load(from: defaults)
    }

    /// All streaming services share ONE crate (the single Streaming tab); its layout is kept under the YouTube Music
    /// key, the one service that is always enabled. `tab` is accepted for older callers.
    public static let sharedKey: StreamingService = .youtubeMusic

    /// The valid layout of the Streaming crate.
    public func layout(for tab: StreamingService, enabled: [StreamingService]) -> CrateLayout {
        layouts.layout(for: Self.sharedKey, enabled: enabled)
    }

    /// Applies an edit to the Streaming crate's layout and persists it.
    public func update(tab: StreamingService, enabled: [StreamingService], _ edit: (CrateLayout) -> CrateLayout) {
        let current = layout(for: tab, enabled: enabled)
        let next = edit(current).normalized(tab: Self.sharedKey, enabled: enabled)
        guard next != current else { return }
        layouts = layouts.with(next, for: Self.sharedKey)
        layouts.save(to: defaults)
    }

    /// Makes sure a sign-in page that is about to load into `slot` is on screen in `tab`'s crate.
    public func reveal(_ slot: CratePaneSlot, tab: StreamingService, enabled: [StreamingService]) {
        update(tab: tab, enabled: enabled) { $0.revealing(slot, enabled: enabled) }
    }
}

extension StudioViewModel {
    /// "Single pane" is the default in the crate: the one-time switch from the old split default (the user's later
    /// choice is kept).
    public nonisolated static let cratePaneMigrationKey = "lyra.crateShell.singlePaneDefault1"

    /// The Streaming crate's layout for the enabled services.
    public var crateStreamingLayout: CrateLayout {
        crateLayoutStore.layout(for: CrateLayoutStore.sharedKey, enabled: settings.enabledServices)
    }

    /// The streaming source appeared: applies the one-time pane default, then aligns the panes with the service.
    public func crateStreamingSourceDidAppear(service: StreamingService) {
        migrateCratePaneDefault()
        alignCrateLayout(to: service)
    }

    /// The left pane shows the selected service; a right pane (two panes) shows the same service's other page.
    public func alignCrateLayout(to service: StreamingService) {
        let enabled = settings.enabledServices
        guard enabled.contains(service) else { return }
        crateLayoutStore.update(tab: CrateLayoutStore.sharedKey, enabled: enabled) { current in
            var next = current
            if next.left.service != service { next = next.settingService(service, on: .left, enabled: enabled) }
            if next.right.service != service { next = next.settingService(service, on: .right, enabled: enabled) }
            return next
        }
    }

    /// The new one-pane default only applies when the layout was never saved: a stored layout is the user's own choice
    /// (and the Lite crate shares it), so it is left alone.
    public func migrateCratePaneDefault() {
        guard !defaults.bool(forKey: Self.cratePaneMigrationKey) else { return }
        defaults.set(true, forKey: Self.cratePaneMigrationKey)
        guard crateLayoutStore.layouts.stored[CrateLayoutStore.sharedKey] == nil else { return }
        let enabled = settings.enabledServices
        crateLayoutStore.update(tab: CrateLayoutStore.sharedKey, enabled: enabled) { $0.settingMode(.leftOnly) }
    }

    /// Leaving a site (another source, or the crate collapsing) copies its login to both decks, like the old crate's
    /// "Done" did: the slots whose login the host should sync (the host runs `syncLogin` for each).
    public var crateSlotsToSyncLogin: [CratePaneSlot] {
        let current = crateStreamingLayout
        return current.visibleServices.compactMap { shown in
            current.visibleSide(showing: shown).map { current.slot($0) }
        }
    }
}
