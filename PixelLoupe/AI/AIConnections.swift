import Foundation
import Observation

/// Which AI providers are connected, and the one prompts go to when several are (RAW-340).
///
/// Every change is broadcast with `didChangeNotification`, so the toolbar's sparkle and the AI panels
/// appear and disappear with it. The chosen provider is remembered in `Defaults`, like the other
/// preferences.
@Observable
@MainActor
final class AIConnections {
    static let shared = AIConnections(credentialStore: defaultStore)

    static let didChangeNotification = Notification.Name("AIConnectionsDidChange")

    private static let selectedProviderKey = "AISelectedProvider"
    private static func modelKey(_ provider: AIProvider) -> String { "AIModel.\(provider.rawValue)" }

    /// The Keychain, except while hosting unit tests, which mustn't read the user's keys.
    private static var defaultStore: any AICredentialStore {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            ? KeychainAICredentialStore.shared : InMemoryAICredentialStore()
    }

    let credentialStore: any AICredentialStore
    private let defaults: UserDefaults

    /// Providers with a key stored, in `AIProvider.allCases` order.
    private(set) var connected: [AIProvider]

    /// The provider prompts go to when several are connected. `nil` uses the first connected one.
    private(set) var selectedProvider: AIProvider?

    /// The model picked for each provider that has had one picked.
    private var chosenModels: [AIProvider: String]

    init(credentialStore: any AICredentialStore, defaults: UserDefaults = Defaults.store) {
        self.credentialStore = credentialStore
        self.defaults = defaults
        connected = AIProvider.allCases.filter(credentialStore.hasCredentials)
        chosenModels = Dictionary(uniqueKeysWithValues: AIProvider.allCases.compactMap { provider in
            defaults.string(forKey: Self.modelKey(provider)).map { (provider, $0) }
        })
        selectedProvider = defaults.string(forKey: Self.selectedProviderKey).flatMap(AIProvider.init(rawValue:))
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

    /// Stores `apiKey` for `provider` and makes it the active one. Settings checks the key with the
    /// provider first (``AIClient/verify(apiKey:provider:)``).
    func connect(_ provider: AIProvider, apiKey: String) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.emptyKey(provider) }
        try credentialStore.save(AICredentials(apiKey: key), for: provider)
        connected = AIProvider.allCases.filter { $0 == provider || connected.contains($0) }
        select(provider)
    }

    /// Forgets `provider`'s key, and the selection if it was the active one.
    func disconnect(_ provider: AIProvider) {
        credentialStore.remove(for: provider)
        connected.removeAll { $0 == provider }
        if selectedProvider == provider {
            selectedProvider = nil
            defaults.removeObject(forKey: Self.selectedProviderKey)
        }
        changed()
    }

    /// Makes `provider` the one prompts go to.
    func select(_ provider: AIProvider) {
        guard isConnected(provider) else { return }
        selectedProvider = provider
        defaults.set(provider.rawValue, forKey: Self.selectedProviderKey)
        changed()
    }

    /// The model `provider`'s prompts run on: the one picked, while it's still offered, else its default.
    func model(for provider: AIProvider) -> AIModel {
        provider.models.first { $0.id == chosenModels[provider] } ?? provider.defaultModel
    }

    /// Runs prompts on `model` from now on, which also makes its provider the active one.
    func choose(_ model: AIModel, for provider: AIProvider) {
        guard isConnected(provider), provider.models.contains(model) else { return }
        chosenModels[provider] = model.id
        defaults.set(model.id, forKey: Self.modelKey(provider))
        select(provider)
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
