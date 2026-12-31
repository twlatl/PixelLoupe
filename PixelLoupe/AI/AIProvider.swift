import Foundation

/// An AI provider PixelLoupe can ask for help with Develop edits and Library search (RAW-340).
///
/// Each provider is reached with an API key from its own developer console: no OAuth client is
/// registered for PixelLoupe, and the consumer sign-in pages (claude.ai, chatgpt.com, grok.com) do
/// not issue tokens an app can call an API with. Settings ▸ AI takes the key, and it stays in the
/// Keychain (see ``AICredentialStore``).
nonisolated enum AIProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case claude
    case chatgpt
    case grok

    var id: Self { self }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        case .grok: "Grok"
        }
    }

    /// The company behind it, for saying where photos and prompts are sent.
    var companyName: String {
        switch self {
        case .claude: "Anthropic"
        case .chatgpt: "OpenAI"
        case .grok: "xAI"
        }
    }

    /// Where the API key is made.
    var apiKeysURL: URL {
        switch self {
        case .claude: URL(string: "https://platform.claude.com/settings/keys")!
        case .chatgpt: URL(string: "https://platform.openai.com/api-keys")!
        case .grok: URL(string: "https://console.x.ai/team/default/api-keys")!
        }
    }

    /// The API's base, without the endpoint path.
    var baseURL: URL {
        switch self {
        case .claude: URL(string: "https://api.anthropic.com")!
        case .chatgpt: URL(string: "https://api.openai.com")!
        case .grok: URL(string: "https://api.x.ai")!
        }
    }

    /// The models that can be picked for a request, the default first. Each takes images, and ChatGPT's and
    /// Claude's are all reached the same way as their default. Providers retire models, after which every
    /// request to one fails, so check these at each release.
    var models: [AIModel] {
        switch self {
        case .claude:
            [
                AIModel(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", detail: String(localized: "Balances quality and cost")),
                AIModel(id: "claude-opus-5-6", name: "Claude Opus 5.6", detail: String(localized: "More capable, costs more")),
                AIModel(id: "claude-fable-5-2", name: "Claude Fable 5.2", detail: String(localized: "Most capable, costs the most")),
                AIModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", detail: String(localized: "Fastest, costs the least")),
            ]
        case .chatgpt:
            [
                AIModel(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", detail: String(localized: "Balances quality and cost")),
                AIModel(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", detail: String(localized: "Most capable, costs the most")),
                AIModel(id: "gpt-6.1-terra", name: "GPT-6.1 Terra", detail: String(localized: "Faster, costs less")),
                AIModel(id: "gpt-6-luna", name: "GPT-6 Luna", detail: String(localized: "Fastest, costs the least")),
            ]
        case .grok:
            [
                AIModel(id: "grok-4.7", name: "Grok 4.7", detail: String(localized: "Most capable")),
                AIModel(id: "grok-4.3", name: "Grok 4.3", detail: String(localized: "Faster, costs less")),
            ]
        }
    }

    var defaultModel: AIModel { models[0] }
}

/// One of a provider's models.
nonisolated struct AIModel: Equatable, Sendable, Identifiable {
    /// What the provider's API calls it.
    let id: String
    let name: String
    /// How it compares with the provider's others.
    let detail: String
}

/// Why an AI request didn't get an answer.
nonisolated enum AIError: LocalizedError, Equatable {
    /// No key is stored for the provider.
    case notConnected(AIProvider)
    /// The key entered to connect a provider was empty.
    case emptyKey(AIProvider)
    /// The provider answered with an HTTP error. `detail` is the provider's own message
    /// when it sent one ("invalid x-api-key", "model not found", …), else `nil`.
    case refused(AIProvider, Int, detail: String? = nil)
    /// The answer wasn't in the shape the provider promises.
    case unexpectedResponse(AIProvider)
    /// The provider declined to answer.
    case declined(AIProvider)
    /// The answer was cut off before it was complete.
    case truncated(AIProvider)

    var errorDescription: String? {
        switch self {
        case .notConnected(let provider):
            String(localized: "Connect \(provider.displayName) in Settings ▸ AI first.")
        case .emptyKey(let provider):
            String(localized: "Enter a \(provider.displayName) API key first.")
        case .refused(let provider, let status, let detail):
            if let detail, !detail.isEmpty {
                String(localized: "\(provider.displayName) refused the request (\(status)): \(detail)")
            } else {
                String(localized: "\(provider.displayName) refused the request (\(status)). Check the API key in Settings ▸ AI.")
            }
        case .unexpectedResponse(let provider):
            String(localized: "\(provider.displayName) sent an unexpected response.")
        case .declined(let provider):
            String(localized: "\(provider.displayName) declined that request.")
        case .truncated(let provider):
            String(localized: "\(provider.displayName)’s answer was cut off. Try a simpler request.")
        }
    }
}
