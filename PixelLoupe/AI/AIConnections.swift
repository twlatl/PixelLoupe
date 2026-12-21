import Foundation
import Observation

/// Which AI providers are connected, and the one prompts go to when several are (RAW-340).
///
/// `connected` is refreshed from the credential store after every change and broadcast with
/// `didChangeNotification`, so the toolbar's sparkle and the AI panels appear and disappear with
/// it. The chosen provider is remembered in `Defaults`, like the other preferences.
@Observable
@MainActor
final class AIConnections {
    static let shared = AIConnections()

    static let didChangeNotification = Notification.Name("AIConnectionsDidChange")

    private static let selectedProviderKey = "AISelectedProvider"

    /// The store holding the keys. The Keychain in the app; tests swap in an in-memory one.
    var credentialStore: any AICredentialStore

    /// Providers with a key stored, in `AIProvider.allCases` order.
    private(set) var connected: [AIProvider] = []

    /// The provider prompts go to when several are connected. `nil` uses the first connected one.
    private(set) var selectedProvider: AIProvider?

    init(credentialStore: any AICredentialStore = KeychainAICredentialStore.shared) {
        self.credentialStore = credentialStore
        self.selectedProvider = Defaults.store.string(forKey: Self.selectedProviderKey).flatMap(AIProvider.init(rawValue:))
        refresh()
    }

    func isConnected(_ provider: AIProvider) -> Bool { connected.contains(provider) }

    /// Whether any provider is connected: when this is false the AI panels and the toolbar's
    /// sparkle don't show at all.
    var anyConnected: Bool { !connected.isEmpty }

    /// The provider prompts go to: the selected one while it stays connected, else the first
    /// connected one.
    var activeProvider: AIProvider? {
        if let selectedProvider, isConnected(selectedProvider) { return selectedProvider }
        return connected.first
    }

    /// Stores `apiKey` for `provider` and makes it the active one.
    func connect(_ provider: AIProvider, apiKey: String) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.emptyKey(provider) }
        try credentialStore.save(AICredentials(apiKey: key), for: provider)
        selectedProvider = provider
        Defaults.store.set(provider.rawValue, forKey: Self.selectedProviderKey)
        refresh()
        changed()
    }

    /// Forgets `provider`'s key, and the selection if it was the active one.
    func disconnect(_ provider: AIProvider) {
        credentialStore.remove(for: provider)
        if selectedProvider == provider {
            selectedProvider = nil
            Defaults.store.removeObject(forKey: Self.selectedProviderKey)
        }
        refresh()
        changed()
    }

    /// Makes `provider` the one prompts go to.
    func select(_ provider: AIProvider) {
        guard isConnected(provider) else { return }
        selectedProvider = provider
        Defaults.store.set(provider.rawValue, forKey: Self.selectedProviderKey)
        changed()
    }

    private func refresh() {
        connected = AIProvider.allCases.filter { credentialStore.credentials(for: $0) != nil }
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
