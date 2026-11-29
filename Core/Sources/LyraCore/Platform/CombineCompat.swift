#if !canImport(Combine)
import Foundation

// A minimal stand-in for the part of Combine that LyraCore uses, for platforms without Combine
// (Windows). It covers: `ObservableObject` / `objectWillChange`, `@Published` with its `$`
// publisher, `Publisher.dropFirst()` / `.sink`, `AnyCancellable` and `store(in:)`.
//
// Semantics follow Combine where the code depends on them:
// - `@Published` publishes in willSet: `objectWillChange` fires first, then `$property`
//   subscribers receive the NEW value, and only then does the stored value change.
// - Subscribing to `$property` delivers the current value immediately.
// - `AnyCancellable` cancels when it is deallocated.
// - Everything is lock-protected; subscriber closures run on the thread that mutates, outside
//   the lock (so a subscriber may subscribe, cancel or mutate re-entrantly).

// MARK: - Cancellation

public protocol Cancellable {
    func cancel()
}

public final class AnyCancellable: Cancellable, Hashable, @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?

    public init(_ cancel: @escaping () -> Void) {
        action = cancel
    }

    public convenience init<C: Cancellable>(_ canceller: C) {
        self.init { canceller.cancel() }
    }

    deinit { cancel() }

    public func cancel() {
        lock.lock()
        let run = action
        action = nil
        lock.unlock()
        run?()
    }

    public static func == (lhs: AnyCancellable, rhs: AnyCancellable) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

extension AnyCancellable {
    public func store<C: RangeReplaceableCollection>(in collection: inout C) where C.Element == AnyCancellable {
        collection.append(self)
    }

    public func store(in set: inout Set<AnyCancellable>) {
        set.insert(self)
    }
}

// MARK: - Publisher

public protocol Publisher {
    associatedtype Output
    /// Registers `receive` and returns the token that removes it again.
    func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable
}

extension Publisher {
    public func sink(receiveValue: @escaping (Output) -> Void) -> AnyCancellable {
        attach(receiveValue)
    }

    public func dropFirst(_ count: Int = 1) -> Publishers.DropFirst<Self> {
        Publishers.DropFirst(upstream: self, count: count)
    }
}

public enum Publishers {
    public struct DropFirst<Upstream: Publisher>: Publisher {
        public typealias Output = Upstream.Output
        let upstream: Upstream
        let count: Int

        public func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
            let state = DropState(remaining: max(0, count))
            return upstream.attach { value in
                if state.shouldDrop() { return }
                receive(value)
            }
        }
    }

    fileprivate final class DropState: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        init(remaining: Int) { self.remaining = remaining }
        func shouldDrop() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if remaining > 0 { remaining -= 1; return true }
            return false
        }
    }
}

// MARK: - Broadcast storage shared by Published and ObservableObjectPublisher

fileprivate final class Broadcaster<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Value
    private var handlers: [(id: Int, call: (Value) -> Void)] = []
    private var nextID = 0

    init(_ value: Value) { current = value }

    var value: Value {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// Delivers `value` to every subscriber, then (when `store`) records it as the current value.
    /// Subscribers run outside the lock, before the stored value changes (willSet semantics).
    func publish(_ value: Value, store: Bool) {
        lock.lock()
        let snapshot = handlers.map(\.call)
        lock.unlock()
        for call in snapshot { call(value) }
        if store {
            lock.lock()
            current = value
            lock.unlock()
        }
    }

    func subscribe(replayCurrent: Bool, _ call: @escaping (Value) -> Void) -> AnyCancellable {
        lock.lock()
        let id = nextID
        nextID += 1
        handlers.append((id, call))
        let replay = current
        lock.unlock()
        if replayCurrent { call(replay) }
        return AnyCancellable { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.handlers.removeAll { $0.id == id }
            self.lock.unlock()
        }
    }
}

// MARK: - ObservableObject

public final class ObservableObjectPublisher: Publisher, @unchecked Sendable {
    public typealias Output = Void
    private let broadcaster = Broadcaster<Void>(())

    public init() {}

    public func send() { broadcaster.publish((), store: false) }

    public func attach(_ receive: @escaping (Output) -> Void) -> AnyCancellable {
        broadcaster.subscribe(replayCurrent: false, receive)
    }
}

/// Per-object `ObservableObjectPublisher` storage (a protocol extension cannot hold stored state).
fileprivate final class PublisherRegistry: @unchecked Sendable {
    static let shared = PublisherRegistry()
    private struct Entry {
        weak var object: AnyObject?
        let publisher: ObservableObjectPublisher
    }
    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var pruneThreshold = 64

    func publisher(for object: AnyObject) -> ObservableObjectPublisher {
        let key = ObjectIdentifier(object)
        lock.lock(); defer { lock.unlock() }
        if let entry = entries[key], entry.object === object { return entry.publisher }
        if entries.count >= pruneThreshold {
            entries = entries.filter { $0.value.object != nil }
            pruneThreshold = max(64, entries.count * 2)
        }
        let publisher = ObservableObjectPublisher()
        entries[key] = Entry(object: object, publisher: publisher)
        return publisher
    }
}

public protocol ObservableObject: AnyObject {
    associatedtype ObjectWillChangePublisher: Publisher = ObservableObjectPublisher
        where ObjectWillChangePublisher.Output == Void
    var objectWillChange: ObjectWillChangePublisher { get }
}

extension ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    public var objectWillChange: ObservableObjectPublisher {
        PublisherRegistry.shared.publisher(for: self)
    }
}

// MARK: - Published

@propertyWrapper
public struct Published<Value> {
    fileprivate let broadcaster: Broadcaster<Value>

    public init(wrappedValue: Value) {
        broadcaster = Broadcaster(wrappedValue)
    }

    public init(initialValue: Value) {
        broadcaster = Broadcaster(initialValue)
    }

    /// Used only outside a class; inside an `ObservableObject` the enclosing-instance subscript wins.
    public var wrappedValue: Value {
        get { broadcaster.value }
        set { broadcaster.publish(newValue, store: true) }
    }

    public var projectedValue: Published<Value>.Publisher { Publisher(broadcaster: broadcaster) }

    public struct Publisher: LyraCore.Publisher {
        public typealias Output = Value
        fileprivate let broadcaster: Broadcaster<Value>

        /// Delivers the current value on subscribe, then every new value (before it is stored).
        public func attach(_ receive: @escaping (Value) -> Void) -> AnyCancellable {
            broadcaster.subscribe(replayCurrent: true, receive)
        }
    }

    public static subscript<EnclosingSelf: ObservableObject>(
        _enclosingInstance object: EnclosingSelf,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Published<Value>>
    ) -> Value {
        get { object[keyPath: storageKeyPath].broadcaster.value }
        set {
            // willSet: objectWillChange, then `$property` subscribers (new value), then store.
            if let publisher = object.objectWillChange as? ObservableObjectPublisher {
                publisher.send()
            }
            object[keyPath: storageKeyPath].broadcaster.publish(newValue, store: true)
        }
    }
}
#endif
