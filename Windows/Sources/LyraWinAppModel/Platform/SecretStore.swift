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
        guard let text = Self.decodeBlob(data) else { return nil }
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
        // UTF-16LE without a terminator: what the Windows Credential Manager tools write and expect for a password
        // blob. Older builds stored UTF-8; `secret(for:)` reads both.
        var blob = Self.encodeBlob(trimmed)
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

    /// The credential blob for `text`: UTF-16 little endian, no terminator.
    static func encodeBlob(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf16.count * 2)
        for unit in text.utf16 { bytes.append(UInt8(unit & 0xFF)); bytes.append(UInt8(unit >> 8)) }
        return bytes
    }

    /// Reads a blob written by this version (UTF-16LE) or by an older one (UTF-8). UTF-16 text of the ASCII range has a
    /// zero byte for every character, which UTF-8 text never has; a blob without one is read as UTF-8 first.
    static func decodeBlob(_ data: Data) -> String? {
        func utf16() -> String? {
            guard data.count % 2 == 0 else { return nil }
            var units: [UInt16] = []
            units.reserveCapacity(data.count / 2)
            var i = data.startIndex
            while i < data.endIndex { units.append(UInt16(data[i]) | UInt16(data[i + 1]) << 8); i += 2 }
            return String(decoding: units, as: UTF16.self)
        }
        if data.contains(0) { return utf16() ?? String(data: data, encoding: .utf8) }
        return String(data: data, encoding: .utf8) ?? utf16()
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
