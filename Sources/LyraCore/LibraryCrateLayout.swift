import Foundation

// X1 / free crates: every Library crate tab (YouTube Music, Apple Music, Spotify) has two panes, and each
// pane may show ANY enabled service on its Browse or Search page. This file is the pure model: the layout
// of one crate tab, the rules that keep it valid, and the JSON persistence of all tabs' layouts.
//
// Rules (all implemented as pure functions and covered by LibraryCrateLayoutTests):
//  - A slot is (service, page). Any enabled service fits any slot, YouTube Music included.
//  - Both panes may show the same service (Browse + Search, as before), but never the same
//    (service, page): each (service, page) is exactly one web view, and a web view can only be in one
//    place at a time.
//  - COLLISION RULE: choosing, for one pane, the slot the other pane already shows swaps the panes' slots:
//    the other pane takes the slot this pane had. (For a page change on the same service that is exactly
//    "the panes swap pages".) The two slots are therefore always different afterwards.
//  - A pane showing a service that is no longer enabled falls back to the tab's default slot for that
//    side (its own service, left Browse, right Search); if that service is gone too, to YouTube Music.
//  - Decoding anything unreadable, or a layout naming an unknown service, falls back to the defaults.

/// Which page of a service a pane shows. Browse is the library / home page, Search the search page.
public enum CratePage: String, Codable, Sendable, CaseIterable, Equatable {
    case browse
    case search

    public var other: CratePage { self == .browse ? .search : .browse }

    public var displayName: String { self == .browse ? "Library" : "Search" }
}

/// Which side of the crate a pane sits on.
public enum CrateSide: String, Codable, Sendable, CaseIterable, Equatable {
    case left
    case right

    public var other: CrateSide { self == .left ? .right : .left }
}

/// Split (both panes), or one pane filling the crate.
public enum CrateLayoutMode: String, Codable, Sendable, CaseIterable, Equatable {
    case split
    case leftOnly
    case rightOnly
}

/// What one pane shows: one page of one service. Each (service, page) is one web view.
public struct CratePaneSlot: Codable, Sendable, Hashable {
    public var service: StreamingService
    public var page: CratePage

    public init(service: StreamingService, page: CratePage) {
        self.service = service
        self.page = page
    }
}

/// The layout of one crate tab.
public struct CrateLayout: Codable, Sendable, Equatable {
    public var mode: CrateLayoutMode
    public var left: CratePaneSlot
    public var right: CratePaneSlot

    public init(mode: CrateLayoutMode, left: CratePaneSlot, right: CratePaneSlot) {
        self.mode = mode
        self.left = left
        self.right = right
    }

    // MARK: Defaults

    /// The tab's default slot for a side: its own service, left Browse, right Search (today's behaviour).
    public static func defaultSlot(for tab: StreamingService, side: CrateSide) -> CratePaneSlot {
        CratePaneSlot(service: tab, page: side == .left ? .browse : .search)
    }

    /// Today's behaviour for a tab: split, its own service, Browse on the left, Search on the right.
    public static func defaultLayout(for tab: StreamingService) -> CrateLayout {
        CrateLayout(mode: .split, left: defaultSlot(for: tab, side: .left), right: defaultSlot(for: tab, side: .right))
    }

    // MARK: Reading

    public func slot(_ side: CrateSide) -> CratePaneSlot { side == .left ? left : right }

    /// The panes that are on screen, left to right.
    public var visibleSides: [CrateSide] {
        switch mode {
        case .split: return [.left, .right]
        case .leftOnly: return [.left]
        case .rightOnly: return [.right]
        }
    }

    public var visibleSlots: [CratePaneSlot] { visibleSides.map(slot) }

    /// The distinct services on screen, in pane order (drives the account controls).
    public var visibleServices: [StreamingService] {
        var seen: [StreamingService] = []
        for slot in visibleSlots where !seen.contains(slot.service) { seen.append(slot.service) }
        return seen
    }

    /// The visible side showing `slot`, if any.
    public func visibleSide(showing slot: CratePaneSlot) -> CrateSide? {
        visibleSides.first { self.slot($0) == slot }
    }

    /// The visible side showing any page of `service`, if any (left first).
    public func visibleSide(showing service: StreamingService) -> CrateSide? {
        visibleSides.first { slot($0).service == service }
    }

    // MARK: Validation

    /// The layout made valid for `tab` and the currently `enabled` services: a pane on a disabled service
    /// falls back to the tab's default slot (or YouTube Music's when the tab's own service is gone too),
    /// and the two panes never show the same slot (a collision is resolved like a swap: the right pane
    /// moves to the other page of its service).
    public func normalized(tab: StreamingService, enabled: [StreamingService]) -> CrateLayout {
        var result = self
        for side in CrateSide.allCases where !enabled.contains(result.slot(side).service) {
            var fallback = Self.defaultSlot(for: tab, side: side)
            if !enabled.contains(fallback.service) {
                fallback = Self.defaultSlot(for: .youtubeMusic, side: side)
            }
            result.set(fallback, on: side)
        }
        if result.left == result.right {
            result.right.page = result.left.page.other
        }
        return result
    }

    // MARK: Editing (each returns the new valid layout; `enabled` bounds the services)

    /// Changes the layout mode only.
    public func settingMode(_ mode: CrateLayoutMode) -> CrateLayout {
        var result = self
        result.mode = mode
        return result
    }

    /// Makes `side` show `slot`. Ignored when the slot's service is not enabled. When the other pane
    /// already shows `slot`, the panes swap slots (the other pane takes what this pane showed).
    public func setting(_ slot: CratePaneSlot, on side: CrateSide, enabled: [StreamingService]) -> CrateLayout {
        guard enabled.contains(slot.service) else { return self }
        var result = self
        let previous = result.slot(side)
        if result.slot(side.other) == slot {
            result.set(previous, on: side.other)
        }
        result.set(slot, on: side)
        return result
    }

    /// Changes only the service of `side`, keeping its page.
    public func settingService(_ service: StreamingService, on side: CrateSide, enabled: [StreamingService]) -> CrateLayout {
        setting(CratePaneSlot(service: service, page: slot(side).page), on: side, enabled: enabled)
    }

    /// Changes only the page of `side`, keeping its service.
    public func settingPage(_ page: CratePage, on side: CrateSide, enabled: [StreamingService]) -> CrateLayout {
        setting(CratePaneSlot(service: slot(side).service, page: page), on: side, enabled: enabled)
    }

    /// Makes sure `slot` is on screen (a sign-in has to load into a visible web view). Already visible:
    /// unchanged. Otherwise a visible pane already on that service switches page, else the first visible
    /// pane takes the slot. Ignored when the service is not enabled.
    public func revealing(_ slot: CratePaneSlot, enabled: [StreamingService]) -> CrateLayout {
        guard enabled.contains(slot.service), visibleSide(showing: slot) == nil else { return self }
        let side = visibleSide(showing: slot.service) ?? visibleSides[0]
        return setting(slot, on: side, enabled: enabled)
    }

    // MARK: Labels

    /// Segment labels for (Split, left only, right only). Panes are labelled by page ("Library",
    /// "Search"); when both panes would read the same, by service name instead.
    public func modeLabels() -> (split: String, left: String, right: String) {
        func serviceShort(_ service: StreamingService) -> String {
            switch service {
            case .youtubeMusic: return "YouTube"
            case .appleMusic: return "Apple"
            case .spotify: return "Spotify"
            }
        }
        if left.page != right.page {
            return ("Split", left.page.displayName, right.page.displayName)
        }
        if left.service != right.service {
            return ("Split", serviceShort(left.service), serviceShort(right.service))
        }
        return ("Split", "Left", "Right")
    }

    private mutating func set(_ slot: CratePaneSlot, on side: CrateSide) {
        if side == .left { left = slot } else { right = slot }
    }
}

/// The layouts of all crate tabs, persisted as one JSON blob in UserDefaults.
public struct LibraryCrateLayouts: Sendable, Equatable {
    /// UserDefaults key holding the JSON.
    public static let defaultsKey = "lyra.libraryCrateLayouts"

    /// Only tabs the user changed are stored; every other tab uses its default.
    public private(set) var stored: [StreamingService: CrateLayout]

    public init(stored: [StreamingService: CrateLayout] = [:]) {
        self.stored = stored
    }

    /// The valid layout of `tab` given the enabled services (default when never changed).
    public func layout(for tab: StreamingService, enabled: [StreamingService]) -> CrateLayout {
        (stored[tab] ?? CrateLayout.defaultLayout(for: tab)).normalized(tab: tab, enabled: enabled)
    }

    /// Stores `layout` for `tab`.
    public func with(_ layout: CrateLayout, for tab: StreamingService) -> LibraryCrateLayouts {
        var copy = self
        copy.stored[tab] = layout
        return copy
    }

    // MARK: JSON

    /// Keyed by the tab's service raw value so the file stays readable and tolerant.
    public func encoded() -> Data? {
        let dict = Dictionary(uniqueKeysWithValues: stored.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(dict)
    }

    /// Anything unreadable gives the defaults; a layout that names an unknown service (or an unknown
    /// tab) is dropped on its own, so one bad entry never costs the others.
    public static func decoded(from data: Data?) -> LibraryCrateLayouts {
        guard let data,
              let raw = try? JSONDecoder().decode([String: LossyLayout].self, from: data) else {
            return LibraryCrateLayouts()
        }
        var stored: [StreamingService: CrateLayout] = [:]
        for (key, lossy) in raw {
            guard let tab = StreamingService(rawValue: key), let layout = lossy.layout else { continue }
            stored[tab] = layout
        }
        return LibraryCrateLayouts(stored: stored)
    }

    /// Decodes a layout without failing the whole dictionary when this one entry is damaged.
    private struct LossyLayout: Decodable {
        let layout: CrateLayout?
        init(from decoder: Decoder) throws {
            layout = try? CrateLayout(from: decoder)
        }
    }

    public static func load(from defaults: UserDefaults = .standard) -> LibraryCrateLayouts {
        decoded(from: defaults.data(forKey: defaultsKey))
    }

    public func save(to defaults: UserDefaults = .standard) {
        if stored.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = encoded() {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
