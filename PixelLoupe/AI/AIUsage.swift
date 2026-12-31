import Foundation
import Synchronization

/// The tokens a provider says it used, which is what it bills for (RAW-340).
nonisolated struct AIUsage: Equatable, Sendable {
    /// What was sent: the instructions, the prompt and any pictures.
    var input = 0
    /// What came back, the model's thinking included.
    var output = 0

    /// For an AI panel's status line, or `nil` when nothing was reported.
    var summary: String? {
        guard input > 0 || output > 0 else { return nil }
        return String(localized: "Tokens: \(input.formatted()) in, \(output.formatted()) out.")
    }

    /// The counts in a provider's response, in either Anthropic's or the OpenAI-compatible shape.
    init(response: [String: Any]) {
        let usage = response["usage"] as? [String: Any] ?? [:]
        func count(_ key: String) -> Int { usage[key] as? Int ?? 0 }
        if usage["prompt_tokens"] != nil {
            input = count("prompt_tokens")
            // xAI counts thinking in the total but not in completion_tokens.
            output = max(count("completion_tokens"), count("total_tokens") - input)
        } else {
            input = count("input_tokens") + count("cache_creation_input_tokens") + count("cache_read_input_tokens")
            output = count("output_tokens")
        }
    }

    init(input: Int = 0, output: Int = 0) {
        self.input = input
        self.output = output
    }
}

/// Adds up the tokens of one panel request, which may take many calls to the provider, several at once.
/// ``AIClient`` reports to the meter of the task it runs in.
nonisolated final class AIUsageMeter: Sendable {
    @TaskLocal static var current: AIUsageMeter?

    private let usage = Mutex(AIUsage())

    var total: AIUsage { usage.withLock { $0 } }

    func add(_ more: AIUsage) {
        usage.withLock {
            $0.input += more.input
            $0.output += more.output
        }
    }
}
