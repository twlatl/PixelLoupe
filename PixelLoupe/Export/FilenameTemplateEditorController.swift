import AppKit

/// Where a filename template is put together: typed text, with each part that's filled in as a token.
final class FilenameTokenField: NSTokenField, NSTokenFieldDelegate {
    /// A part as the token field holds it.
    private final class Token: NSObject {
        let part: FilenameTemplate.Part
        init(_ part: FilenameTemplate.Part) { self.part = part }
    }

    /// Called as the template is edited.
    var onEdit: (() -> Void)?
    /// Where the insertion point was when typing last ended, for parts inserted from a control that took the focus.
    private var lastSelection: NSRange?

    override init(frame: NSRect) {
        super.init(frame: frame)
        delegate = self
        // Typed text stays as typed: no character ends a token.
        tokenizingCharacterSet = CharacterSet()
        tokenStyle = .none
        cell?.wraps = true
        cell?.isScrollable = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var parts: [FilenameTemplate.Part] {
        get {
            (objectValue as? [Any] ?? []).compactMap { ($0 as? Token)?.part ?? ($0 as? String).map(FilenameTemplate.Part.text) }
        }
        set {
            objectValue = newValue.map { part -> Any in
                if case .text(let text) = part { text } else { Token(part) }
            }
        }
    }

    /// Puts `part` at the insertion point (or over the selection), and the insertion point after it.
    func insert(_ part: FilenameTemplate.Part) {
        let template = FilenameTemplate(parts: parts)
        let length = template.parts.reduce(0) { $0 + $1.length }
        let selection = currentEditor()?.selectedRange ?? lastSelection ?? NSRange(location: length, length: 0)
        let range = NSIntersectionRange(selection, NSRange(location: 0, length: length))
        let location = min(selection.location, length)
        abortEditing()
        parts = template.replacing(NSRange(location: location, length: range.length), with: part).parts
        window?.makeFirstResponder(self)
        currentEditor()?.selectedRange = NSRange(location: location + part.length, length: 0)
        onEdit?()
    }

    override func textDidEndEditing(_ notification: Notification) {
        lastSelection = (notification.object as? NSText)?.selectedRange
        super.textDidEndEditing(notification)
    }

    func controlTextDidChange(_ notification: Notification) { onEdit?() }

    func tokenField(_ tokenField: NSTokenField, displayStringForRepresentedObject representedObject: Any) -> String? {
        (representedObject as? Token)?.part.title ?? representedObject as? String
    }

    func tokenField(_ tokenField: NSTokenField, editingStringForRepresentedObject representedObject: Any) -> String? {
        representedObject as? String
    }

    func tokenField(_ tokenField: NSTokenField, representedObjectForEditing editingString: String) -> Any? { editingString }

    func tokenField(_ tokenField: NSTokenField, styleForRepresentedObject representedObject: Any) -> NSTokenField.TokenStyle {
        representedObject is Token ? .rounded : .none
    }
}

/// File Naming ▸ Edit…, laid out like Lightroom's Filename Template Editor: the saved templates, an example, the
/// template itself, and the parts to insert. Done uses the template, saved or not; Cancel leaves the settings alone.
final class FilenameTemplateEditorController: NSWindowController, NSTextFieldDelegate {
    let templates: FilenameTemplates
    /// The export's settings, for the example's number, custom text and extension.
    private let settings: ExportSettings
    private let example: (item: ExportItem, total: Int)?
    /// The template for Done, nil for Cancel.
    var onFinish: ((FilenameTemplate?) -> Void)?

    /// The saved template being edited (nil for Custom).
    private(set) var templateName: String?
    var template: FilenameTemplate {
        let parts = FilenameTemplate(parts: tokenField.parts).parts
        let isSaved = templateName.flatMap(templates.template(named:))?.parts == parts
        return FilenameTemplate(name: isSaved ? templateName : nil, parts: parts)
    }
    var isEdited: Bool { templateName != nil && template.name == nil }

    let presetPopUp = NSPopUpButton(frame: .zero, pullsDown: true)
    let exampleLabel = NSTextField(labelWithString: "")
    let tokenField = FilenameTokenField()
    let sequencePopUp = NSPopUpButton()
    let dateFormatBox = NSComboBox()
    let insertFilenameButton = NSButton(title: String(localized: "Insert"), target: nil, action: nil)
    let insertSequenceButton = NSButton(title: String(localized: "Insert"), target: nil, action: nil)
    let insertDateButton = NSButton(title: String(localized: "Insert"), target: nil, action: nil)
    let insertCustomTextButton = NSButton(title: String(localized: "Insert"), target: nil, action: nil)
    let doneButton = NSButton(title: String(localized: "Done"), target: nil, action: nil)

    init(settings: ExportSettings, example: (item: ExportItem, total: Int)?, templates: FilenameTemplates = .shared) {
        self.settings = settings
        self.example = example
        self.templates = templates
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380), styleMask: [.titled], backing: .buffered, defer: true)
        window.title = String(localized: "Filename Template Editor")
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("filenameTemplateEditor")
        super.init(window: window)
        buildContent()
        let template = settings.filenameTemplate ?? FilenameTemplate(startingFrom: settings)
        templateName = template.name.flatMap(templates.template(named:))?.name
        tokenField.parts = template.parts
        templateChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Changes

    private func templateChanged() {
        let template = template
        var settings = settings
        settings.renames = true
        settings.filenameTemplate = template
        exampleLabel.stringValue = example.map {
            ExportNaming.fileName(for: $0.item, index: 0, total: $0.total, settings: settings)
        } ?? ""
        doneButton.isEnabled = !template.isEmpty
        rebuildPresetMenu()
    }

    @objc private func insertFilename(_ sender: Any?) { tokenField.insert(.filename) }
    @objc private func insertCustomText(_ sender: Any?) { tokenField.insert(.customText) }
    @objc private func insertSequence(_ sender: Any?) {
        tokenField.insert(.sequence(digits: sequencePopUp.indexOfSelectedItem + FilenameTemplate.sequenceDigits.lowerBound))
    }
    @objc private func insertDate(_ sender: Any?) {
        let format = dateFormatBox.stringValue
        guard !format.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        tokenField.insert(.date(format: format))
    }

    @objc func done(_ sender: Any?) {
        window?.makeFirstResponder(nil)
        guard !template.isEmpty else { return }
        onFinish?(template)
    }

    @objc func cancel(_ sender: Any?) { onFinish?(nil) }

    // MARK: - Saved templates

    func chooseTemplate(named name: String) {
        guard let template = templates.template(named: name) else { return }
        window?.makeFirstResponder(nil)
        templateName = name
        tokenField.parts = template.parts
        templateChanged()
    }

    func saveTemplate(named name: String) throws {
        try templates.save(FilenameTemplate(name: name, parts: template.parts))
        templateName = name
        templateChanged()
    }

    private func rebuildPresetMenu() {
        let menu = NSMenu()
        // Update and Save are off when there's nothing to save.
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector?, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
            return item
        }
        let isEdited = isEdited, isEmpty = template.isEmpty
        // A pull-down's first item is its title.
        _ = add(templateName.map { isEdited ? String(localized: "\($0) (edited)") : $0 } ?? String(localized: "Custom"), nil)
        for name in templates.all.compactMap(\.name) {
            let item = add(name, #selector(templateChosen(_:)))
            item.representedObject = name
            item.state = name == templateName ? .on : .off
        }
        if !templates.all.isEmpty { menu.addItem(.separator()) }
        _ = add(String(localized: "Save Current Settings as New Preset…"), #selector(saveAsNew(_:)), enabled: !isEmpty)
        if let templateName {
            menu.addItem(.separator())
            _ = add(String(localized: "Update preset “\(templateName)”"), #selector(updateTemplate(_:)), enabled: isEdited && !isEmpty)
            _ = add(String(localized: "Rename preset “\(templateName)”…"), #selector(renameTemplate(_:)))
            _ = add(String(localized: "Delete preset “\(templateName)”…"), #selector(deleteTemplate(_:)))
        }
        presetPopUp.menu = menu
    }

    @objc private func templateChosen(_ sender: NSMenuItem) {
        (sender.representedObject as? String).map(chooseTemplate(named:))
    }

    @objc private func saveAsNew(_ sender: Any?) {
        askForName(title: String(localized: "New Preset"), defaultName: String(localized: "Untitled")) { [weak self] name in
            do { try self?.saveTemplate(named: name) } catch { self?.presentError(error) }
        }
    }

    @objc private func updateTemplate(_ sender: Any?) {
        guard let templateName else { return }
        do { try saveTemplate(named: templateName) } catch { presentError(error) }
    }

    @objc private func renameTemplate(_ sender: Any?) {
        guard let templateName else { return }
        askForName(title: String(localized: "Rename Preset"), defaultName: templateName) { [weak self] name in
            guard let self else { return }
            do {
                try templates.rename(templateName, to: name)
                self.templateName = name
                templateChanged()
            } catch {
                presentError(error)
            }
        }
    }

    @objc private func deleteTemplate(_ sender: Any?) {
        guard let templateName, let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete the filename template “\(templateName)”?")
        alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            templates.delete(named: templateName)
            self.templateName = nil   // the template stays, as Custom
            templateChanged()
        }
    }

    /// Asks for a template's name in a sheet, confirming before replacing another one.
    private func askForName(title: String, defaultName: String, then completion: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = String(localized: "Preset Name:")
        let field = NSTextField(string: defaultName)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            guard name != templateName, templates.template(named: name) != nil else {
                completion(name)
                return
            }
            let replace = NSAlert()
            replace.messageText = String(localized: "A preset named “\(name)” already exists. Replace it?")
            replace.addButton(withTitle: String(localized: "Replace"))
            replace.addButton(withTitle: String(localized: "Cancel"))
            replace.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { completion(name) }
            }
        }
    }

    // MARK: - Layout

    private func buildContent() {
        guard let contentView = window?.contentView else { return }
        presetPopUp.setAccessibilityLabel(String(localized: "Preset"))
        presetPopUp.setAccessibilityIdentifier("filenameTemplatePreset")
        exampleLabel.lineBreakMode = .byTruncatingMiddle
        exampleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        exampleLabel.setAccessibilityIdentifier("filenameTemplateExample")
        tokenField.setAccessibilityLabel(String(localized: "Filename Template"))
        tokenField.setAccessibilityIdentifier("filenameTemplateField")
        tokenField.onEdit = { [weak self] in self?.templateChanged() }

        sequencePopUp.addItems(withTitles: FilenameTemplate.sequenceDigits.map { FilenameTemplate.Part.sequence(digits: $0).title })
        sequencePopUp.setAccessibilityLabel(String(localized: "Sequence"))
        dateFormatBox.addItems(withObjectValues: ExportSettings.dateFormats.map { $0.trimmingCharacters(in: ["-"]) }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } } + ["MM", "DD", "hhmmss"])
        dateFormatBox.completes = false
        dateFormatBox.numberOfVisibleItems = 12
        dateFormatBox.stringValue = "YYYYMMDD"
        dateFormatBox.toolTip = String(localized: "YYYY or YY is the year, MM the month, DD the day, hh the hour, mm the minutes and ss the seconds")
        dateFormatBox.setAccessibilityLabel(String(localized: "Date Format"))
        for (button, action, label) in [
            (insertFilenameButton, #selector(insertFilename(_:)), String(localized: "Filename")),
            (insertSequenceButton, #selector(insertSequence(_:)), String(localized: "Sequence")),
            (insertDateButton, #selector(insertDate(_:)), String(localized: "Date")),
            (insertCustomTextButton, #selector(insertCustomText(_:)), String(localized: "Custom Text")),
        ] {
            button.target = self
            button.action = action
            button.setAccessibilityLabel("\(button.title): \(label)")
        }

        func header(_ title: String) -> NSTextField {
            let label = FormLayout.label(title)
            label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            return label
        }
        let presetRow = FormLayout.row([FormLayout.label(String(localized: "Preset:")), presetPopUp])
        let exampleRow = FormLayout.row([FormLayout.label(String(localized: "Example:")), exampleLabel])
        let parts = NSGridView(views: [
            [FormLayout.label(String(localized: "Filename")), NSGridCell.emptyContentView, insertFilenameButton],
            [FormLayout.label(String(localized: "Sequence")), sequencePopUp, insertSequenceButton],
            [FormLayout.label(String(localized: "Date")), dateFormatBox, insertDateButton],
            [FormLayout.label(String(localized: "Custom Text")), NSGridCell.emptyContentView, insertCustomTextButton],
        ])
        parts.rowSpacing = 10
        parts.columnSpacing = 10
        // Centered, not on baselines: a combo box's isn't its text's.
        for row in 0..<parts.numberOfRows { parts.row(at: row).yPlacement = .center }
        parts.column(at: 0).xPlacement = .trailing
        for control in [sequencePopUp, dateFormatBox] { control.widthAnchor.constraint(equalToConstant: 220).isActive = true }

        let cancelButton = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        doneButton.target = self
        doneButton.action = #selector(done(_:))
        doneButton.keyEquivalent = "\r"
        doneButton.setAccessibilityIdentifier("filenameTemplateDone")
        let buttons = NSStackView(views: [cancelButton, doneButton])
        buttons.spacing = 12
        for button in [cancelButton, doneButton] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true }

        let insertHeader = header(String(localized: "Insert"))
        let views: [NSView] = [presetRow, exampleRow, tokenField, insertHeader, parts, buttons]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        let margin: CGFloat = 20
        NSLayoutConstraint.activate([
            contentView.widthAnchor.constraint(equalToConstant: 560),
            presetPopUp.widthAnchor.constraint(equalToConstant: 300),
            presetRow.topAnchor.constraint(equalTo: contentView.topAnchor, constant: margin),
            presetRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: margin),
            exampleRow.topAnchor.constraint(equalTo: presetRow.bottomAnchor, constant: 12),
            exampleRow.leadingAnchor.constraint(equalTo: presetRow.leadingAnchor),
            exampleRow.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -margin),
            tokenField.topAnchor.constraint(equalTo: exampleRow.bottomAnchor, constant: 12),
            tokenField.leadingAnchor.constraint(equalTo: presetRow.leadingAnchor),
            tokenField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -margin),
            tokenField.heightAnchor.constraint(equalToConstant: 66),
            insertHeader.topAnchor.constraint(equalTo: tokenField.bottomAnchor, constant: 16),
            insertHeader.leadingAnchor.constraint(equalTo: presetRow.leadingAnchor),
            parts.topAnchor.constraint(equalTo: insertHeader.bottomAnchor, constant: 10),
            parts.leadingAnchor.constraint(equalTo: presetRow.leadingAnchor),
            buttons.topAnchor.constraint(equalTo: parts.bottomAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -margin),
            buttons.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -margin),
        ])
        window?.initialFirstResponder = tokenField
    }
}
