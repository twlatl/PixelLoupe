import Foundation

/// One message of the chat a provider is asked.
nonisolated struct AIChatMessage: Sendable {
    enum Role: String, Sendable { case system, user }

    /// A message is text and pictures in order, so each picture can have its label before it.
    enum Part: Sendable {
        case text(String)
        case jpeg(Data)
    }

    var role: Role
    var parts: [Part]

    init(_ role: Role, _ text: String) {
        self.init(role, [.text(text)])
    }

    init(_ role: Role, _ parts: [Part]) {
        self.role = role
        self.parts = parts
    }

    /// The message's words, without its pictures.
    var text: String {
        parts.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }
}

/// A provider's chat: text and pictures in, text out. `AIClient` is the live one; tests inject a stub.
nonisolated protocol AIChatting: Sendable {
    func chat(_ messages: [AIChatMessage], provider: AIProvider, model: AIModel) async throws -> String
}

extension AIChatting {
    /// Asks the provider's default model.
    nonisolated func chat(_ messages: [AIChatMessage], provider: AIProvider) async throws -> String {
        try await chat(messages, provider: provider, model: provider.defaultModel)
    }
}

/// The wire an `AIClient` sends on: `URLSession` in the app, a canned one in tests.
nonisolated protocol AITransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: AITransport {}

/// Talks to the three providers over their HTTP APIs, off the main thread.
///
/// Each provider speaks its own dialect, but all three take a system instruction and a user
/// message and answer with text. The calls are deliberately plain `URLSession` requests with the
/// key in a header: no SDK, no OAuth dance (see `AIProvider`).
nonisolated struct AIClient: AIChatting {
    /// How long one request may take. Looking at a batch of photos can take a while.
    static let timeout: TimeInterval = 180
    /// Statuses that mean "not now": worth waiting and asking again.
    private static let busyStatuses: Set<Int> = [429, 500, 502, 503, 529]
    /// Enough to outlast a provider's per-minute limit, which a search of thousands of photos meets.
    private static let retries = 6

    private let transport: any AITransport
    private let credentialStore: any AICredentialStore

    init(transport: any AITransport = URLSession.shared, credentialStore: any AICredentialStore = KeychainAICredentialStore.shared) {
        self.transport = transport
        self.credentialStore = credentialStore
    }

    /// `@concurrent` so reading the Keychain and encoding pictures never happen on the main thread.
    @concurrent
    func chat(_ messages: [AIChatMessage], provider: AIProvider, model: AIModel) async throws -> String {
        guard let key = credentialStore.credentials(for: provider)?.apiKey, !key.isEmpty else {
            throw AIError.notConnected(provider)
        }
        switch provider {
        case .claude: return try await anthropic(messages, model: model, key: key)
        case .chatgpt, .grok: return try await chatCompletions(provider, messages, model: model, key: key)
        }
    }

    /// Asks `provider` for its model list, which costs nothing, to check that a key works before
    /// it's saved. Throws `AIError.refused` for one that doesn't.
    @concurrent
    func verify(apiKey: String, provider: AIProvider) async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.emptyKey(provider) }
        var request = request(provider, path: "v1/models", key: key)
        request.timeoutInterval = 30
        _ = try await send(request, provider: provider)
    }

    private func request(_ provider: AIProvider, path: String, key: String) -> URLRequest {
        var request = URLRequest(url: provider.baseURL.appending(path: path))
        request.timeoutInterval = Self.timeout
        if provider == .claude {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func post(_ body: [String: Any], provider: AIProvider, path: String, key: String) async throws -> [String: Any] {
        var request = request(provider, path: path, key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(request, provider: provider)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIError.unexpectedResponse(provider)
        }
        // Counted before the answer is read: a declined or cut-off one is billed too.
        AIUsageMeter.current?.add(AIUsage(response: json))
        return json
    }

    // MARK: - Anthropic (Claude)

    private func anthropic(_ messages: [AIChatMessage], model: AIModel, key: String) async throws -> String {
        let content: [[String: Any]] = messages.filter { $0.role == .user }.flatMap(\.parts).map { part in
            switch part {
            case .text(let text): ["type": "text", "text": text]
            case .jpeg(let data): ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]]
            }
        }
        let body: [String: Any] = [
            "model": model.id,
            // Room for the model's thinking as well as its answer; low effort keeps both short.
            "max_tokens": 16_000,
            "output_config": ["effort": "low"],
            "system": messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n"),
            "messages": [["role": "user", "content": content]],
        ]
        let json = try await post(body, provider: .claude, path: "v1/messages", key: key)
        switch json["stop_reason"] as? String {
        case "refusal": throw AIError.declined(.claude)
        case "max_tokens": throw AIError.truncated(.claude)
        default: break
        }
        let blocks = json["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        guard !text.isEmpty else { throw AIError.unexpectedResponse(.claude) }
        return text
    }

    // MARK: - OpenAI-compatible (ChatGPT, Grok)

    private func chatCompletions(_ provider: AIProvider, _ messages: [AIChatMessage], model: AIModel, key: String) async throws -> String {
        let body: [String: Any] = [
            "model": model.id,
            "messages": messages.map { message -> [String: Any] in
                guard message.role == .user else { return ["role": message.role.rawValue, "content": message.text] }
                let content: [[String: Any]] = message.parts.map { part in
                    switch part {
                    case .text(let text): ["type": "text", "text": text]
                    case .jpeg(let data): ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(data.base64EncodedString())"]]
                    }
                }
                return ["role": message.role.rawValue, "content": content]
            },
        ]
        let json = try await post(body, provider: provider, path: "v1/chat/completions", key: key)
        let choice = (json["choices"] as? [[String: Any]])?.first
        if choice?["finish_reason"] as? String == "length" { throw AIError.truncated(provider) }
        let message = choice?["message"] as? [String: Any]
        if message?["refusal"] is String { throw AIError.declined(provider) }
        guard let text = message?["content"] as? String, !text.isEmpty else { throw AIError.unexpectedResponse(provider) }
        return text
    }

    // MARK: - Sending

    private func send(_ request: URLRequest, provider: AIProvider) async throws -> Data {
        var attempt = 0
        while true {
            let data: Data, response: URLResponse
            do {
                (data, response) = try await transport.data(for: request)
            } catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) && attempt < 2 {
                attempt += 1
                continue
            }
            guard let http = response as? HTTPURLResponse else { throw AIError.unexpectedResponse(provider) }
            if (200..<300).contains(http.statusCode) { return data }
            // OpenAI answers 429 for an account with no credit too, which waiting won't fix.
            let isOutOfCredit = String(decoding: data, as: UTF8.self).contains("insufficient_quota")
            guard Self.busyStatuses.contains(http.statusCode), !isOutOfCredit, attempt < Self.retries else {
                // The provider's own words say what went wrong — a bad key, no credit, an unknown
                // model — better than a bare status number.
                throw AIError.refused(provider, http.statusCode, detail: Self.errorDetail(from: data))
            }
            attempt += 1
            let wait = http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? pow(2, Double(attempt))
            try await Task.sleep(for: .seconds(min(wait, 60)))
        }
    }

    /// The provider's error message from a refused response: Anthropic's and OpenAI's
    /// `{"error": {"message": "..."}}`, or xAI's `{"error": "..."}`.
    static func errorDetail(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let message = (json["error"] as? [String: Any])?["message"] as? String ?? json["error"] as? String
        return message?.isEmpty == false ? message : nil
    }
}

/// Reads the JSON object a provider was asked to answer with, tolerating a code fence or a stray
/// sentence around it.
nonisolated enum AIAnswer {
    static func decode<Value: Decodable>(_ type: Value.Type, from text: String) -> Value? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(type, from: Data(text[start...end].utf8))
    }
}

/// Returns a canned reply, for tests.
nonisolated struct StubAIClient: AIChatting {
    var reply: @Sendable ([AIChatMessage]) -> String

    init(reply: @escaping @Sendable ([AIChatMessage]) -> String) {
        self.reply = reply
    }

    func chat(_ messages: [AIChatMessage], provider: AIProvider, model: AIModel) async throws -> String {
        reply(messages)
    }
}
