import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// B1: picks the provider for a config. A hosted kind without a key gets `UnconfiguredAIProvider`.

public enum AIProviderFactory {
    /// The provider for `config`, reading its key from `secrets`. Never logs the key.
    public static func make(config: AIProviderConfig, secrets: any AISecretStore) -> any AIProvider {
        make(config: config, secrets: secrets, transport: URLSessionAITransport.shared, memory: .shared)
    }

    /// Same, with an injected transport (tests).
    public static func make(config: AIProviderConfig, secrets: any AISecretStore, transport: any AIHTTPTransport,
                            memory: AIProviderMemory = .shared) -> any AIProvider {
        let key = secrets.secret(for: .aiProvider(config.kind))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if config.kind.requiresKey, key.isEmpty { return UnconfiguredAIProvider(config: config) }
        if config.kind.usesAnthropicFormat {
            return AnthropicProvider(config: config, apiKey: key, transport: transport)
        }
        return OpenAICompatibleProvider(config: config, apiKey: key, transport: transport, memory: memory)
    }

    /// A tiny request (schema `{"ok": boolean}`). Success carries the model name the provider reports.
    public static func testConnection(config: AIProviderConfig, secrets: any AISecretStore,
                                      transport: any AIHTTPTransport = URLSessionAITransport.shared,
                                      memory: AIProviderMemory = .shared) async -> Result<String, AIProviderError> {
        let provider = make(config: config, secrets: secrets, transport: transport, memory: memory)
        let request = AIRequest(
            system: "You are a connection test. Reply with a JSON object only.",
            user: "Reply with {\"ok\": true}.",
            schemaName: "connection_test",
            jsonSchema: #"{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}"#,
            maxOutputTokens: 256,
            timeoutSeconds: 20)
        do {
            let response = try await provider.complete(request)
            let name = response.model.isEmpty ? config.model : response.model
            return .success(name.isEmpty ? "connected" : name)
        } catch let error as AIProviderError {
            return .failure(error)
        } catch {
            return .failure(AIProviderSupport.mapTransportError(error, key: ""))
        }
    }

    /// The model IDs the endpoint offers (for the model picker in Settings).
    public static func listModels(config: AIProviderConfig, secrets: any AISecretStore,
                                  transport: any AIHTTPTransport = URLSessionAITransport.shared) async -> Result<[String], AIProviderError> {
        let key = secrets.secret(for: .aiProvider(config.kind))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if config.kind.requiresKey, key.isEmpty { return .failure(.missingKey) }
        do {
            if config.kind.usesAnthropicFormat {
                return .success(try await AnthropicProvider(config: config, apiKey: key, transport: transport).listModels())
            }
            return .success(try await OpenAICompatibleProvider(config: config, apiKey: key, transport: transport).listModels())
        } catch let error as AIProviderError {
            return .failure(error)
        } catch {
            return .failure(AIProviderSupport.mapTransportError(error, key: key))
        }
    }
}

/// Always fails with `.missingKey`; used until a provider is configured.
public struct UnconfiguredAIProvider: AIProvider {
    public let config: AIProviderConfig
    public init(config: AIProviderConfig) { self.config = config }
    public func complete(_ request: AIRequest) async throws -> AIResponse { throw AIProviderError.missingKey }
}
