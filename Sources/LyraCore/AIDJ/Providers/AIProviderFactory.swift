import Foundation

// B1 owns this file. SCAFFOLD PLACEHOLDER: B1 replaces the bodies (OpenAI-compatible + Anthropic providers).

public enum AIProviderFactory {
    /// The provider for `config`, reading its key from `secrets`. Never logs the key.
    public static func make(config: AIProviderConfig, secrets: any AISecretStore) -> any AIProvider {
        UnconfiguredAIProvider(config: config)
    }
}

/// Always fails with `.missingKey`; used until a provider is configured.
public struct UnconfiguredAIProvider: AIProvider {
    public let config: AIProviderConfig
    public init(config: AIProviderConfig) { self.config = config }
    public func complete(_ request: AIRequest) async throws -> AIResponse { throw AIProviderError.missingKey }
}
