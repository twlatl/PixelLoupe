import AppKit

/// The input half of an AI panel: a wrapping text field, a Submit button and a status line, shared
/// by the Develop and Library panels (RAW-340).
///
/// Return submits and Option-Return starts a new line. While a request runs the field disables, the
/// button cancels and a spinner shows; the status line reports how it went.
final class AIPromptView: NSView {
    let field = NSTextField()
    let button = NSButton(title: String(localized: "Submit"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    /// The prompt the user submitted, trimmed and not empty.
    var onSubmit: ((String) -> Void)?
    /// The user asked to stop the request that's running.
    var onCancel: (() -> Void)?

    /// Whether there's something for a prompt to act on. A panel without it says why in the status line.
    var isEnabled = true {
        didSet { update() }
    }

    private(set) var isWorking = false {
        didSet { update() }
    }

    /// The status line's text: the result, progress, or why the field is disabled.
    var status: String {
        get { statusLabel.stringValue }
        set {
            statusLabel.stringValue = newValue
            statusLabel.isHidden = newValue.isEmpty
        }
    }

    init(placeholder: String) {
        super.init(frame: .zero)
        setAccessibilityIdentifier("aiPrompt")

        field.placeholderString = placeholder
        field.delegate = self
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = false
        field.maximumNumberOfLines = 0
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.setAccessibilityLabel(String(localized: "AI prompt"))
        field.setAccessibilityIdentifier("aiPromptField")

        button.target = self
        button.action = #selector(buttonPressed(_:))
        button.setAccessibilityIdentifier("aiSubmitButton")

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.isSelectable = true
        statusLabel.isHidden = true
        statusLabel.setAccessibilityIdentifier("aiStatus")

        for view in [field, button, spinner, statusLabel] as [NSView] {
            // Long text wraps in the sidebar's width instead of widening it.
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [spinner, spacer, button])
        row.spacing = 8

        let stack = NSStackView(views: [field, row, statusLabel])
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
            field.widthAnchor.constraint(equalTo: stack.widthAnchor),
            field.heightAnchor.constraint(equalToConstant: 58),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Begins a request, showing `message` while it runs.
    func beginWork(message: String) {
        isWorking = true
        status = message
    }

    /// Ends a request with `message` in the status line.
    func endWork(message: String) {
        isWorking = false
        status = message
    }

    func focus() {
        window?.makeFirstResponder(field)
    }

    private func update() {
        field.isEnabled = isEnabled && !isWorking
        button.isEnabled = isWorking || isEnabled
        button.title = isWorking ? String(localized: "Cancel") : String(localized: "Submit")
        if isWorking { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func buttonPressed(_ sender: Any?) {
        if isWorking { onCancel?() } else { submit() }
    }

    private func submit() {
        let prompt = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, isEnabled, !isWorking else { return }
        onSubmit?(prompt)
    }
}

extension AIPromptView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        submit()
        return true
    }
}
