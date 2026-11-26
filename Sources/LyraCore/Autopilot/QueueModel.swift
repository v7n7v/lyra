import Foundation
import Combine

// OWNER: Phase B / B2. Public API frozen by the orchestrator; implementation is a stub.

/// The set list: an ordered queue of tracks the autopilot (or the user) plays through.
@MainActor
public final class QueueModel: ObservableObject {
    /// All items in set order, including ones already played this session.
    @Published public private(set) var items: [QueueItem] = []
    /// IDs of items played this session, in play order.
    @Published public private(set) var playedIDs: [UUID] = []

    /// `storageURL`: where the queue persists (nil = in memory only, used by tests).
    public init(storageURL: URL? = nil) {}

    /// Items not yet played, in set order.
    public var upcoming: [QueueItem] { [] }

    public func append(_ newItems: [QueueItem]) {}
    public func insert(_ newItems: [QueueItem], at index: Int) {}
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {}
    public func remove(ids: Set<UUID>) {}
    public func clear() {}
    public func setPinned(_ id: UUID, _ pinned: Bool) {}
    public func markPlayed(_ id: UUID) {}
    /// First unplayed item after `id` in set order (or the first unplayed item when `id` is nil).
    public func nextItem(after id: UUID?) -> QueueItem? { nil }
    /// Reorders the upcoming (unplayed) items with `SetPlanner.smartOrder`, keeping pinned items in place.
    public func smartOrder(using analysis: AutopilotAnalysisProviding, arc: EnergyArc) async {}
}
