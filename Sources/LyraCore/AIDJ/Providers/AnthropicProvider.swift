import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// B1: Anthropic Messages API with a forced tool call, so the reply is always a JSON object matching the schema.

public struct AnthropicProvider: AIProvider {
    public static let defaultModel = "claude-haiku-5-5"
    public static let apiVersion = "2023-06-01"

    public let config: AIProviderConfig
    private let apiKey: String
    private let transport: any AIHTTPTransport

    public init(config: AIProviderConfig, apiKey: String, transport: any AIHTTPTransport = URLSessionAITransport.shared) {
        self.config = config
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
    }

    public func complete(_ request: AIRequest) async throws -> AIResponse {
        guard !apiKey.isEmpty else { throw AIProviderError.missingKey }
        let base = try AIProviderSupport.validatedBaseURL(config.effectiveBaseURL)
        let schema = try AIProviderSupport.schemaObject(request.jsonSchema)
        let toolName = AIProviderSupport.sanitizedSchemaName(request.schemaName)
        let model = config.model.isEmpty ? Self.defaultModel : config.model
        let body: [String: Any] = [
            "model": model,
            "max_tokens": min(max(request.maxOutputTokens, 16), 64_000),
            "system": request.system,
            "messages": [["role": "user", "content": request.user]],
            "tools": [[
                "name": toolName,
                "description": "Return the answer as this JSON object.",
                "input_schema": schema
            ] as [String: Any]],
            "tool_choice": ["type": "tool", "name": toolName]
        ]
        var urlRequest = URLRequest(url: AIProviderSupport.endpoint(base, "messages"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = request.timeoutSeconds.isFinite ? min(max(request.timeoutSeconds, 1), 300) : 30
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        applyHeaders(to: &urlRequest)
        let response = try await AIProviderSupport.perform(urlRequest, transport: transport, timeout: request.timeoutSeconds, key: apiKey)
        guard (200..<300).contains(response.status) else { throw AIProviderSupport.httpError(response, key: apiKey) }
        return try Self.parse(response.body, toolName: toolName, fallbackModel: model)
    }

    /// GET <base>/models.
    public func listModels() async throws -> [String] {
        guard !apiKey.isEmpty else { throw AIProviderError.missingKey }
        let base = try AIProviderSupport.validatedBaseURL(config.effectiveBaseURL)
        var urlRequest = URLRequest(url: AIProviderSupport.endpoint(base, "models"))
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = 20
        applyHeaders(to: &urlRequest)
        let response = try await AIProviderSupport.perform(urlRequest, transport: transport, timeout: 20, key: apiKey)
        guard (200..<300).contains(response.status) else { throw AIProviderSupport.httpError(response, key: apiKey) }
        return try AIProviderSupport.parseModelList(response.body)
    }

    private func applyHeaders(to urlRequest: inout URLRequest) {
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
    }

    static func parse(_ body: Data, toolName: String, fallbackModel: String) throws -> AIResponse {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let blocks = object["content"] as? [[String: Any]] else {
            throw AIProviderError.invalidJSON("The provider's reply was not understood")
        }
        let usage = object["usage"] as? [String: Any]
        let tokens = AIUsage(inputTokens: AIProviderSupport.intValue(usage?["input_tokens"]),
                             outputTokens: AIProviderSupport.intValue(usage?["output_tokens"]))
        let model = AIProviderSupport.modelName(object["model"], fallback: fallbackModel)
        let toolUses = blocks.filter { ($0["type"] as? String) == "tool_use" }
        let chosen = toolUses.first { ($0["name"] as? String) == toolName } ?? toolUses.first
        if let input = chosen?["input"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) {
            return AIResponse(json: data, usage: tokens, model: model)
        }
        // A model that answered in text instead of calling the tool: accept a JSON object in it.
        let text = blocks.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        return AIResponse(json: try AIProviderSupport.extractJSONObject(from: text), usage: tokens, model: model)
    }
}
