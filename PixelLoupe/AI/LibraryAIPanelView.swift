import AppKit

/// The Library module's AI panel (RAW-340): a prompt about the library, answered by selecting
/// photos. It sits below the Location panel in the right sidebar.
///
/// Metadata prompts ("shot with the Fuji XF 35 1.4 lens") are matched locally. Anything about
/// the picture ("a person wearing a red shirt", "airplanes") is answered by the active provider
/// from each photo's title, caption and keywords, so no photo pixels leave the machine. The
/// result replaces the current selection.
final class LibraryAIPanelView: NSView {
    let promptView = AIPromptView()

    /// The prompt the user submitted, answered with the photo IDs to select.
    var onSubmit: ((_ prompt: String) async throws -> [NSManagedObjectID])?

    /// What to do with the matched IDs. The inspector sets this to select them.
    var onSelect: (([NSManagedObjectID]) -> Void)?

    /// The examples shown under the field.
    private let examplesLabel = NSTextField(labelWithString: "")

    private var task: Task<Void, Never>?
    /// Bumped by every submit; a task that finishes after a newer submit returns without
    /// touching the view, since the newer one already called `beginWork()`.
    private var submission = 0

    init() {
        super.init(frame: .zero)
        setAccessibilityIdentifier("aiLibraryPanel")
        promptView.setAccessibilityIdentifier("aiLibraryPrompt")

        examplesLabel.textColor = .secondaryLabelColor
        examplesLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        examplesLabel.lineBreakMode = .byWordWrapping
        examplesLabel.setAccessibilityIdentifier("aiExamples")
        examplesLabel.stringValue = AILibrarySearch.examples
            .map { "“\($0)”" }.joined(separator: "\n")

        promptView.onSubmit = { [weak self] prompt in self?.submit(prompt) }
        promptView.status = String(localized: "Ask for photos, e.g. “select photos of airplanes”.")
        promptView.translatesAutoresizingMaskIntoConstraints = false
        examplesLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [promptView, examplesLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            examplesLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { task?.cancel() }

    /// Expands and focuses the panel, for the toolbar's sparkle.
    func focus() {
        promptView.focus()
    }

    /// Whether the field responds; the inspector sets this when no provider is connected.
    var isEnabled: Bool {
        get { promptView.isEnabled }
        set { promptView.isEnabled = newValue }
    }

    var status: String {
        get { promptView.status }
        set { promptView.status = newValue }
    }

    private func submit(_ prompt: String) {
        guard let onSubmit else { return }
        task?.cancel()
        submission += 1
        let mine = submission
        promptView.beginWork()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let ids = try await onSubmit(prompt)
                guard mine == submission else { return }
                promptView.endWork(message: ids.count == 1
                    ? String(localized: "Selected 1 photo.")
                    : String(localized: "Selected \(ids.count) photos."))
                onSelect?(ids)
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
