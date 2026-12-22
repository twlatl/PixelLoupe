import Foundation

/// One message of the chat a provider is asked.
nonisolated struct AIChatMessage: Sendable {
    enum Role: String, Sendable { case system, user }

    var role: Role
    var text: String

    init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }
}

/// A provider's chat: text in, text out. `AIClient` is the live one; tests inject a stub.
protocol AIChatting {
    func chat(_ messages: [AIChatMessage], provider: AIProvider) async throws -> String
}

/// The wire an `AIClient` sends on: `URLSession` in the app, a canned one in tests.
/// `URLSession.data(for:)` is a protocol witness on `URLSession`, not on a type, so the seam
/// is this protocol rather than a `URLSessionProtocol` the SDK doesn't offer.
protocol AITransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: AITransport {}

/// Talks to the three providers over their HTTP APIs, off the main thread.
///
/// Each provider speaks its own dialect, but all three take a system instruction and a user
/// message and answer with text. The calls are deliberately plain `URLSession` requests with the
/// key in a header: no SDK, no OAuth dance (see `AIProvider`).
nonisolated struct AIClient: AIChatting {
    private let transport: any AITransport
    private let credentialStore: any AICredentialStore

    init(transport: any AITransport = URLSession.shared, credentialStore: any AICredentialStore) {
        self.transport = transport
        self.credentialStore = credentialStore
    }

    /// The live client, against the Keychain. `@MainActor` because the store is shared state.
    @MainActor
    static func live() -> AIClient {
        AIClient(credentialStore: KeychainAICredentialStore.shared)
    }

    func chat(_ messages: [AIChatMessage], provider: AIProvider) async throws -> String {
        guard let key = credentialStore.credentials(for: provider)?.apiKey, !key.isEmpty else {
            throw AIError.notConnected(provider)
        }
        switch provider {
        case .claude: return try await anthropic(messages, key: key)
        case .chatgpt, .grok: return try await chatCompletions(provider, messages, key: key)
        }
    }

    // MARK: - Anthropic (Claude)

    private func anthropic(_ messages: [AIChatMessage], key: String) async throws -> String {
        var request = URLRequest(url: AIProvider.claude.baseURL.appending(path: "v1/messages"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": AIProvider.claude.model,
            "max_tokens": 2048,
            "system": messages.first { $0.role == .system }?.text ?? "",
            "messages": messages.filter { $0.role == .user }.map { ["role": "user", "content": $0.text] },
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(request, provider: .claude)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let blocks = json?["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw AIError.unexpectedResponse(.claude) }
        return text
    }

    // MARK: - OpenAI-compatible (ChatGPT, Grok)

    private func chatCompletions(_ provider: AIProvider, _ messages: [AIChatMessage], key: String) async throws -> String {
        var request = URLRequest(url: provider.baseURL.appending(path: "v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": provider.model,
            "temperature": 0.2,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(request, provider: provider)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = json?["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any]
        guard let text = message?["content"] as? String, !text.isEmpty else { throw AIError.unexpectedResponse(provider) }
        return text
    }

    private func send(_ request: URLRequest, provider: AIProvider) async throws -> Data {
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIError.unexpectedResponse(provider) }
        guard (200..<300).contains(http.statusCode) else {
            // The provider's own words (its `error.message`) say what went wrong — an expired
            // key, an unknown model, a bad request — better than a bare status number.
            throw AIError.refused(provider, http.statusCode, detail: Self.errorDetail(from: data))
        }
        return data
    }

    /// The provider's error message from a refused response, e.g. Anthropic's
    /// `{"error": {"message": "..."}}` or OpenAI/xAI's same shape.
    static func errorDetail(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String, !message.isEmpty else { return nil }
        return message
    }
}

/// Returns a canned reply, for tests and for trying a panel without a key.
nonisolated struct StubAIClient: AIChatting, Sendable {
    var reply: @Sendable () -> String

    init(reply: @escaping @Sendable () -> String = { "{\"exposure\": 0.5}" }) {
        self.reply = reply
    }

    func chat(_ messages: [AIChatMessage], provider: AIProvider) async throws -> String {
        reply()
    }
}
