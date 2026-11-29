import Foundation
import LyraCore

// The operators the overhaul's crate shell, AI DJ merge, waveform stage and tutorial code use on top of the ones in
// PublisherOperators.swift: `AnyPublisher` / `eraseToAnyPublisher`, `share`, `filter`, `merge(with:)`,
// `combineLatest`, `debounce`, `throttle`. Time based operators take a `DispatchQueue` (the Mac code always passes
// `DispatchQueue.main`) and deliver on it.

/// Stands in for `DispatchQueue.SchedulerTimeType.Stride`: `.seconds(1)`, `.milliseconds(150)`.
struct LyraInterval {
    var seconds: Double
    static func seconds(_ value: Int) -> LyraInterval { LyraInterval(seconds: Double(value)) }
    static func seconds(_ value: Double) -> LyraInterval { LyraInterval(seconds: value) }
    static func milliseconds(_ value: Int) -> LyraInterval { LyraInterval(seconds: Double(value) / 1000) }
}

/// Type erasure (`Failure` is always `Never` in this code base).
public struct AnyPublisher<Output, Failure: Error>: Publisher {
    private let attachBody: (@escaping (Output) -> Void) -> AnyCancellable
    public init<P: Publisher>(_ publisher: P) where P.Output == Output {
        attachBody = { publisher.attach($0) }
    }
    public func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable { attachBody(receive) }
}

struct FilterPublisher<Upstream: Publisher>: Publisher {
    typealias Output = Upstream.Output
    let upstream: Upstream
    let isIncluded: (Output) -> Bool
    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let isIncluded = isIncluded
        return upstream.attach { if isIncluded($0) { receive($0) } }
    }
}

struct MergePublisher<A: Publisher, B: Publisher>: Publisher where A.Output == B.Output {
    typealias Output = A.Output
    let a: A
    let b: B
    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let first = a.attach(receive)
        let second = b.attach(receive)
        return AnyCancellable { first.cancel(); second.cancel() }
    }
}

struct CombineLatestPublisher<A: Publisher, B: Publisher>: Publisher {
    typealias Output = (A.Output, B.Output)
    let a: A
    let b: B

    private final class Latest: @unchecked Sendable {
        private let lock = NSLock()
        private var left: A.Output?
        private var right: B.Output?
        func setLeft(_ value: A.Output) -> (A.Output, B.Output)? {
            lock.lock(); defer { lock.unlock() }
            left = value
            if let left, let right { return (left, right) }
            return nil
        }
        func setRight(_ value: B.Output) -> (A.Output, B.Output)? {
            lock.lock(); defer { lock.unlock() }
            right = value
            if let left, let right { return (left, right) }
            return nil
        }
    }

    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let latest = Latest()
        let first = a.attach { if let pair = latest.setLeft($0) { receive(pair) } }
        let second = b.attach { if let pair = latest.setRight($0) { receive(pair) } }
        return AnyCancellable { first.cancel(); second.cancel() }
    }
}

/// Runs `work` after `seconds` on `queue`. For the main queue it is a main-actor task (the same way the rest of the
/// model waits, e.g. the transition visual): Windows has no Foundation run loop spinning on the main thread, and a
/// main-actor job is what the model's own closures expect to run in.
private func lyraSchedule(on queue: DispatchQueue, after seconds: Double, _ work: @escaping @Sendable () -> Void) {
    if queue === DispatchQueue.main {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            work()
        }
    } else {
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

/// Holds a value that is only ever touched on one queue, so it can cross a `@Sendable` boundary.
private final class QueueBound<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

struct DebouncePublisher<Upstream: Publisher>: Publisher {
    typealias Output = Upstream.Output
    let upstream: Upstream
    let interval: LyraInterval
    let queue: DispatchQueue

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var generation = 0
        private var cancelled = false
        func next() -> Int { lock.lock(); defer { lock.unlock() }; generation += 1; return generation }
        func isCurrent(_ g: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return !cancelled && g == generation }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let state = State()
        let queue = queue, interval = interval
        let deliver = QueueBound(receive)
        let token = upstream.attach { value in
            let g = state.next()
            let boxed = QueueBound(value)
            lyraSchedule(on: queue, after: interval.seconds) {
                if state.isCurrent(g) { deliver.value(boxed.value) }
            }
        }
        return AnyCancellable { state.cancel(); token.cancel() }
    }
}

struct ThrottlePublisher<Upstream: Publisher>: Publisher {
    typealias Output = Upstream.Output
    let upstream: Upstream
    let interval: LyraInterval
    let queue: DispatchQueue
    let latest: Bool

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var windowOpen = false
        private var pending: Output?
        private var cancelled = false
        /// True when `value` should be delivered now (it starts a window); else it is held (latest) or dropped.
        func offer(_ value: Output, keepLatest: Bool) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if cancelled { return false }
            if !windowOpen { windowOpen = true; return true }
            if keepLatest { pending = value }
            return false
        }
        /// The window ended: the held value (if any) to deliver now, which also starts a new window.
        func endWindow() -> Output? {
            lock.lock(); defer { lock.unlock() }
            if cancelled { return nil }
            if let held = pending { pending = nil; return held }
            windowOpen = false
            return nil
        }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        let state = State()
        let queue = queue, interval = interval, keepLatest = latest
        let deliver = QueueBound(receive)
        let token = upstream.attach { value in
            guard state.offer(value, keepLatest: keepLatest) else { return }
            deliver.value(value)
            Self.closeWindow(state, queue, interval, deliver)
        }
        return AnyCancellable { state.cancel(); token.cancel() }
    }

    private static func closeWindow(_ state: State, _ queue: DispatchQueue, _ interval: LyraInterval,
                                    _ deliver: QueueBound<(Output) -> Void>) {
        lyraSchedule(on: queue, after: interval.seconds) {
            if let held = state.endWindow() {
                deliver.value(held)
                closeWindow(state, queue, interval, deliver)
            }
        }
    }
}

extension Publisher {
    public func eraseToAnyPublisher() -> AnyPublisher<Output, Never> { AnyPublisher(self) }
    /// Subscribers each attach to the source on their own (the Windows shim has no multicast), which is what the
    /// call sites want: a `dropFirst()` upstream drops each new subscriber's replay.
    func share() -> Self { self }
    func filter(_ isIncluded: @escaping (Output) -> Bool) -> FilterPublisher<Self> {
        FilterPublisher(upstream: self, isIncluded: isIncluded)
    }
    func merge<P: Publisher>(with other: P) -> MergePublisher<Self, P> where P.Output == Output {
        MergePublisher(a: self, b: other)
    }
    /// `merge(with:_:...)` for two to six more publishers (Combine's multi argument overloads).
    func merge<P1: Publisher, P2: Publisher>(with p1: P1, _ p2: P2) -> AnyPublisher<Output, Never>
    where P1.Output == Output, P2.Output == Output {
        merge(with: p1).merge(with: p2).eraseToAnyPublisher()
    }
    func merge<P1: Publisher, P2: Publisher, P3: Publisher>(with p1: P1, _ p2: P2, _ p3: P3) -> AnyPublisher<Output, Never>
    where P1.Output == Output, P2.Output == Output, P3.Output == Output {
        merge(with: p1, p2).merge(with: p3).eraseToAnyPublisher()
    }
    func merge<P1: Publisher, P2: Publisher, P3: Publisher, P4: Publisher>(
        with p1: P1, _ p2: P2, _ p3: P3, _ p4: P4) -> AnyPublisher<Output, Never>
    where P1.Output == Output, P2.Output == Output, P3.Output == Output, P4.Output == Output {
        merge(with: p1, p2, p3).merge(with: p4).eraseToAnyPublisher()
    }
    func merge<P1: Publisher, P2: Publisher, P3: Publisher, P4: Publisher, P5: Publisher>(
        with p1: P1, _ p2: P2, _ p3: P3, _ p4: P4, _ p5: P5) -> AnyPublisher<Output, Never>
    where P1.Output == Output, P2.Output == Output, P3.Output == Output, P4.Output == Output, P5.Output == Output {
        merge(with: p1, p2, p3, p4).merge(with: p5).eraseToAnyPublisher()
    }
    func merge<P1: Publisher, P2: Publisher, P3: Publisher, P4: Publisher, P5: Publisher, P6: Publisher>(
        with p1: P1, _ p2: P2, _ p3: P3, _ p4: P4, _ p5: P5, _ p6: P6) -> AnyPublisher<Output, Never>
    where P1.Output == Output, P2.Output == Output, P3.Output == Output, P4.Output == Output, P5.Output == Output,
          P6.Output == Output {
        merge(with: p1, p2, p3, p4, p5).merge(with: p6).eraseToAnyPublisher()
    }
    func combineLatest<P: Publisher>(_ other: P) -> CombineLatestPublisher<Self, P> {
        CombineLatestPublisher(a: self, b: other)
    }
    func debounce(for interval: LyraInterval, scheduler: DispatchQueue) -> DebouncePublisher<Self> {
        DebouncePublisher(upstream: self, interval: interval, queue: scheduler)
    }
    func throttle(for interval: LyraInterval, scheduler: DispatchQueue, latest: Bool) -> ThrottlePublisher<Self> {
        ThrottlePublisher(upstream: self, interval: interval, queue: scheduler, latest: latest)
    }
}
