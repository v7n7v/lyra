import Foundation
import LyraCore

// The two Combine operators the view model uses that LyraCore's CombineCompat does not ship
// (`map`, `removeDuplicates`), written against its `Publisher` protocol.

struct MapPublisher<Upstream: Publisher, Output>: Publisher {
    let upstream: Upstream
    let transform: (Upstream.Output) -> Output

    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let transform = transform
        return upstream.attach { receive(transform($0)) }
    }
}

struct RemoveDuplicatesPublisher<Upstream: Publisher>: Publisher where Upstream.Output: Equatable {
    typealias Output = Upstream.Output
    let upstream: Upstream

    private final class Last: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Output?
        /// True when `new` differs from the previous value (and records it).
        func changed(to new: Output) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if let value, value == new { return false }
            value = new
            return true
        }
    }

    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let last = Last()
        return upstream.attach { value in
            if last.changed(to: value) { receive(value) }
        }
    }
}

extension Publisher {
    func map<T>(_ transform: @escaping (Output) -> T) -> MapPublisher<Self, T> {
        MapPublisher(upstream: self, transform: transform)
    }
}

extension Publisher where Output: Equatable {
    func removeDuplicates() -> RemoveDuplicatesPublisher<Self> {
        RemoveDuplicatesPublisher(upstream: self)
    }
}

// MARK: - withAnimation

/// SwiftUI's `withAnimation` has no meaning in a UI-agnostic model: the state change just happens (the host
/// animates on its own). These shims keep the Mac call sites unchanged.
struct LyraAnimation {
    static func spring(response: Double = 0.5, dampingFraction: Double = 0.825) -> LyraAnimation { LyraAnimation() }
    static var `default`: LyraAnimation { LyraAnimation() }
}

@inline(__always)
func withAnimation<Result>(_ animation: LyraAnimation? = .default, _ body: () throws -> Result) rethrows -> Result {
    try body()
}
