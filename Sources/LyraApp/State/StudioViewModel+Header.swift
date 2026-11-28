import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2). The view-model side of the header (plan §4 Header): the centre strip's
// transient message, the ⋯ menu entries and actions.
// FROZEN: `HeaderStatusModel`, `headerStatusStrip`, `headerMenuEntries`, `performHeaderMenu(_:)`.
// Scaffold placeholders forward to today's actions; the current top bar does not use them yet.

/// Header state (U2 adds members here, never in StudioViewModel.swift).
@MainActor
public final class HeaderStatusModel: ObservableObject {
    /// The status message shown in the centre strip and until when.
    @Published public internal(set) var message: String?
    @Published public internal(set) var messageUntil: Date?

    public init() {}
}

extension StudioViewModel {
    /// The centre strip: `A <title> ▸ <title> B`, the mix progress, or a short message.
    public var headerStatusStrip: HeaderStatusStrip {
        HeaderStatusStrip.make(
            deckATitle: deckA.track?.title ?? "",
            deckBTitle: deckB.track?.title ?? "",
            liveDeck: onAirDeckForKeys,
            mixProgress: nil,
            message: headerStatus.message,
            messageUntil: headerStatus.messageUntil
        )
    }

    /// The ⋯ menu rows.
    public var headerMenuEntries: [HeaderMenuEntry] {
        HeaderMenuModel.entries(mode: interfaceMode, isCompact: isCompactMode)
    }

    /// Runs a ⋯ menu item. Returns false for items the header view presents itself (Routing opens a popover).
    @discardableResult
    public func performHeaderMenu(_ item: HeaderMenuItem) -> Bool {
        switch item {
        case .viewLite: setInterfaceMode(.lite)
        case .viewAdvanced: setInterfaceMode(.advanced)
        case .compact: isCompactMode.toggle()
        case .settings: showSettings = true
        case .learn: TutorialEntry.openPicker(self)
        case .routing: return false
        }
        return true
    }
}
