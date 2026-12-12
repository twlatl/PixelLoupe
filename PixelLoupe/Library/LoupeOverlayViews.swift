import AppKit

/// Lightroom's info overlay (View Options, RAW-345): up to three lines over the top left of the loupe,
/// the first one larger. Clicks and drags pass through to the photo.
final class LoupeInfoOverlayView: NSStackView {
    private let lines = (0..<3).map { _ in NSTextField(labelWithString: "") }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 2
        wantsLayer = true
        for (index, line) in lines.enumerated() {
            line.font = index == 0 ? .systemFont(ofSize: 18, weight: .semibold) : .systemFont(ofSize: 12, weight: .medium)
            // White with a shadow reads over a photo and over any matte.
            line.textColor = .white
            line.lineBreakMode = .byTruncatingMiddle
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 3
            line.shadow = shadow
            addArrangedSubview(line)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("loupeInfoOverlay")
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The lines that are showing.
    private(set) var texts: [String] = []

    func show(_ texts: [String]) {
        self.texts = texts.filter { !$0.isEmpty }
        for (index, line) in lines.enumerated() {
            let text = index < texts.count ? texts[index] : ""
            line.stringValue = text
            line.isHidden = text.isEmpty
        }
        setAccessibilityValue(self.texts.joined(separator: ", "))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// "Loading…" or "Rendering…" over the loupe while the photo on show isn't at full quality yet.
final class LoupeMessageView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var showTask: Task<Void, Never>?

    /// A photo that's ready sooner than this gets no message, so moving through photos doesn't flicker.
    private static let delay = Duration.milliseconds(250)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        setAccessibilityIdentifier("loupeMessage")
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `message` shortly, or hides the message now when it's nil.
    func show(_ message: String?) {
        guard let message else {
            showTask?.cancel()
            showTask = nil
            isHidden = true
            return
        }
        label.stringValue = message
        guard isHidden, showTask == nil else { return }
        showTask = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard let self, !Task.isCancelled else { return }
            showTask = nil
            isHidden = false
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
