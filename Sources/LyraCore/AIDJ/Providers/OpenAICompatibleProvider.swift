import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// B1: every provider that speaks the OpenAI Chat Completions format (OpenRouter, OpenAI, Gemini's OpenAI endpoint,
// Groq, DeepSeek, Ollama, LM Studio, custom). Strongest JSON mode first, then step down when the server refuses.

/// How the model is told to answer in JSON, strongest first.
public enum AIJSONMode: Sendable, Equatable {
    case jsonSchema
    case jsonObject
    case none
}

/// What a given endpoint+model has been seen to accept.
public struct AIChatDialect: Sendable, Equatable {
    public var mode: AIJSONMode = .jsonSchema
    /// Newer OpenAI models want `max_completion_tokens` instead of `max_tokens`.
    public var useMaxCompletionTokens = false
    /// Some reasoning models accept only the default temperature.
    public var omitTemperature = false
    public init() {}
}

/// In-memory record of the dialect that worked per base URL + model (never persisted, never holds keys).
public final class AIProviderMemory: @unchecked Sendable {
    public static let shared = AIProviderMemory()
    private let lock = NSLock()
    private var table: [String: AIChatDialect] = [:]

    public init() {}

    public func dialect(for key: String) -> AIChatDialect? {
        lock.lock(); defer { lock.unlock() }
        return table[key]
    }

    public func remember(_ dialect: AIChatDialect, for key: String) {
        lock.lock(); defer { lock.unlock() }
        table[key] = dialect
    }
}

public struct OpenAICompatibleProvider: AIProvider {
    public let config: AIProviderConfig
    private let apiKey: String
    private let transport: any AIHTTPTransport
    private let memory: AIProviderMemory

    /// `apiKey` may be empty for local servers (then no Authorization header is sent).
    public init(config: AIProviderConfig, apiKey: String, transport: any AIHTTPTransport = URLSessionAITransport.shared,
                memory: AIProviderMemory = .shared) {
        self.config = config
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
        self.memory = memory
    }

    public func complete(_ request: AIRequest) async throws -> AIResponse {
        let base = try AIProviderSupport.validatedBaseURL(config.effectiveBaseURL)
        let url = AIProviderSupport.endpoint(base, "chat/completions")
        let schema = try AIProviderSupport.schemaObject(request.jsonSchema)
        let memoryKey = base.absoluteString + "|" + config.model
        var dialect = memory.dialect(for: memoryKey) ?? AIChatDialect()
        var steps = 0
        while true {
            let urlRequest = try makeRequest(url: url, request: request, schema: schema, dialect: dialect)
            let response = try await AIProviderSupport.perform(urlRequest, transport: transport, timeout: request.timeoutSeconds, key: apiKey)
            if (200..<300).contains(response.status) {
                let parsed = try Self.parse(response.body, fallbackModel: config.model)
                memory.remember(dialect, for: memoryKey)
                return parsed
            }
            if response.status == 400 || response.status == 422, steps < 4,
               let next = Self.nextDialect(after: dialect, body: response.body) {
                dialect = next
                steps += 1
                continue
            }
            throw AIProviderSupport.httpError(response, key: apiKey)
        }
    }

    /// GET <base>/models: the model IDs the endpoint offers (sorted, at most 500).
    public func listModels() async throws -> [String] {
        let base = try AIProviderSupport.validatedBaseURL(config.effectiveBaseURL)
        var urlRequest = URLRequest(url: AIProviderSupport.endpoint(base, "models"))
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = 20
        applyHeaders(to: &urlRequest)
        let response = try await AIProviderSupport.perform(urlRequest, transport: transport, timeout: 20, key: apiKey)
        guard (200..<300).contains(response.status) else { throw AIProviderSupport.httpError(response, key: apiKey) }
        return try AIProviderSupport.parseModelList(response.body)
    }

    // MARK: Request

    private func applyHeaders(to urlRequest: inout URLRequest) {
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty { urlRequest.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        if config.kind == .openRouter {
            urlRequest.setValue("https://github.com/v7n7v/lyra", forHTTPHeaderField: "HTTP-Referer")
            urlRequest.setValue("Lyra", forHTTPHeaderField: "X-Title")
        }
    }

    private func makeRequest(url: URL, request: AIRequest, schema: Any, dialect: AIChatDialect) throws -> URLRequest {
        var system = request.system
        let schemaText = request.jsonSchema.trimmingCharacters(in: .whitespacesAndNewlines)
        switch dialect.mode {
        case .jsonSchema: break
        case .jsonObject: system += "\n\nReply with one JSON object matching this JSON Schema:\n" + schemaText
        case .none: system += "\n\nReply with one JSON object only.\nIt must match this JSON Schema:\n" + schemaText
        }
        var body: [String: Any] = [
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": request.user]
            ]
        ]
        if !config.model.isEmpty { body["model"] = config.model }
        let tokens = min(max(request.maxOutputTokens, 16), 64_000)
        body[dialect.useMaxCompletionTokens ? "max_completion_tokens" : "max_tokens"] = tokens
        if !dialect.omitTemperature { body["temperature"] = 0.7 }
        switch dialect.mode {
        case .jsonSchema:
            body["response_format"] = [
                "type": "json_schema",
                "json_schema": ["name": AIProviderSupport.sanitizedSchemaName(request.schemaName), "schema": schema, "strict": false] as [String: Any]
            ] as [String: Any]
        case .jsonObject:
            body["response_format"] = ["type": "json_object"]
        case .none:
            break
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = request.timeoutSeconds.isFinite ? min(max(request.timeoutSeconds, 1), 300) : 30
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        applyHeaders(to: &urlRequest)
        return urlRequest
    }

    // MARK: Fallback

    /// The next thing to try after a 400/422, or nil when the refusal is about something else.
    static func nextDialect(after dialect: AIChatDialect, body: Data) -> AIChatDialect? {
        let text = String(decoding: body.prefix(4000), as: UTF8.self).lowercased()
        var next = dialect
        if !dialect.useMaxCompletionTokens, text.contains("max_completion_tokens") {
            next.useMaxCompletionTokens = true
            return next
        }
        if !dialect.omitTemperature, text.contains("temperature") {
            next.omitTemperature = true
            return next
        }
        let mentionsFormat = text.contains("response_format") || text.contains("json_schema") || text.contains("schema") || text.contains("json_object")
        if mentionsFormat {
            switch dialect.mode {
            case .jsonSchema: next.mode = .jsonObject; return next
            case .jsonObject: next.mode = .none; return next
            case .none: return nil
            }
        }
        return nil
    }

    // MARK: Response

    static func parse(_ body: Data, fallbackModel: String) throws -> AIResponse {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw AIProviderError.invalidJSON("The provider's reply was not JSON")
        }
        guard let choices = object["choices"] as? [[String: Any]], let message = choices.first?["message"] as? [String: Any] else {
            throw AIProviderError.invalidJSON("The provider's reply had no message")
        }
        var content = ""
        if let text = message["content"] as? String {
            content = text
        } else if let parts = message["content"] as? [[String: Any]] {
            content = parts.compactMap { $0["text"] as? String }.joined()
        }
        guard !content.isEmpty else { throw AIProviderError.invalidJSON("The model returned no content") }
        let json = try AIProviderSupport.extractJSONObject(from: content)
        let usage = object["usage"] as? [String: Any]
        return AIResponse(json: json,
                          usage: AIUsage(inputTokens: AIProviderSupport.intValue(usage?["prompt_tokens"]),
                                         outputTokens: AIProviderSupport.intValue(usage?["completion_tokens"])),
                          model: AIProviderSupport.modelName(object["model"], fallback: fallbackModel))
    }
}
