import AppKit

/// What the Develop AI panel needs to know about the photo being edited.
struct AIEditContext {
    var settings: PhotoAdjustments
    var asShot: (temperature: Double, tint: Double)
    /// The photo's full size as oriented, for cropping.
    var frameSize: CGSize
    /// The photo's catalog thumbnail, which shows it as edited so far.
    var thumbnail: URL
}

/// The Develop module's AI panel (RAW-340): an instruction about the selected photo, answered by the
/// active AI provider as an `AIEditPlan` and applied through the normal undoable edit path, exactly
/// like a preset.
///
/// It lives in the Adjust panel, as an embedded section after Lens Corrections, which shows only
/// while a provider is connected.
final class DevelopAIPanelViewController: NSViewController {
    let promptView = AIPromptView(placeholder: String(localized: "Warm it up and lift the shadows"))

    /// The section holding the panel, hidden with no provider connected.
    weak var section: NSView? {
        didSet { refresh() }
    }

    var client: any AIChatting = AIClient()
    var connections = AIConnections.shared {
        didSet { promptView.connections = connections }
    }

    /// The photo being edited. Another photo cancels the request, so an answer about one photo is
    /// never applied to the next.
    var photoID: UUID? {
        didSet {
            guard photoID != oldValue else { return }
            cancel()
            refresh()
            promptView.status = ""
        }
    }

    /// The photo's current state, read when a prompt is submitted.
    var context: () -> AIEditContext? = { nil }

    /// Applies an AI edit as one undoable step, named after the instruction.
    var onApply: ((_ settings: PhotoAdjustments, _ actionName: String) -> Void)?

    private(set) var task: Task<Void, Never>?
    /// Counts the running request's tokens.
    private var meter = AIUsageMeter()

    override func loadView() {
        view = promptView
        promptView.setAccessibilityIdentifier("aiDevelopPanel")
        promptView.onSubmit = { [weak self] prompt in self?.submit(prompt) }
        promptView.onCancel = { [weak self] in self?.cancel() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(connectionsDidChange(_:)), name: AIConnections.didChangeNotification, object: nil
        )
        refresh()
    }

    private func refresh() {
        section?.isHidden = !connections.anyConnected
        promptView.isEnabled = photoID != nil
    }

    @objc private func connectionsDidChange(_ notification: Notification) {
        refresh()
    }

    /// Puts the cursor in the field, for the toolbar's sparkle.
    func focus() {
        loadViewIfNeeded()
        promptView.focus()
    }

    private func cancel() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        promptView.endWork(message: meter.total.summary ?? "")
    }

    private func submit(_ prompt: String) {
        guard let provider = connections.activeProvider, let context = context() else { return }
        cancel()
        let model = connections.model(for: provider)
        promptView.beginWork(message: String(localized: "Asking \(model.name)…"))
        let client = client
        let meter = AIUsageMeter()
        self.meter = meter
        task = Task { [weak self] in
            let message: String
            do {
                let answer = try await AIUsageMeter.$current.withValue(meter) {
                    try await Self.ask(prompt, about: context, client: client, provider: provider, model: model)
                }
                try Task.checkCancellation()
                guard let self else { return }
                message = apply(answer, to: context, prompt: prompt, provider: provider)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            guard let self else { return }
            task = nil
            promptView.endWork(message: [message, meter.total.summary].compactMap { $0 }.joined(separator: " "))
        }
    }

    @concurrent
    nonisolated private static func ask(
        _ prompt: String, about context: AIEditContext, client: any AIChatting, provider: AIProvider, model: AIModel
    ) async throws -> String {
        var parts: [AIChatMessage.Part] = []
        if let jpeg = AIThumbnail.jpeg(of: context.thumbnail, maxPixelSize: 768) { parts.append(.jpeg(jpeg)) }
        let current = AIEditPlan.describe(context.settings, asShot: context.asShot)
        parts.append(.text("Current values: \(current)\nInstruction: \(prompt)"))
        return try await client.chat(
            [AIChatMessage(.system, AIEditPlan.systemPrompt), AIChatMessage(.user, parts)], provider: provider, model: model
        )
    }

    /// Applies the provider's answer and returns what to say about it.
    private func apply(_ answer: String, to context: AIEditContext, prompt: String, provider: AIProvider) -> String {
        guard let plan = AIEditPlan.parse(answer) else {
            return String(localized: "\(provider.displayName) didn’t return an edit. Try rephrasing.")
        }
        // Edits made while the provider was thinking are kept, except to the values it changed.
        let current = self.context()?.settings ?? context.settings
        let applied = plan.applying(to: current, frameSize: context.frameSize)
        let note = plan.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard applied != current else {
            return note.isEmpty
                ? String(localized: "Nothing to change. AI can adjust the whole photo, add grain, crop and straighten.")
                : note
        }
        onApply?(applied, String(localized: "AI: \(String(prompt.prefix(40)))"))
        let done = String(localized: "Applied. Undo with ⌘Z.")
        return note.isEmpty ? done : "\(done) \(note)"
    }
}
