import Foundation
import LyraCore
#if os(Windows)
import WinSDK
#endif

/// Where API keys live: the Mac's Keychain, the Windows Credential Manager, or memory in tests.
/// Values are never logged, printed or placed in an error.
public protocol SecretStore: AISecretStore {
    /// Whether a key is saved, without reading its value.
    func hasSecret(for account: AISecretAccount) -> Bool
}

public struct SecretStoreError: Error, CustomStringConvertible, Sendable {
    public let operation: String
    public let code: UInt32
    public var description: String { "Credential store \(operation) failed (error \(code))" }
}

/// Keeps secrets in memory only (tests and previews).
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}

    public func secret(for account: AISecretAccount) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[account.account]
    }

    public func hasSecret(for account: AISecretAccount) -> Bool { secret(for: account) != nil }

    public func setSecret(_ value: String?, for account: AISecretAccount) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.lock(); defer { lock.unlock() }
        values[account.account] = trimmed.isEmpty ? nil : trimmed
    }
}

#if os(Windows)
/// Windows port of `KeychainStore`: generic credentials in the Windows Credential Manager.
///
/// One credential per account, target `Lyra/<service>/<account>` (CRED_TYPE_GENERIC, CRED_PERSIST_LOCAL_MACHINE:
/// this device only, not roamed). `setSecret(nil or blank)` deletes it; anything else is trimmed and stored
/// (a Credential Manager blob holds at most 2560 bytes, far more than any API key).
public final class CredentialManagerSecretStore: SecretStore, @unchecked Sendable {
    /// Same service name the Mac Keychain items use.
    public static let defaultService = "com.glassdeck.studio.ai"
    private let service: String

    public init(service: String = CredentialManagerSecretStore.defaultService) {
        self.service = service
    }

    func targetName(_ account: AISecretAccount) -> String { "Lyra/\(service)/\(account.account)" }

    public func secret(for account: AISecretAccount) -> String? {
        var pointer: PCREDENTIALW?
        let ok = wide(targetName(account)) { CredReadW($0, DWORD(CRED_TYPE_GENERIC), 0, &pointer) }
        guard ok, let credential = pointer else { return nil }
        defer { CredFree(credential) }
        let size = Int(credential.pointee.CredentialBlobSize)
        guard size > 0, let blob = credential.pointee.CredentialBlob else { return nil }
        let data = Data(bytes: blob, count: size)
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func hasSecret(for account: AISecretAccount) -> Bool {
        var pointer: PCREDENTIALW?
        let ok = wide(targetName(account)) { CredReadW($0, DWORD(CRED_TYPE_GENERIC), 0, &pointer) }
        if ok, let pointer { CredFree(pointer) }
        return ok
    }

    public func setSecret(_ value: String?, for account: AISecretAccount) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = targetName(account)
        if trimmed.isEmpty {
            let ok = wide(target) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) }
            if !ok {
                let code = GetLastError()
                guard code == DWORD(ERROR_NOT_FOUND) else { throw SecretStoreError(operation: "delete", code: code) }
            }
            return
        }
        var blob = Array(trimmed.utf8)
        guard blob.count <= 2560 else {
            throw SecretStoreError(operation: "write (value too long)", code: UInt32(ERROR_BAD_LENGTH))
        }
        var targetWide = Array(target.utf16) + [0]
        var userWide = Array(account.account.utf16) + [0]
        let ok: Bool = targetWide.withUnsafeMutableBufferPointer { targetBuffer in
            userWide.withUnsafeMutableBufferPointer { userBuffer in
                blob.withUnsafeMutableBufferPointer { blobBuffer in
                    var credential = CREDENTIALW()
                    credential.Type = DWORD(CRED_TYPE_GENERIC)
                    credential.TargetName = targetBuffer.baseAddress
                    credential.UserName = userBuffer.baseAddress
                    credential.CredentialBlobSize = DWORD(blobBuffer.count)
                    credential.CredentialBlob = blobBuffer.baseAddress
                    credential.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                    return CredWriteW(&credential, 0)
                }
            }
        }
        guard ok else { throw SecretStoreError(operation: "write", code: GetLastError()) }
    }

    private func wide<R>(_ text: String, _ body: (UnsafePointer<WCHAR>) -> R) -> R {
        let units = Array(text.utf16) + [0]
        return units.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}

/// The name the Mac code uses for its secret store.
public typealias KeychainStore = CredentialManagerSecretStore
#else
public typealias KeychainStore = InMemorySecretStore
#endif
