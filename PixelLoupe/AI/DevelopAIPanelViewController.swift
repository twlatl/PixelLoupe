import AppKit

/// The Develop module's AI panel (RAW-340): an instruction about the selected photo, answered
/// by the active AI provider as an `AIEditPlan` and applied through the normal undoable edit
/// path, exactly like a preset.
///
/// It lives in the Adjust panel, as an embedded section after Lens Corrections. With no
/// provider connected, or no photo shown, the field disables and says why.
final class DevelopAIPanelViewController: NSViewController {
    let promptView = AIPromptView()

    /// What the panel asks the provider for a prompt. `nil` falls back to a live `AIClient`.
    var client: (any AIChatting)?
    /// Which provider to ask. `nil` asks the connections' active provider.
    var provider: AIProvider?

    private let connections: AIConnections
    private var task: Task<Void, Never>?
    /// Bumped by every submit; a task that finishes after a newer submit returns without
    /// touching the view, since the newer one already called `beginWork()`.
    private var submission = 0

    init(connections: AIConnections = .shared) {
        self.connections = connections
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = promptView
        promptView.setAccessibilityIdentifier("aiDevelopPanel")
        promptView.onSubmit = { [weak self] prompt in self?.submit(prompt) }
        promptView.status = String(localized: "Describe an edit, e.g. “brighten the shadows and warm the white balance”.")
        refresh()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(connectionsDidChange(_:)), name: AIConnections.didChangeNotification, object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Whether the panel can run a prompt: a provider is connected and a photo is shown.
    var hasPhoto = false {
        didSet { if hasPhoto != oldValue { refresh() } }
    }

    /// The photo's current settings, read when a prompt is submitted.
    var currentAdjustments: () -> PhotoAdjustments? = { nil }

    /// Applies an AI edit as one undoable step, named after the instruction.
    var onApply: ((_ settings: PhotoAdjustments, _ actionName: String) -> Void)?

    private func refresh() {
        if !connections.anyConnected {
            promptView.isEnabled = false
            promptView.status = String(localized: "Connect an AI provider in Settings ▸ AI to use this panel.")
        } else if !hasPhoto {
            promptView.isEnabled = false
            promptView.status = String(localized: "Select a photo to describe an edit for it.")
        } else {
            promptView.isEnabled = true
            if promptView.status.isEmpty {
                promptView.status = String(localized: "Describe an edit, e.g. “brighten the shadows and warm the white balance”.")
            }
        }
    }

    @objc private func connectionsDidChange(_ notification: Notification) {
        refresh()
    }

    /// Expands and focuses the panel, for the toolbar's sparkle.
    func focus() {
        loadViewIfNeeded()
        promptView.focus()
    }

    private func submit(_ prompt: String) {
        guard let provider = provider ?? connections.activeProvider else {
            promptView.isEnabled = false
            promptView.status = String(localized: "Connect an AI provider in Settings ▸ AI first.")
            return
        }
        guard let current = currentAdjustments() else { return }
        task?.cancel()
        submission += 1
        let mine = submission
        promptView.beginWork()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await (client ?? AIClient.live()).chat([
                    AIChatMessage(.system, AIEditPlan.systemPrompt),
                    AIChatMessage(.user, prompt),
                ], provider: provider)
                guard mine == submission else { return }
                guard !Task.isCancelled, let plan = AIEditPlan.parse(answer) else {
                    promptView.endWork(message: String(localized: "\(provider.displayName) didn't return an edit. Try rephrasing."))
                    return
                }
                let applied = plan.applying(to: current)
                guard applied != current else {
                    promptView.endWork(message: String(localized: "Nothing to change for that instruction."))
                    return
                }
                onApply?(applied, String(localized: "AI: \(prompt)"))
                promptView.endWork(message: String(localized: "Applied with \(provider.displayName). Undo with ⌘Z."))
            } catch let error as AIError {
                promptView.endWork(message: error.localizedDescription)
            } catch is CancellationError {
                // Superseded by a newer prompt (which owns the spinner now), or cancelled
                // outright — only a current task ends the work.
                if mine == submission { promptView.endWork(message: "") }
            } catch {
                promptView.endWork(message: String(localized: "The request didn't go through. Check your connection and try again."))
            }
        }
    }
}
