import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// Turns the model's `objectWillChange` signals (which fire BEFORE the value changes, on whichever thread mutated)
/// into one coalesced call on the main queue after the change has landed. The Mac views get the same effect from
/// SwiftUI's `@ObservedObject` redraw; here a view calls `watch(_:)` for each store it reads and rebuilds its plain-data
/// inputs in `onChange`, at most once per main-queue turn however many publishes arrived (the decks publish at 30 Hz).
@MainActor
public final class ModelChangeObserver {
    private var tokens: [AnyCancellable] = []
    private let gate = ChangeGate()
    public var onChange: (@MainActor () -> Void)?

    public nonisolated init(onChange: (@MainActor () -> Void)? = nil) { self.onChange = onChange }

    /// Calls `onChange` (coalesced) whenever `object` is about to change.
    public func watch<O: ObservableObject>(_ object: O) {
        let gate = gate
        tokens.append(object.objectWillChange.sink { [weak self] _ in
            guard gate.arm() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    gate.disarm()
                    self?.onChange?()
                }
            }
        })
    }

    public func stop() { tokens.removeAll() }

    /// True while a coalesced call is waiting on the main queue.
    public var isPending: Bool { gate.isArmed }

    /// Lock-protected "a call is already queued" flag (publishers may fire on any thread).
    private final class ChangeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var armed = false
        func arm() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if armed { return false }
            armed = true
            return true
        }
        func disarm() { lock.lock(); armed = false; lock.unlock() }
        var isArmed: Bool { lock.lock(); defer { lock.unlock() }; return armed }
    }
}
