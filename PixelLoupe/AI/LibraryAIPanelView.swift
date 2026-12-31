import AppKit
import CoreData

/// The Library module's AI panel (RAW-340): a request such as "photos of airplanes", answered by
/// selecting those photos among the ones the grid is showing. It sits below the Location panel and
/// shows only while a provider is connected.
final class LibraryAIPanelView: NSView {
    let promptView = AIPromptView(placeholder: String(localized: "Select photos of airplanes"))

    var connections = AIConnections.shared
    var client: any AIChatting = AIClient()

    /// The photos the grid is showing, which is what a request is about.
    var scope: () -> [NSManagedObjectID] = { [] }
    /// Selects the matches.
    var onSelect: (([NSManagedObjectID]) -> Void)?

    private let store: CatalogStore
    private(set) var task: Task<Void, Never>?

    init(store: CatalogStore) {
        self.store = store
        super.init(frame: .zero)
        setAccessibilityIdentifier("aiLibraryPanel")
        promptView.setAccessibilityIdentifier("aiLibraryPrompt")
        promptView.onSubmit = { [weak self] prompt in self?.submit(prompt) }
        promptView.onCancel = { [weak self] in self?.cancel() }

        let caption = NSTextField(wrappingLabelWithString: String(localized: "Selects from the photos shown. Describing what’s in a picture sends small copies of those photos to your AI provider."))
        caption.textColor = .tertiaryLabelColor
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [promptView, caption])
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
            promptView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            caption.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func focus() {
        promptView.focus()
    }

    private func cancel() {
        task?.cancel()
        task = nil
        promptView.endWork(message: "")
    }

    private func submit(_ prompt: String) {
        guard let provider = connections.activeProvider else { return }
        let shown = scope()
        guard !shown.isEmpty else {
            promptView.status = String(localized: "There are no photos shown to choose from.")
            return
        }
        cancel()
        promptView.beginWork(message: String(localized: "Asking \(provider.displayName)…"))
        let searcher = AILibrarySearcher(store: store, client: client)
        task = Task { [weak self] in
            let message: String
            do {
                let result = try await searcher.search(prompt, in: shown, provider: provider) { done, total in
                    guard !Task.isCancelled else { return }
                    self?.promptView.status = String(localized: "Looking at photos: \(done) of \(total)…")
                }
                try Task.checkCancellation()
                if !result.matches.isEmpty { self?.onSelect?(result.matches) }
                message = Self.summary(of: result)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            guard let self else { return }
            task = nil
            promptView.endWork(message: message)
        }
    }

    static func summary(of result: AILibrarySearcher.Result) -> String {
        var summary = switch result.matches.count {
        case 0: String(localized: "No photos matched.")
        case 1: String(localized: "Selected 1 photo.")
        default: String(localized: "Selected \(result.matches.count) photos.")
        }
        if result.skipped > 0 {
            summary += " " + String(localized: "Only the first \(AILibrarySearcher.visualLimit) were looked at; filter the grid to search the rest.")
        }
        return summary
    }
}
