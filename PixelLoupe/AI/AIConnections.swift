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
        // The Keychain read is async (see `refresh()`): window construction must not block
        // on securityd. `connected` fills in moments later and `changed()` re-paints the
        // toolbar and panels; every consumer already listens for `didChangeNotification`.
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
        // The save just succeeded, so this provider is connected now: update the published
        // state at once rather than wait for the async refresh to re-read the Keychain.
        if !connected.contains(provider) { connected.append(provider) }
        refresh()
        changed()
    }

    /// Forgets `provider`'s key, and the selection if it was the active one.
    func disconnect(_ provider: AIProvider) {
        credentialStore.remove(for: provider)
        connected.removeAll { $0 == provider }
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

    /// Reads every provider's key off the main actor, then publishes what is connected.
    ///
    /// Synchronous `refresh()` blocked the main actor on `SecItemCopyMatching`'s decrypt
    /// to securityd (minutes, cold Keychain) inside window construction; the async form
    /// keeps the UI responsive. The returned state is only published if no newer
    /// refresh has started, so a stale read can't undo a connect made while it ran.
    private func refresh() {
        let store = credentialStore
        refreshGeneration += 1
        let generation = refreshGeneration
        Task { @MainActor [weak self] in
            var found: [AIProvider] = []
            for provider in AIProvider.allCases where await store.credentialsAsync(for: provider) != nil {
                found.append(provider)
            }
            guard let self, generation == refreshGeneration else { return }
            self.isLoaded = true
            self.connected = found
            self.changed()
        }
    }

    /// Waits until the in-flight Keychain read (started by `init` or a connect) has
    /// published `connected`. Tests use it so they don't race the async read.
    func waitUntilLoaded() async {
        while !isLoaded {
            await Task.yield()
        }
    }

    /// Whether the first Keychain read has finished. Until then `connected` is empty
    /// optimistically — the panels start disabled and enable themselves via
    /// `didChangeNotification` when the read lands.
    private var isLoaded = false

    private var refreshGeneration = 0

    private func changed() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
