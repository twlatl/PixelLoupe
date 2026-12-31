import AppKit
import CoreData

/// The Library module's AI panel (RAW-340): a request such as "photos of airplanes", answered by
/// selecting those photos among the ones the grid is showing. It sits below the Location panel and
/// shows only while a provider is connected.
final class LibraryAIPanelView: NSView {
    let promptView = AIPromptView(placeholder: String(localized: "Select photos of airplanes"))

    var connections = AIConnections.shared {
        didSet { promptView.connections = connections }
    }
    var client: any AIChatting = AIClient()

    /// The photos the grid is showing, which is what a request is about.
    var scope: () -> [NSManagedObjectID] = { [] }
    /// Selects the matches.
    var onSelect: (([NSManagedObjectID]) -> Void)?
    /// Shows a collection the request made.
    var onShowCollection: ((PhotoCollection) -> Void)?

    private let store: CatalogStore
    private(set) var task: Task<Void, Never>?
    /// Counts the running request's tokens.
    private var meter = AIUsageMeter()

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
        promptView.endWork(message: meter.total.summary ?? "")
    }

    private func submit(_ prompt: String) {
        guard let provider = connections.activeProvider else { return }
        let shown = scope()
        guard !shown.isEmpty else {
            promptView.status = String(localized: "There are no photos shown to choose from.")
            return
        }
        cancel()
        let model = connections.model(for: provider)
        promptView.beginWork(message: String(localized: "Asking \(model.name)…"))
        let searcher = AILibrarySearcher(store: store, client: client)
        let meter = AIUsageMeter()
        self.meter = meter
        task = Task { [weak self] in
            let message: String
            do {
                let result = try await AIUsageMeter.$current.withValue(meter) {
                    try await searcher.search(prompt, in: shown, provider: provider, model: model) { done, total in
                        guard !Task.isCancelled else { return }
                        // The count so far, to stop by if it runs higher than expected.
                        self?.promptView.status = [String(localized: "Looking at photos: \(done) of \(total)…"), meter.total.summary]
                            .compactMap { $0 }.joined(separator: " ")
                    }
                }
                try Task.checkCancellation()
                self?.finish(result)
                message = Self.summary(of: result)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            guard let self else { return }
            task = nil
            promptView.endWork(message: [message, meter.total.summary].compactMap { $0 }.joined(separator: " "))
        }
    }

    /// Makes the collection the request asked for, then selects the matches.
    private func finish(_ result: AILibrarySearcher.Result) {
        guard !result.matches.isEmpty else { return }
        if let name = result.collectionName {
            let collection = CollectionEditing(store: store).create(.collection, named: name, in: nil, photos: result.matches)
            onShowCollection?(collection)
        }
        onSelect?(result.matches)
    }

    static func summary(of result: AILibrarySearcher.Result) -> String {
        var summary = switch result.matches.count {
        case 0: String(localized: "No photos matched.")
        case 1: String(localized: "Selected 1 photo.")
        default: String(localized: "Selected \(result.matches.count) photos.")
        }
        if let name = result.collectionName, !result.matches.isEmpty {
            summary += " " + String(localized: "Added to the new collection “\(name)”.")
        }
        if result.unchecked > 0 {
            summary += " " + String(localized: "Photos not looked at: \(result.unchecked).")
        }
        if let failure = result.failure {
            summary += " " + String(localized: "The search stopped early: \(failure)")
        }
        return summary
    }
}
