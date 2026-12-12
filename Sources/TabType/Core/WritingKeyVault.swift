import Foundation
import Security

@MainActor
protocol WritingKeyVault: AnyObject {
    func read() throws -> Data?
    /// Insert only. A different existing key must never be replaced.
    func insert(_ key: Data) throws
}

enum WritingStorageError: LocalizedError {
    case keyUnavailable, invalidKey, conflictingKey, unreadableHistory
    var errorDescription: String? {
        switch self {
        case .keyUnavailable: return "Secure writing storage is unavailable. Unlock your login keychain, then retry. Learning is paused; existing writing has not been replaced."
        case .invalidKey: return "The existing writing key is missing or invalid. Learning is paused to preserve your encrypted writing."
        case .conflictingKey: return "The saved writing keys do not match. Learning is paused; keep your existing files for recovery."
        case .unreadableHistory: return "Saved writing could not be opened. Learning is paused and the original file has been preserved."
        }
    }
}

@MainActor
final class KeychainWritingKeyVault: WritingKeyVault {
    private let service: String
    private let account: String

    init(service: String = "app.tabtype.writing.v1", account: String = "local-history") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrSynchronizable as String: false,
    ] }

    func read() throws -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Do not interrupt typing with a password sheet or treat a locked item as absent.
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw WritingStorageError.keyUnavailable }
        guard data.count == 32 else { throw WritingStorageError.invalidKey }
        return data
    }

    func insert(_ key: Data) throws {
        guard key.count == 32 else { throw WritingStorageError.invalidKey }
        var add = query
        add[kSecValueData as String] = key
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw WritingStorageError.keyUnavailable }
        // Read back even a successful insert before removing any legacy key.
        guard try read() == key else { throw WritingStorageError.conflictingKey }
    }
}
