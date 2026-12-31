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

    /// The model asked, each of which takes images. A constant for now; a model picker can come later.
    /// Providers retire models, after which every request fails, so check these at each release.
    var model: String {
        switch self {
        case .claude: "claude-sonnet-5-6"
        case .chatgpt: "gpt-6.2-sol"
        case .grok: "grok-4.7"
        }
    }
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
