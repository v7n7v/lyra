import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// B1: shared plumbing for the AI providers: URL validation, request execution with a hard deadline,
// error mapping (the key never appears in any message), and strict JSON-object extraction.
// Everything here treats model output and server error bodies as untrusted.

public enum AIProviderSupport {
    static let localHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    // MARK: URLs

    /// https is required; http is accepted only for localhost, 127.0.0.1 and ::1. No credentials, query or fragment.
    /// The error never echoes the URL (a user could have pasted a key into it).
    public static func validatedBaseURL(_ string: String) throws -> URL {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIProviderError.invalidBaseURL("The base URL is empty") }
        guard var comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty else {
            throw AIProviderError.invalidBaseURL("The base URL is not a valid web address")
        }
        guard comps.user == nil, comps.password == nil, comps.query == nil, comps.fragment == nil else {
            throw AIProviderError.invalidBaseURL("The base URL must not contain sign-in details, a query or a fragment")
        }
        switch scheme {
        case "https": break
        case "http":
            guard localHosts.contains(host) else {
                throw AIProviderError.invalidBaseURL("Use https:// (http:// only works for localhost)")
            }
        default:
            throw AIProviderError.invalidBaseURL("The base URL must start with https://")
        }
        comps.scheme = scheme
        guard let url = comps.url else { throw AIProviderError.invalidBaseURL("The base URL is not a valid web address") }
        return url
    }

    /// `base` + "/" + `path`, whether or not `base` ends with a slash.
    public static func endpoint(_ base: URL, _ path: String) -> URL {
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base.appendingPathComponent(path) }
        var current = comps.path
        while current.hasSuffix("/") { current.removeLast() }
        comps.path = current + "/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return comps.url ?? base.appendingPathComponent(path)
    }

    // MARK: Schema

    static func schemaObject(_ text: String) throws -> Any {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] else {
            throw AIProviderError.invalidJSON("The request's JSON schema is not a valid JSON object")
        }
        return object
    }

    /// OpenAI allows only letters, digits, underscore and dash in a schema name.
    static func sanitizedSchemaName(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let cleaned = String(name.filter { allowed.contains($0) }.prefix(64))
        return cleaned.isEmpty ? "response" : cleaned
    }

    // MARK: Running a request

    /// Sends `request` with a hard overall deadline. Transport failures become `AIProviderError`s; any HTTP status is
    /// returned to the caller (which maps non-2xx with `httpError`).
    static func perform(_ request: URLRequest, transport: any AIHTTPTransport, timeout: Double, key: String) async throws -> AIHTTPResponse {
        if Task.isCancelled { throw AIProviderError.cancelled }
        let seconds = timeout.isFinite ? min(max(timeout, 1), 300) : 30
        do {
            return try await withThrowingTaskGroup(of: AIHTTPResponse?.self) { group in
                group.addTask { try await transport.send(request) }
                group.addTask {
                    try await Task.sleep(for: .seconds(seconds))
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let response = first else { throw AIProviderError.timeout }
                return response
            }
        } catch {
            throw mapTransportError(error, key: key)
        }
    }

    static func mapTransportError(_ error: Error, key: String) -> AIProviderError {
        if let known = error as? AIProviderError { return known }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return .timeout
            case .cancelled: return .cancelled
            default: return .network(redact(urlError.localizedDescription, key: key, limit: 200))
            }
        }
        return .network(redact(String(describing: type(of: error)), key: key, limit: 200))
    }

    // MARK: Error mapping

    /// 401/403 -> rejected key; 429 -> rate limited (Retry-After); other -> a short, redacted message.
    static func httpError(_ response: AIHTTPResponse, key: String) -> AIProviderError {
        switch response.status {
        case 401, 403:
            return .http(status: response.status, message: "The provider rejected the key")
        case 429:
            return .rateLimited(retryAfterSeconds: retryAfter(response.header("retry-after")))
        default:
            return .http(status: response.status, message: shortMessage(from: response.body, key: key))
        }
    }

    static func retryAfter(_ value: String?) -> Double? {
        guard let value, let seconds = Double(value.trimmingCharacters(in: .whitespaces)), seconds.isFinite, seconds >= 0 else { return nil }
        return min(seconds, 3600)
    }

    /// The server's own error text when it has one, else the start of the body; single line, at most 300 characters.
    static func shortMessage(from body: Data, key: String) -> String {
        var text = ""
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
                text = message
            } else if let error = object["error"] as? String {
                text = error
            } else if let message = object["message"] as? String {
                text = message
            }
        }
        if text.isEmpty { text = String(decoding: body.prefix(2000), as: UTF8.self) }
        return redact(text, key: key, limit: 300)
    }

    /// Single line, control characters removed, the key (and any bearer token) replaced, capped at `limit`.
    static func redact(_ text: String, key: String, limit: Int) -> String {
        var out = text
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.count >= 4 { out = out.replacingOccurrences(of: trimmedKey, with: "[redacted]") }
        if let regex = try? NSRegularExpression(pattern: "(?i)bearer\\s+[A-Za-z0-9._~+/=-]+") {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "Bearer [redacted]")
        }
        out = String(out.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
        out = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        return String(out.prefix(limit))
    }

    // MARK: JSON extraction

    /// The first complete top-level JSON object in `text`, as UTF-8. Markdown fences and chatter around it are
    /// ignored; a top-level array, or no object at all, is `.invalidJSON`.
    public static func extractJSONObject(from text: String) throws -> Data {
        guard text.utf8.count <= 1_000_000 else { throw AIProviderError.invalidJSON("The reply is too long") }
        var body = text
        if let fence = body.range(of: "```"), let firstBrace = body.firstIndex(of: "{"), fence.lowerBound < firstBrace {
            var inner = body[fence.upperBound...]
            // Skip the info string ("json") only when it really is one: the newline must come before the first "{".
            if let newline = inner.firstIndex(of: "\n"), let brace = inner.firstIndex(of: "{"), newline < brace {
                inner = inner[inner.index(after: newline)...]
            }
            if let closing = inner.range(of: "```") { inner = inner[..<closing.lowerBound] }
            body = String(inner)
        } else if let fence = body.range(of: "```"), body.firstIndex(of: "{") == nil {
            body = String(body[fence.upperBound...])
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") { throw AIProviderError.invalidJSON("The reply is a list, not a JSON object") }
        if let found = firstObject(in: trimmed) { return found }
        // The fenced body had no object (odd fence placement): scan the whole original text as well.
        if trimmed != text.trimmingCharacters(in: .whitespacesAndNewlines),
           let found = firstObject(in: text.trimmingCharacters(in: .whitespacesAndNewlines)) { return found }
        throw AIProviderError.invalidJSON("The reply did not contain a JSON object")
    }

    private static func firstObject(in text: String) -> Data? {
        let bytes = Array(text.utf8)
        var searchFrom = 0
        var attempts = 0
        while attempts < 8, searchFrom < bytes.count, let start = bytes[searchFrom...].firstIndex(of: UInt8(ascii: "{")) {
            attempts += 1
            if let end = balancedEnd(bytes, from: start) {
                let slice = Data(bytes[start...end])
                if (try? JSONSerialization.jsonObject(with: slice)) is [String: Any] { return slice }
            }
            searchFrom = start + 1
        }
        return nil
    }

    /// Index of the `}` closing the object that opens at `start`, honouring strings and escapes.
    private static func balancedEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            if inString {
                if escaped { escaped = false }
                else if b == UInt8(ascii: "\\") { escaped = true }
                else if b == UInt8(ascii: "\"") { inString = false }
            } else {
                switch b {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"): depth += 1
                case UInt8(ascii: "}"):
                    depth -= 1
                    if depth == 0 { return i }
                default: break
                }
            }
            i += 1
        }
        return nil
    }

    // MARK: Small parsers

    static func intValue(_ value: Any?) -> Int {
        if let n = value as? NSNumber { return max(0, n.intValue) }
        return 0
    }

    static func modelName(_ value: Any?, fallback: String) -> String {
        if let name = value as? String, !name.isEmpty { return String(name.prefix(120)) }
        return String(fallback.prefix(120))
    }

    /// `{"data":[{"id":"..."}]}` (OpenAI-compatible and Anthropic model lists), sorted, capped.
    static func parseModelList(_ body: Data) throws -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else {
            throw AIProviderError.invalidJSON("The model list was not understood")
        }
        let ids = items.compactMap { $0["id"] as? String }.filter { !$0.isEmpty && $0.count <= 200 }
        return Array(Set(ids)).sorted().prefix(500).map { $0 }
    }
}

// MARK: - Plain-language errors for the UI

extension AIProviderError {
    /// A short message for Settings and the DJ notes. Built only from sanitized parts: never contains a key.
    public var userMessage: String {
        switch self {
        case .missingKey: return "No key yet. Paste one and press Save."
        case .invalidBaseURL(let reason): return reason
        case .http(let status, let message): return message.isEmpty ? "The provider answered with error \(status)." : "The provider answered \(status): \(message)"
        case .rateLimited(let seconds):
            if let seconds { return "The provider is rate limiting requests. Try again in \(Int(seconds.rounded(.up))) seconds." }
            return "The provider is rate limiting requests. Try again in a moment."
        case .timeout: return "The provider took too long to answer."
        case .network(let message): return "Could not reach the provider. \(message)"
        case .invalidJSON(let message): return "The provider's reply could not be read. \(message)"
        case .schemaMismatch(let message): return "The provider's reply did not match what Lyra asked for. \(message)"
        case .budgetExceeded: return "The token cap for this set was reached."
        case .cancelled: return "Cancelled."
        }
    }
}

// MARK: - Presets

extension AIProviderKind {
    /// The hint shown in the model field.
    public var modelHint: String {
        switch self {
        case .anthropic: return "claude-haiku-5-5"
        case .ollama, .lmStudio: return "the model you loaded, e.g. from its app"
        default: return "provider's model name, e.g. from its website"
        }
    }

    /// Local servers and custom endpoints can be edited freely; hosted presets keep the base URL under "Advanced".
    public var baseURLIsPrimary: Bool { self == .custom || self == .ollama || self == .lmStudio }
}
