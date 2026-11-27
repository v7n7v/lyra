import Foundation
import LyraCore

// B1 owns this file. SCAFFOLD PLACEHOLDER: B1 implements it with SecItem generic passwords
// (service com.glassdeck.studio.ai). Values are never logged.

final class KeychainStore: AISecretStore, @unchecked Sendable {
    static let service = "com.glassdeck.studio.ai"
    init() {}
    func secret(for account: AISecretAccount) -> String? { nil }
    func setSecret(_ value: String?, for account: AISecretAccount) throws {}
}
