import AppKit

/// What the user chose on the import sheet.
struct LightroomImportRequest {
    var packageURL: URL
    var info: CatalogInfo
    /// Also bring in each photo's develop history and snapshots (off by default: there can be tens of thousands).
    var importsHistory = false
    /// Build Previews, as on the Import window: Standard queues the RAW photos for Standard previews after the import.
    var previews = ImportPreviewLevel.minimal
    /// Build Smart Previews: every photo is queued for a Smart Preview after the import.
    var buildsSmartPreviews = false
}

/// The sheet shown after a Lightroom catalog is opened: what it holds, and the name and location of
/// the new PixelLoupe catalog. Photos are always referenced in place, never copied or moved.
final class LightroomImportSheetController: NSWindowController, NSTextFieldDelegate {
    private let sourceURL: URL
    private let completion: (LightroomImportRequest?) -> Void
    private weak var parentWindow: NSWindow?

    private let nameField = NSTextField()
    private let locationControl = NSPathControl()
    private let importButton = NSButton(title: String(localized: "Import"), target: nil, action: nil)
    private let historyCheckbox = NSButton(checkboxWithTitle: String(localized: "Import develop history and snapshots"), target: nil, action: nil)
    private let previewsPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let smartPreviewsCheckbox = NSButton(checkboxWithTitle: String(localized: "Build Smart Previews"), target: nil, action: nil)
    private let photosValue = NSTextField(labelWithString: String(localized: "Reading catalog…"))
    private var valueFields: [String: NSTextField] = [:]
    private var locationURL: URL

    static let width: CGFloat = 520

    init(sourceURL: URL, completion: @escaping (LightroomImportRequest?) -> Void) {
        self.sourceURL = sourceURL
        self.completion = completion
        locationURL = sourceURL.deletingLastPathComponent()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = String(localized: "Import Lightroom Catalog")
        super.init(window: window)
        nameField.stringValue = sourceURL.deletingPathExtension().lastPathComponent
        let content = makeContentView()
        window.contentView = content
        window.setContentSize(content.fittingSize)
        updateControls()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func present(over parent: NSWindow?) {
        guard let window else { return }
        if let parent {
            parentWindow = parent
            parent.beginSheet(window)
        } else {
            window.center()
            showWindow(nil)
        }
        window.makeFirstResponder(nameField)
    }

    // MARK: - Summary

    private static let rows: [(key: String, title: String)] = [
        ("photos", String(localized: "Photos")), ("folders", String(localized: "Folders")), ("keywords", String(localized: "Keywords")),
        ("collections", String(localized: "Collections")), ("copies", String(localized: "Virtual copies")), ("stacks", String(localized: "Stacks")),
        ("edits", String(localized: "Photos with edits")), ("masks", String(localized: "Photos with masks or healing")),
        ("unsupported", String(localized: "Files PixelLoupe can’t open")),
    ]

    /// Fills in the counts once the catalog has been read.
    func show(_ summary: LightroomCatalogSummary) {
        func number(_ value: Int) -> String { value.formatted() }
        valueFields["version"]?.stringValue = summary.lightroomVersion
        var photos = number(summary.photos)
        if let missing = summary.missingFiles {
            photos += missing == 0 ? String(localized: " (none missing on disk)") : String(localized: " (\(missing) missing on disk)")
        } else {
            photos += String(localized: " (checking files…)")
        }
        valueFields["photos"]?.stringValue = photos
        valueFields["folders"]?.stringValue = number(summary.folders)
        valueFields["keywords"]?.stringValue = number(summary.keywords)
        valueFields["collections"]?.stringValue =
            String(localized: "\(summary.collections) collections, \(summary.smartCollections) smart collections, \(summary.collectionSets) sets")
        valueFields["copies"]?.stringValue = number(summary.virtualCopies)
        valueFields["stacks"]?.stringValue = number(summary.stacks)
        valueFields["edits"]?.stringValue = number(summary.photosWithEdits)
        valueFields["masks"]?.stringValue = number(summary.photosWithMasksOrHealing)
        if summary.unsupportedFiles.isEmpty {
            valueFields["unsupported"]?.stringValue = String(localized: "None")
        } else {
            valueFields["unsupported"]?.stringValue = summary.unsupportedFiles.sorted { $0.key < $1.key }
                .map { "\(number($0.value)) \($0.key)" }.joined(separator: ", ")
        }
        isReady = true
        updateControls()
    }

    private var isReady = false

    // MARK: - Layout

    private func makeContentView() -> NSView {
        let heading = NSTextField(labelWithString: sourceURL.lastPathComponent)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        let versionValue = NSTextField(labelWithString: "")
        versionValue.textColor = .secondaryLabelColor
        valueFields["version"] = versionValue

        var gridRows: [[NSView]] = []
        for row in Self.rows {
            let field = row.key == "photos" ? photosValue : NSTextField(labelWithString: "—")
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setAccessibilityIdentifier("lightroomSummary.\(row.key)")
            valueFields[row.key] = field
            let label = NSTextField(labelWithString: row.title + ":")
            label.textColor = .secondaryLabelColor
            gridRows.append([label, field])
        }
        let summaryGrid = NSGridView(views: gridRows)
        summaryGrid.column(at: 0).xPlacement = .trailing
        summaryGrid.rowSpacing = 4
        summaryGrid.columnSpacing = 8

        nameField.delegate = self
        nameField.setAccessibilityIdentifier("lightroomCatalogNameField")
        nameField.setAccessibilityLabel(String(localized: "New catalog name"))
        locationControl.pathStyle = .standard
        locationControl.isEditable = false
        locationControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        locationControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chooseButton = NSButton(title: String(localized: "Choose…"), target: self, action: #selector(chooseLocation(_:)))
        let locationRow = NSStackView(views: [locationControl, chooseButton])
        locationRow.spacing = 8
        locationRow.distribution = .fill

        // As on the Import window (RAW-84). Thumbnails are always made: from Lightroom's previews, else the originals.
        for level in ImportPreviewLevel.allCases {
            previewsPopUp.addItem(withTitle: level.title)
            previewsPopUp.lastItem?.representedObject = level.rawValue
        }
        previewsPopUp.selectItem(at: ImportPreviewLevel.allCases.firstIndex(of: .minimal) ?? 0)
        previewsPopUp.setAccessibilityIdentifier("lightroomImportBuildPreviews")
        previewsPopUp.setAccessibilityLabel(String(localized: "Build Previews"))
        previewsPopUp.toolTip = String(localized: "Minimal uses Lightroom’s previews and the previews embedded in the files. Standard renders large previews of RAW photos with their settings in the background after the import, so they look right and open faster in the loupe.")
        smartPreviewsCheckbox.setAccessibilityIdentifier("lightroomImportBuildsSmartPreviews")
        smartPreviewsCheckbox.toolTip = String(localized: "Builds Smart Previews of the imported photos in the background, so they can be edited while the originals are offline")

        let nameLabel = NSTextField(labelWithString: String(localized: "Name:"))
        let locationLabel = NSTextField(labelWithString: String(localized: "Save in:"))
        let previewsLabel = NSTextField(labelWithString: String(localized: "Build Previews:"))
        let form = NSGridView(views: [[nameLabel, nameField], [locationLabel, locationRow], [previewsLabel, previewsPopUp]])
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill
        form.cell(for: previewsPopUp)?.xPlacement = .leading
        form.rowSpacing = 10
        form.columnSpacing = 8

        let note = NSTextField(wrappingLabelWithString:
            String(localized: "Photos stay where they are — PixelLoupe never copies or moves them. The Lightroom catalog is only read, never changed."))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        importButton.target = self
        importButton.action = #selector(importCatalog(_:))
        importButton.keyEquivalent = "\r"
        importButton.setAccessibilityIdentifier("lightroomImportButton")
        let buttons = NSStackView(views: [cancel, importButton])
        buttons.spacing = 12

        let separator = NSBox()
        separator.boxType = .separator
        historyCheckbox.setAccessibilityIdentifier("lightroomImportHistory")
        historyCheckbox.toolTip = String(localized: "Adds Lightroom’s edit history and snapshots to each photo’s History panel. A big catalog can have tens of thousands of steps.")
        let stack = NSStackView(views: [heading, versionValue, summaryGrid, separator, form, smartPreviewsCheckbox, historyCheckbox, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: versionValue)
        stack.setCustomSpacing(14, after: summaryGrid)
        stack.setCustomSpacing(14, after: separator)
        stack.setCustomSpacing(20, after: note)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.setAccessibilityIdentifier("lightroomImportSheet")
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: Self.width),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
            form.widthAnchor.constraint(equalTo: stack.widthAnchor),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
        return content
    }

    // MARK: - Actions

    private var trimmedName: String {
        nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateControls() {
        locationControl.url = locationURL
        importButton.isEnabled = isReady && !trimmedName.isEmpty && !trimmedName.contains("/") && !trimmedName.hasPrefix(".")
    }

    func controlTextDidChange(_ obj: Notification) {
        updateControls()
    }

    @objc private func chooseLocation(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose where to save the new catalog")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = locationURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        locationURL = url
        updateControls()
    }

    @objc private func cancel(_ sender: Any?) {
        finish(with: nil)
    }

    @objc private func importCatalog(_ sender: Any?) {
        let name = trimmedName
        let packageURL = locationURL.appending(path: "\(name).\(CatalogPackage.fileExtension)", directoryHint: .isDirectory)
        finish(with: LightroomImportRequest(
            packageURL: packageURL, info: CatalogInfo(name: name, storageMode: .referenced, storagePath: nil),
            importsHistory: historyCheckbox.state == .on,
            previews: (previewsPopUp.selectedItem?.representedObject as? String).flatMap(ImportPreviewLevel.init(rawValue:)) ?? .minimal,
            buildsSmartPreviews: smartPreviewsCheckbox.state == .on))
    }

    private func finish(with request: LightroomImportRequest?) {
        if let window, let parentWindow {
            parentWindow.endSheet(window)
        } else {
            window?.orderOut(nil)
        }
        completion(request)
    }
}
