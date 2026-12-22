import Foundation
import Security

/// A provider's API key as PixelLoupe keeps it. Only the key: no account name is needed to call an
/// API, so none is fetched.
nonisolated struct AICredentials: Codable, Equatable, Sendable {
    var apiKey: String
}

/// Where AI providers' API keys live, by provider. Kept out of the catalog and out of
/// `UserDefaults`, like Flickr's credentials.
/// `nonisolated` (the project defaults to the main actor): `credentials(for:)` is a blocking
/// `SecItemCopyMatching` and the async form must be able to run it on a background queue.
nonisolated protocol AICredentialStore: AnyObject, Sendable {
    func credentials(for provider: AIProvider) -> AICredentials?
    func save(_ credentials: AICredentials, for provider: AIProvider) throws
    func remove(for provider: AIProvider)
}

extension AICredentialStore {
    /// The Keychain decrypt behind `credentials(for:)` is a blocking `mach_msg` to
    /// securityd — minutes, not milliseconds, when the Keychain is cold (measured in a
    /// test run: window construction hung on it). So the async form does the read on a
    /// background queue and the main actor never waits on the Keychain. The synchronous
    /// form is only for callers already off the main actor (a network call's `chat()`).
    ///
    /// `nonisolated` so the call can be made from the main actor (refresh) without the
    /// detached task capturing main-actor-isolated state.
    nonisolated func credentialsAsync(for provider: AIProvider) async -> AICredentials? {
        await Task.detached(priority: .userInitiated) { self.credentials(for: provider) }.value
    }
}

/// The login Keychain: one generic password per provider, its key as JSON.
nonisolated final class KeychainAICredentialStore: AICredentialStore, @unchecked Sendable {
    static let shared = KeychainAICredentialStore()

    struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? String(localized: "error \(status)")
            return String(localized: "The AI provider's API key couldn't be saved in the Keychain (\(reason)).")
        }
    }

    private let service: String

    nonisolated init(service: String = "net.pixegen.PixelLoupe.AI") {
        self.service = service
    }

    private func query(_ provider: AIProvider) -> [CFString: Any] {
        // The login keychain: the data protection keychain needs an access group entitlement that
        // ad-hoc signed builds (CI's) don't have, as with Flickr's store.
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: provider.rawValue]
    }

    func credentials(for provider: AIProvider) -> AICredentials? {
        var query = query(provider)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(AICredentials.self, from: data)
    }

    func save(_ credentials: AICredentials, for provider: AIProvider) throws {
        let data = try JSONEncoder().encode(credentials)
        let status = SecItemUpdate(query(provider) as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else {
            if status != errSecSuccess { throw KeychainError(status: status) }
            return
        }
        var add = query(provider)
        add[kSecValueData] = data
        add[kSecAttrLabel] = "PixelLoupe \(provider.displayName)"
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(add as CFDictionary, nil)
        if added != errSecSuccess { throw KeychainError(status: added) }
    }

    func remove(for provider: AIProvider) {
        SecItemDelete(query(provider) as CFDictionary)
    }
}

/// In memory, for tests and for anyone who doesn't want the Keychain involved.
nonisolated final class InMemoryAICredentialStore: AICredentialStore, @unchecked Sendable {
    private var keys: [AIProvider: AICredentials] = [:]

    func credentials(for provider: AIProvider) -> AICredentials? { keys[provider] }

    func save(_ credentials: AICredentials, for provider: AIProvider) throws { keys[provider] = credentials }

    func remove(for provider: AIProvider) { keys.removeValue(forKey: provider) }
}
