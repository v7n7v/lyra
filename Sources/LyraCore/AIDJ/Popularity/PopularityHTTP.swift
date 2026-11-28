import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The network seam for the popularity sources and the resolver's API fallback. Tests inject a fake,
/// so nothing in the test suite ever touches the network.
///
/// Requests carry API keys in their URLs: implementations and callers must never log a request URL,
/// and must not surface the system error (which can echo the URL) to anything user-visible.
public protocol PopularityHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int)
}

/// URLSession transport with no cookies and no on-disk cache (a cached response would store the key's URL).
public struct URLSessionPopularityTransport: PopularityHTTPTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }
}

/// Spaces request starts at least `minInterval` seconds apart (4 per second at 0.25). Both the clock and
/// the sleep are injected so the logic is testable without waiting.
public actor RequestRateLimiter {
    private let minInterval: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var nextSlot: TimeInterval = -.infinity

    public init(minInterval: TimeInterval,
                now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
                    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                }) {
        self.minInterval = minInterval
        self.now = now
        self.sleep = sleep
    }

    /// Returns when the caller may start its request. Slots are reserved before waiting, so concurrent
    /// callers queue up in order even while one of them sleeps.
    public func acquire() async {
        let current = now()
        let slot = max(current, nextSlot)
        nextSlot = slot + minInterval
        let wait = slot - current
        if wait > 0 { await sleep(wait) }
    }
}

/// Builds https request URLs with strictly percent-encoded query values.
enum PopularityURL {
    static func make(base: String, items: [(String, String)]) -> URL? {
        var text = base
        for (name, value) in items {
            text += (text.contains("?") ? "&" : "?") + name + "=" + ResolverText.encodeQueryValue(value)
        }
        return URL(string: text)
    }

    /// Non-negative integer from a JSON string or number; nil for anything else.
#if os(Windows)
    static func integer(_ any: Any?) -> Int64? {
        if let s = any as? String {
            guard s.utf8.count <= 20, !s.isEmpty, s.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let v = Int64(s) else { return nil }
            return v
        }
        if let n = any as? NSNumber, !n.lyraIsBoolean {
            let d = n.doubleValue
            guard d.isFinite, d >= 0, d < 1e15 else { return nil }
            return Int64(d)
        }
        return nil
    }
#else
    static func integer(_ any: Any?) -> Int64? {
        if let s = any as? String {
            guard s.utf8.count <= 20, !s.isEmpty, s.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let v = Int64(s) else { return nil }
            return v
        }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let d = n.doubleValue
            guard d.isFinite, d >= 0, d < 1e15 else { return nil }
            return Int64(d)
        }
        return nil
    }
#endif
}
