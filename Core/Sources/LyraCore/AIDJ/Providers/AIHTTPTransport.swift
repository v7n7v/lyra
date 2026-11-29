import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// B1: the injectable HTTP layer under the AI providers. Tests stub it; the app uses `URLSessionAITransport`.

/// What a provider needs back from an HTTP call.
public struct AIHTTPResponse: Sendable, Equatable {
    public var status: Int
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// Sends one request. Implementations throw `URLError` (or `CancellationError`) for transport failures.
public protocol AIHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> AIHTTPResponse
}

/// Default transport: an ephemeral URLSession with no cookies, no cache and no credential storage.
public final class URLSessionAITransport: AIHTTPTransport, @unchecked Sendable {
    /// The default transport. One shared instance, so every provider, test-connection and model-list call reuses a
    /// single URLSession (connection reuse, no leaked sessions: a URLSession retains its delegate until invalidated).
    public static let shared = URLSessionAITransport()

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
#if os(Windows)
        // swift-corelibs-foundation: `waitsForConnectivity` is get-only (always false).
#else
        config.waitsForConnectivity = false
#endif
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    public func send(_ request: URLRequest) async throws -> AIHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String { headers[k] = v }
        }
        return AIHTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}

/// A provider endpoint never legitimately redirects; refusing keeps the key header from following a redirect elsewhere.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
