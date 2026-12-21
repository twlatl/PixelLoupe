import AppKit

/// The input half of an AI panel: a text field, a Submit button and a status line, shared by
/// the Develop and Library panels (RAW-340).
///
/// The field submits on Return (Enter) as well as with the button. While a request runs the
/// button and field disable and a spinner shows; the status line reports the outcome. The
/// caller decides what a prompt does and sets `onSubmit`.
final class AIPromptView: NSView {
    let field = NSTextField()
    private let submitButton = NSButton(title: String(localized: "Submit"), target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")

    /// The prompt the user submitted, trimmed. `nil` when empty.
    var onSubmit: ((String) -> Void)?

    /// Whether the field and button respond. A panel with no photo (Develop) or no provider
    /// disables them and explains why in the status line.
    var isEnabled = true {
        didSet {
            field.isEnabled = isEnabled && !isWorking
            submitButton.isEnabled = isEnabled && !isWorking
        }
    }

    private var isWorking = false {
        didSet {
            field.isEnabled = isEnabled && !isWorking
            submitButton.isEnabled = isEnabled && !isWorking
            spinner.isDisplayedWhenStopped = false
            spinner.isHidden = !isWorking
            if isWorking { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        }
    }

    /// The status line's text: the result, or why the field is disabled.
    var status: String {
        get { statusLabel.stringValue }
        set { statusLabel.stringValue = newValue }
    }

    init() {
        super.init(frame: .zero)
        setAccessibilityIdentifier("aiPrompt")

        field.placeholderString = String(localized: "Ask AI…")
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.delegate = self
        field.setAccessibilityLabel(String(localized: "AI prompt"))
        field.setAccessibilityIdentifier("aiPromptField")
        field.translatesAutoresizingMaskIntoConstraints = false

        submitButton.bezelStyle = .rounded
        submitButton.target = self
        submitButton.action = #selector(submit(_:))
        submitButton.setAccessibilityLabel(String(localized: "Submit AI prompt"))
        submitButton.setAccessibilityIdentifier("aiSubmitButton")
        submitButton.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        spinner.controlSize = .small
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.setAccessibilityIdentifier("aiStatus")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [field, submitButton, spinner])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        spinner.isHidden = true

        let stack = NSStackView(views: [row, statusLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Begins a request: spins and disables, clearing any previous status.
    func beginWork() {
        isWorking = true
        status = ""
    }

    /// Ends a request with `message` in the status line.
    func endWork(message: String) {
        isWorking = false
        status = message
    }

    func focus() {
        window?.makeFirstResponder(field)
    }

    @objc private func submit(_ sender: Any?) {
        let prompt = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, isEnabled, !isWorking else { return }
        onSubmit?(prompt)
    }
}

extension AIPromptView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.insertNewline(_:)) {
            submit(control)
            return true
        }
        return false
    }
}
