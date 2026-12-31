import AppKit

/// A collapsible section of the Adjust panel: disclosure arrow, icon and title, then Reset, an
/// optional Auto button and the on/off circle, with the section's controls below.
final class AdjustmentSectionView: NSView {
    let contentStack = NSStackView()

    var onReset: (() -> Void)?
    var onAuto: (() -> Void)?
    var onToggle: (() -> Void)?
    /// It was opened or closed.
    var onExpansionChange: (() -> Void)?

    let title: String
    private let disclosureButton = NSButton()
    private let resetButton = NSButton()
    private let autoButton = NSButton(title: String(localized: "AUTO"), target: nil, action: nil)
    private let toggleButton = NSButton()
    private let separator = NSBox()
    private var header: NSStackView?

    /// Set apart from the photo's sections (a mask's are "Mask."), so each remembers its own.
    private let scope: String
    private let isCompact: Bool
    private var expandedKey: String { "AdjustSectionExpanded.\(scope)\(title)" }

    private(set) var isExpanded: Bool {
        get {
            Defaults.store.object(forKey: expandedKey) as? Bool ?? false
        }
        set {
            Defaults.store.set(newValue, forKey: expandedKey)
            updateExpansion()
        }
    }

    /// `hasToggle`: whether it has an on/off circle (a section holding another panel, such as Presets, doesn't).
    /// `contentInsets`: around the controls, which line up with the title unless they need the whole width.
    /// `isCompact`: takes as little height as it can while it's open, without the line under it, where every point counts.
    /// `formerTitle`: what the section was called before a rename, so it stays open or closed as it was.
    init(title: String, symbolName: String, hasAuto: Bool = false, hasToggle: Bool = true, expandedByDefault: Bool = false, scope: String = "",
         formerTitle: String? = nil, contentInsets: NSEdgeInsets = NSEdgeInsets(top: 4, left: 26, bottom: 10, right: 0), isCompact: Bool = false) {
        self.title = title
        self.scope = scope
        self.isCompact = isCompact
        super.init(frame: .zero)
        if Defaults.store.object(forKey: expandedKey) == nil {
            let formerKey = formerTitle.map { "AdjustSectionExpanded.\(scope)\($0)" }
            let former = formerKey.flatMap { Defaults.store.object(forKey: $0) as? Bool }
            Defaults.store.set(former ?? expandedByDefault, forKey: expandedKey)
        }
        setAccessibilityIdentifier("adjustSection.\(scope)\(title)")

        disclosureButton.bezelStyle = .disclosure
        disclosureButton.setButtonType(.pushOnPushOff)
        disclosureButton.title = ""
        disclosureButton.target = self
        disclosureButton.action = #selector(toggleExpanded(_:))
        disclosureButton.setAccessibilityLabel(String(localized: "Show \(title) options"))

        let icon = NSImageView(image: Self.symbol(symbolName, fallback: "slider.horizontal.3"))
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor

        let titleButton = NSButton(title: title, target: self, action: #selector(toggleExpanded(_:)))
        titleButton.isBordered = false
        titleButton.font = .systemFont(ofSize: 15, weight: .regular)
        titleButton.contentTintColor = .labelColor
        titleButton.setAccessibilityIdentifier("adjustSectionTitle.\(title)")

        resetButton.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: String(localized: "Reset \(title)"))
        resetButton.isBordered = false
        resetButton.contentTintColor = .secondaryLabelColor
        resetButton.toolTip = String(localized: "Reset \(title)")
        resetButton.target = self
        resetButton.action = #selector(reset(_:))

        autoButton.bezelStyle = .push
        autoButton.controlSize = .mini
        autoButton.font = .systemFont(ofSize: 9, weight: .semibold)
        autoButton.toolTip = String(localized: "Automatically adjust \(title)")
        autoButton.target = self
        autoButton.action = #selector(auto(_:))
        autoButton.isHidden = !hasAuto
        autoButton.setAccessibilityIdentifier("auto.\(title)")

        toggleButton.isBordered = false
        toggleButton.imagePosition = .imageOnly
        toggleButton.target = self
        toggleButton.action = #selector(toggle(_:))
        toggleButton.setAccessibilityIdentifier("toggle.\(title)")
        toggleButton.isHidden = !hasToggle

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [disclosureButton, icon, titleButton, spacer, resetButton, autoButton, toggleButton])
        header.spacing = 6
        header.setCustomSpacing(10, after: icon)
        self.header = header

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 10
        contentStack.edgeInsets = contentInsets

        separator.boxType = .separator

        let stack = NSStackView(views: [header, contentStack, separator])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        if isCompact { stack.setCustomSpacing(3, after: header) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            contentStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        updateExpansion()
        setState(isModified: false, isApplied: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func symbol(_ name: String, fallback: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
            ?? NSImage()
    }

    /// Puts `view` in the header, right of the title (such as Denoise's progress bar).
    func addHeaderAccessory(_ view: NSView) {
        guard let header, let index = header.arrangedSubviews.firstIndex(where: { $0 is NSButton && $0 !== disclosureButton }) else { return }
        header.insertArrangedSubview(view, at: index + 1)
    }

    /// Adds a control spanning the width of the section.
    func addControl(_ view: NSView) {
        contentStack.addArrangedSubview(view)
        view.widthAnchor.constraint(
            equalTo: contentStack.widthAnchor, constant: -contentStack.edgeInsets.left
        ).isActive = true
    }

    /// Adds a control spanning the width of the section, at `index` among the controls already there.
    func insertControl(_ view: NSView, at index: Int) {
        contentStack.insertArrangedSubview(view, at: index)
        view.widthAnchor.constraint(
            equalTo: contentStack.widthAnchor, constant: -contentStack.edgeInsets.left
        ).isActive = true
    }

    /// `isModified`: differs from defaults (shows Reset). `isApplied`: currently affects the photo.
    func setState(isModified: Bool, isApplied: Bool) {
        resetButton.isHidden = !isModified
        toggleButton.image = NSImage(
            systemSymbolName: isApplied ? "checkmark.circle.fill" : "circle",
            accessibilityDescription: isApplied ? String(localized: "\(title) on") : String(localized: "\(title) off")
        )
        toggleButton.contentTintColor = isApplied ? Accent.color : .tertiaryLabelColor
        toggleButton.toolTip = isApplied ? String(localized: "Turn off \(title)") : String(localized: "Turn on \(title)")
        toggleButton.setAccessibilityValue(isApplied ? String(localized: "on") : String(localized: "off"))
    }

    /// Opens the section, for a control that jumps straight to it (the toolbar's sparkle).
    func expand() {
        if !isExpanded { isExpanded = true }
    }

    private func updateExpansion() {
        let expanded = isExpanded
        disclosureButton.state = expanded ? .on : .off
        contentStack.isHidden = !expanded
        separator.isHidden = isCompact && expanded
    }

    @objc private func toggleExpanded(_ sender: Any?) {
        isExpanded.toggle()
        onExpansionChange?()
        guard isExpanded else { return }
        // Bring newly revealed controls into view once layout has caught up.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            superview?.layoutSubtreeIfNeeded()
            scrollToVisible(bounds)
        }
    }

    @objc private func reset(_ sender: Any?) { onReset?() }
    @objc private func auto(_ sender: Any?) { onAuto?() }
    @objc private func toggle(_ sender: Any?) { onToggle?() }
}
