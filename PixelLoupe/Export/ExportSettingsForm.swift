import AppKit
import UniformTypeIdentifiers

/// The export settings' controls in Lightroom's collapsible sections, shared by the Export dialog and
/// the Publishing Manager: each asks for the sections it shows with `section(_:)`, and hears about
/// changes through `onChange`.
final class ExportSettingsForm: NSObject, NSTextFieldDelegate {
    enum Section: String {
        /// Export To, Folder, Subfolder and Existing Files (the Export dialog).
        case exportLocation = "Export Location"
        /// Folder and Subfolder only (a Hard Drive publish service, which always publishes to its folder).
        case publishLocation = "Publish Location"
        case fileNaming = "File Naming"
        case video = "Video"
        case fileSettings = "File Settings"
        case imageSizing = "Image Sizing"
        case outputSharpening = "Output Sharpening"
        case metadata = "Metadata"
        case watermarking = "Watermarking"
        case borders = "Borders"
        case postProcessing = "Post-Processing"

        /// The section's heading; the raw value is the stable English name.
        var title: String {
            switch self {
            case .exportLocation: String(localized: "Export Location")
            case .publishLocation: String(localized: "Publish Location")
            case .fileNaming: String(localized: "File Naming")
            case .video: String(localized: "Video")
            case .fileSettings: String(localized: "File Settings")
            case .imageSizing: String(localized: "Image Sizing")
            case .outputSharpening: String(localized: "Output Sharpening")
            case .metadata: String(localized: "Metadata")
            case .watermarking: String(localized: "Watermarking")
            case .borders: String(localized: "Borders")
            case .postProcessing: String(localized: "Post-Processing")
            }
        }
    }

    let watermarks: WatermarkPresets
    let filenameTemplates: FilenameTemplates
    /// The settings being edited.
    var settings: ExportSettings {
        didSet { updateControls() }
    }
    /// Called after the person changes a setting.
    var onChange: (() -> Void)?
    /// The photo File Naming's example is named after, and how many photos there are.
    var example: (item: ExportItem, total: Int)? {
        didSet { updateExample(settings) }
    }
    /// The format where the photos go only takes one (Flickr takes JPEGs): Image Format shows it, disabled.
    var requiredFormat: ExportSettings.Format? {
        didSet { updateControls() }
    }
    /// The window the folder and application choosers open on.
    weak var window: NSWindow?

    // MARK: Controls

    let destinationPopUp = NSPopUpButton()
    let folderLabel = NSTextField(labelWithString: "")
    let chooseFolderButton = NSButton(title: String(localized: "Choose…"), target: nil, action: nil)
    let subfolderCheckbox = NSButton(checkboxWithTitle: String(localized: "Put in Subfolder:"), target: nil, action: nil)
    let subfolderField = NSTextField()
    let existingFilesPopUp = NSPopUpButton()

    let renameCheckbox = NSButton(checkboxWithTitle: String(localized: "Rename To:"), target: nil, action: nil)
    let templatePopUp = NSPopUpButton()
    let customTextField = NSTextField()
    let startNumberField = NSTextField()
    /// Lists the usual date formats; any other can be typed.
    let dateFormatBox = NSComboBox()
    let exampleLabel = NSTextField(labelWithString: "")
    let extensionsPopUp = NSPopUpButton()

    let formatPopUp = NSPopUpButton()
    let qualityRow = WatermarkValueRow(range: 0...100)
    let losslessCheckbox = NSButton(checkboxWithTitle: String(localized: "Lossless"), target: nil, action: nil)
    let limitSizeCheckbox = NSButton(checkboxWithTitle: String(localized: "Limit File Size To:"), target: nil, action: nil)
    let sizeLimitField = NSTextField()
    let colorSpacePopUp = NSPopUpButton()
    let hdrCheckbox = NSButton(checkboxWithTitle: String(localized: "HDR Output"), target: nil, action: nil)
    /// Whether the Color Space menu lists the HDR color spaces.
    private var listsHDRColorSpaces = false
    let bitDepthPopUp = NSPopUpButton()
    let compressionPopUp = NSPopUpButton()

    let resizeCheckbox = NSButton(checkboxWithTitle: String(localized: "Resize to Fit:"), target: nil, action: nil)
    let resizeModePopUp = NSPopUpButton()
    let dontEnlargeCheckbox = NSButton(checkboxWithTitle: String(localized: "Don’t Enlarge"), target: nil, action: nil)
    let widthLabel = NSTextField(labelWithString: "W:")
    let widthField = NSTextField()
    let heightLabel = NSTextField(labelWithString: "H:")
    let heightField = NSTextField()
    let sizeUnitPopUp = NSPopUpButton()
    let sizeSuffixLabel = NSTextField(labelWithString: "")
    let resolutionField = NSTextField()
    let resolutionUnitPopUp = NSPopUpButton()

    let sharpenCheckbox = NSButton(checkboxWithTitle: String(localized: "Sharpen For:"), target: nil, action: nil)
    let sharpenMediumPopUp = NSPopUpButton()
    let sharpenAmountPopUp = NSPopUpButton()

    let metadataPopUp = NSPopUpButton()
    let removePersonCheckbox = NSButton(checkboxWithTitle: String(localized: "Remove Person Info"), target: nil, action: nil)
    let removeLocationCheckbox = NSButton(checkboxWithTitle: String(localized: "Remove Location Info"), target: nil, action: nil)
    let keywordHierarchyCheckbox = NSButton(checkboxWithTitle: String(localized: "Write Keywords as PixelLoupe Hierarchy"), target: nil, action: nil)

    let watermarkCheckbox = NSButton(checkboxWithTitle: String(localized: "Watermark:"), target: nil, action: nil)
    let watermarkPopUp = NSPopUpButton()

    let borderCheckbox = NSButton(checkboxWithTitle: String(localized: "Border:"), target: nil, action: nil)
    let borderColorButtons = ExportSettings.BorderColor.allCases.map { NSButton(radioButtonWithTitle: $0.title, target: nil, action: nil) }
    let borderWidthButton = NSButton(radioButtonWithTitle: String(localized: "Width:"), target: nil, action: nil)
    let borderWidthRow = WatermarkValueRow(range: ExportSettings.borderWidthRange)
    let frameButton = NSButton(radioButtonWithTitle: String(localized: "Frame:"), target: nil, action: nil)
    let frameSizePopUp = NSPopUpButton()

    let afterExportPopUp = NSPopUpButton()
    let applicationLabel = NSTextField(labelWithString: "")
    let chooseApplicationButton = NSButton(title: String(localized: "Choose…"), target: nil, action: nil)

    init(settings: ExportSettings, watermarks: WatermarkPresets = .shared, filenameTemplates: FilenameTemplates = .shared) {
        self.settings = settings
        self.watermarks = watermarks
        self.filenameTemplates = filenameTemplates
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(watermarksDidChange(_:)),
                                               name: WatermarkPresets.didChangeNotification, object: watermarks)
        NotificationCenter.default.addObserver(self, selector: #selector(filenameTemplatesDidChange(_:)),
                                               name: FilenameTemplates.didChangeNotification, object: filenameTemplates)
    }

    private var templateEditor: FilenameTemplateEditorController?

    /// The watermarks there were when Edit Watermarks… was chosen here, to pick one made then.
    private var watermarksBeforeEditing: Set<String>?

    /// A section, in a collapsible view whose state is remembered under `stateKey`. Ask for each one once.
    func section(_ section: Section, stateKey: String) -> NSView {
        let content: NSView = switch section {
        case .exportLocation: exportLocation()
        case .publishLocation: publishLocation()
        case .fileNaming: fileNaming()
        case .video: video()
        case .fileSettings: fileSettings()
        case .imageSizing: imageSizing()
        case .outputSharpening: outputSharpening()
        case .metadata: metadataSection()
        case .watermarking: watermarking()
        case .borders: borders()
        case .postProcessing: postProcessing()
        }
        updateControls()
        return InspectorSectionView(title: section.title, content: content, stateKey: stateKey)
    }

    // MARK: - Changes

    private func change(_ update: (inout ExportSettings) -> Void) {
        update(&settings)
        onChange?()
    }

    @objc private func controlChanged(_ sender: Any?) {
        change { settings in
            settings.destination = ExportSettings.Destination.allCases[max(0, destinationPopUp.indexOfSelectedItem)]
            settings.usesSubfolder = subfolderCheckbox.state == .on
            settings.subfolderName = subfolderField.stringValue
            settings.existingFiles = ExportSettings.ExistingFiles.allCases[max(0, existingFilesPopUp.indexOfSelectedItem)]

            settings.renames = renameCheckbox.state == .on
            settings.customText = customTextField.stringValue
            settings.startNumber = max(0, startNumberField.integerValue)
            settings.dateFormat = dateFormatBox.stringValue
            settings.extensionCase = ExportSettings.ExtensionCase.allCases[max(0, extensionsPopUp.indexOfSelectedItem)]

            settings.format = requiredFormat ?? ExportSettings.Format.allCases[max(0, formatPopUp.indexOfSelectedItem)]
            settings.isLossless = losslessCheckbox.state == .on
            settings.limitsFileSize = limitSizeCheckbox.state == .on
            settings.fileSizeLimit = max(10, sizeLimitField.integerValue)
            if listsHDRColorSpaces {
                settings.hdrColorSpace = ExportSettings.HDRColorSpace.allCases[max(0, colorSpacePopUp.indexOfSelectedItem)]
            } else {
                settings.colorSpace = ExportSettings.ColorSpace.allCases[max(0, colorSpacePopUp.indexOfSelectedItem)]
            }
            settings.outputsHDR = hdrCheckbox.state == .on
            // While HDR's 16 bits are shown, SDR's choice is kept for when it's off again.
            if !listsHDRColorSpaces { settings.bitDepth = bitDepthPopUp.indexOfSelectedItem == 1 ? 16 : 8 }
            settings.tiffCompression = ExportSettings.TIFFCompression.allCases[max(0, compressionPopUp.indexOfSelectedItem)]

            settings.resizes = resizeCheckbox.state == .on
            settings.resizeMode = ExportSettings.ResizeMode.allCases[max(0, resizeModePopUp.indexOfSelectedItem)]
            settings.doesNotEnlarge = dontEnlargeCheckbox.state == .on
            let first = max(0.01, widthField.doubleValue), second = max(0.01, heightField.doubleValue)
            switch settings.resizeMode {
            case .widthHeight, .dimensions: (settings.width, settings.height) = (first, second)
            case .longEdge, .shortEdge: settings.edge = first
            case .megapixels: settings.megapixels = first
            case .percentage: settings.percentage = first
            }
            settings.sizeUnit = ExportSettings.SizeUnit.allCases[max(0, sizeUnitPopUp.indexOfSelectedItem)]
            settings.resolution = max(1, resolutionField.doubleValue)
            settings.resolutionUnit = ExportSettings.ResolutionUnit.allCases[max(0, resolutionUnitPopUp.indexOfSelectedItem)]

            settings.sharpens = sharpenCheckbox.state == .on
            settings.sharpenMedium = ExportSettings.SharpenMedium.allCases[max(0, sharpenMediumPopUp.indexOfSelectedItem)]
            settings.sharpenAmount = ExportSettings.SharpenAmount.allCases[max(0, sharpenAmountPopUp.indexOfSelectedItem)]

            settings.metadata = ExportSettings.MetadataInclusion.allCases[max(0, metadataPopUp.indexOfSelectedItem)]
            settings.removesPersonInfo = removePersonCheckbox.state == .on
            settings.removesLocationInfo = removeLocationCheckbox.state == .on
            settings.writesKeywordHierarchy = keywordHierarchyCheckbox.state == .on

            settings.watermarks = watermarkCheckbox.state == .on
            if let name = watermarkPopUp.selectedItem?.representedObject as? String { settings.watermarkName = name }

            settings.borders = borderCheckbox.state == .on
            settings.frameSize = ExportSettings.FrameSize.allCases[max(0, frameSizePopUp.indexOfSelectedItem)]

            settings.afterExport = ExportSettings.AfterExport.allCases[max(0, afterExportPopUp.indexOfSelectedItem)]
        }
        if settings.afterExport == .openInApplication, settings.applicationPath == nil {
            chooseApplication(nil)
        }
    }

    @objc private func borderColorChanged(_ sender: NSButton) {
        guard let index = borderColorButtons.firstIndex(of: sender) else { return }
        change { $0.borderColor = ExportSettings.BorderColor.allCases[index] }
    }

    @objc private func borderStyleChanged(_ sender: NSButton) {
        change { $0.borderStyle = sender === frameButton ? .frame : .width }
    }

    @objc private func chooseFolder(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = URL(filePath: settings.folderPath, directoryHint: .isDirectory)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.change {
                $0.setFolder(url)
                $0.destination = .specificFolder
            }
        }
    }

    @objc private func chooseApplication(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL.applicationDirectory
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .OK, let url = panel.url {
                change { $0.setApplication(url) }
            } else if settings.applicationPath == nil {
                change { $0.afterExport = .nothing }
            }
        }
    }

    @objc private func editWatermarks(_ sender: Any?) {
        beginEditingWatermarks()
        NSApp.sendAction(#selector(PixelLoupeActions.showWatermarkEditor(_:)), to: nil, from: self)
        updateControls()
    }

    /// Notes the watermarks there are, so one made in the editor from here is chosen (as in Lightroom).
    func beginEditingWatermarks() {
        watermarksBeforeEditing = Set(watermarks.all.map(\.name))
    }

    /// Keeps the Watermark menu up to date as watermarks are made, renamed or deleted, and chooses one
    /// just made from this form's Edit Watermarks….
    @objc private func watermarksDidChange(_ notification: Notification) {
        if let before = watermarksBeforeEditing, let made = watermarks.all.map(\.name).first(where: { !before.contains($0) }) {
            watermarksBeforeEditing = Set(watermarks.all.map(\.name))
            change {
                $0.watermarks = true
                $0.watermarkName = made
            }
        }
        updateControls()
    }

    func controlTextDidChange(_ notification: Notification) {
        // The example file name follows the naming fields as they're typed in.
        guard let field = notification.object as? NSTextField,
              [customTextField, startNumberField, dateFormatBox].contains(field) else { return }
        var preview = settings
        preview.customText = customTextField.stringValue
        preview.startNumber = startNumberField.integerValue
        preview.dateFormat = dateFormatBox.stringValue
        updateExample(preview)
    }

    // MARK: - Filename templates

    @objc private func templateChosen(_ sender: Any?) {
        switch templatePopUp.selectedItem?.representedObject {
        case let template as ExportSettings.NamingTemplate:
            change {
                $0.namingTemplate = template
                $0.filenameTemplate = nil
            }
        case let template as FilenameTemplate:
            change { $0.filenameTemplate = template }
        default:
            editFilenameTemplate()
        }
        updateControls()
    }

    /// Edit…: the Filename Template Editor, starting from the template chosen.
    private func editFilenameTemplate() {
        guard let window, templateEditor == nil else { return }
        let editor = FilenameTemplateEditorController(settings: settings, example: example, templates: filenameTemplates)
        guard let sheet = editor.window else { return }
        templateEditor = editor
        editor.onFinish = { [weak self] template in
            window.endSheet(sheet)
            guard let self else { return }
            templateEditor = nil
            if let template { change { $0.filenameTemplate = template } }
            updateControls()
        }
        window.beginSheet(sheet)
    }

    @objc private func filenameTemplatesDidChange(_ notification: Notification) { updateControls() }

    /// The built-in templates, the saved ones, the one in use if it's neither, and Edit….
    private func rebuildTemplateMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ value: Any?) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = value
            menu.addItem(item)
        }
        for template in ExportSettings.NamingTemplate.allCases { add(template.title, template) }
        var saved = filenameTemplates.all
        if let used = settings.filenameTemplate, !saved.contains(used) { saved.append(used) }
        if !saved.isEmpty { menu.addItem(.separator()) }
        for template in saved { add(template.name ?? String(localized: "Custom"), template) }
        menu.addItem(.separator())
        add(String(localized: "Edit…"), nil)
        templatePopUp.menu = menu
        templatePopUp.select(menu.items.first { item in
            if let used = settings.filenameTemplate { return item.representedObject as? FilenameTemplate == used }
            return item.representedObject as? ExportSettings.NamingTemplate == settings.namingTemplate
        })
    }

    // MARK: - Updating

    /// Mirrors the settings in every control.
    func updateControls() {
        destinationPopUp.selectItem(at: ExportSettings.Destination.allCases.firstIndex(of: settings.destination) ?? 0)
        folderLabel.stringValue = (settings.folderPath as NSString).abbreviatingWithTildeInPath
        let specific = settings.destination == .specificFolder
        folderLabel.textColor = specific ? .labelColor : .disabledControlTextColor
        chooseFolderButton.isEnabled = true
        subfolderCheckbox.state = settings.usesSubfolder ? .on : .off
        setText(subfolderField, settings.subfolderName)
        subfolderField.isEnabled = settings.usesSubfolder
        existingFilesPopUp.selectItem(at: ExportSettings.ExistingFiles.allCases.firstIndex(of: settings.existingFiles) ?? 0)

        renameCheckbox.state = settings.renames ? .on : .off
        rebuildTemplateMenu()
        templatePopUp.isEnabled = settings.renames
        setText(customTextField, settings.customText)
        customTextField.isEnabled = settings.namingUsesCustomText
        setText(startNumberField, String(settings.startNumber))
        startNumberField.isEnabled = settings.namingUsesStartNumber
        setText(dateFormatBox, settings.dateFormat)
        dateFormatBox.isEnabled = settings.namingUsesDateFormat
        extensionsPopUp.selectItem(at: ExportSettings.ExtensionCase.allCases.firstIndex(of: settings.extensionCase) ?? 0)
        updateExample(settings)

        let format = settings.format
        let rendered = format != .original
        formatPopUp.selectItem(at: ExportSettings.Format.allCases.firstIndex(of: format) ?? 0)
        formatPopUp.isEnabled = requiredFormat == nil
        qualityRow.value = settings.quality
        let usesQuality = switch format {
        case .jpeg: !settings.limitsFileSize
        case .jxl, .webp: !settings.isLossless
        default: format.isLossy
        }
        qualityRow.isEnabled = usesQuality
        losslessCheckbox.state = settings.isLossless ? .on : .off
        losslessCheckbox.isEnabled = format.hasLossless
        limitSizeCheckbox.state = settings.limitsFileSize ? .on : .off
        limitSizeCheckbox.isEnabled = format == .jpeg
        setText(sizeLimitField, String(settings.fileSizeLimit))
        sizeLimitField.isEnabled = format == .jpeg && settings.limitsFileSize
        let hdr = settings.outputsHDR && format.supportsHDR
        hdrCheckbox.state = settings.outputsHDR ? .on : .off
        hdrCheckbox.isEnabled = format.supportsHDR
        if hdr != listsHDRColorSpaces {
            listsHDRColorSpaces = hdr
            colorSpacePopUp.removeAllItems()
            colorSpacePopUp.addItems(withTitles: hdr ? ExportSettings.HDRColorSpace.allCases.map(\.title) : ExportSettings.ColorSpace.allCases.map(\.title))
        }
        colorSpacePopUp.selectItem(at: hdr ? ExportSettings.HDRColorSpace.allCases.firstIndex(of: settings.hdrColorSpace) ?? 0
            : ExportSettings.ColorSpace.allCases.firstIndex(of: settings.colorSpace) ?? 0)
        colorSpacePopUp.isEnabled = rendered
        // HDR pixels are always 16 bits in these formats.
        bitDepthPopUp.selectItem(at: settings.bitDepth == 16 || (hdr && format.hasBitDepth) ? 1 : 0)
        bitDepthPopUp.isEnabled = format.hasBitDepth && !hdr
        compressionPopUp.selectItem(at: ExportSettings.TIFFCompression.allCases.firstIndex(of: settings.tiffCompression) ?? 0)
        compressionPopUp.isEnabled = format == .tiff

        resizeCheckbox.state = settings.resizes ? .on : .off
        // A frame's size replaces Resize to Fit's.
        resizeCheckbox.isEnabled = rendered && !settings.usesFrame
        let resizing = settings.resizes && rendered && !settings.usesFrame
        resizeModePopUp.selectItem(at: ExportSettings.ResizeMode.allCases.firstIndex(of: settings.resizeMode) ?? 0)
        dontEnlargeCheckbox.state = settings.doesNotEnlarge ? .on : .off
        for control in [resizeModePopUp, dontEnlargeCheckbox, widthField, heightField, sizeUnitPopUp] as [NSControl] {
            control.isEnabled = resizing
        }
        let twoValues = settings.resizeMode == .widthHeight || settings.resizeMode == .dimensions
        widthLabel.isHidden = !twoValues
        heightLabel.isHidden = !twoValues
        heightField.isHidden = !twoValues
        let usesUnit = ![.megapixels, .percentage].contains(settings.resizeMode)
        sizeUnitPopUp.isHidden = !usesUnit
        sizeSuffixLabel.isHidden = usesUnit
        sizeSuffixLabel.stringValue = settings.resizeMode == .megapixels ? String(localized: "megapixels") : "%"
        let firstValue: Double = switch settings.resizeMode {
        case .widthHeight, .dimensions: settings.width
        case .longEdge, .shortEdge: settings.edge
        case .megapixels: settings.megapixels
        case .percentage: settings.percentage
        }
        setText(widthField, Self.number(firstValue))
        setText(heightField, Self.number(settings.height))
        sizeUnitPopUp.selectItem(at: ExportSettings.SizeUnit.allCases.firstIndex(of: settings.sizeUnit) ?? 0)
        setText(resolutionField, Self.number(settings.resolution))
        resolutionField.isEnabled = rendered
        resolutionUnitPopUp.selectItem(at: ExportSettings.ResolutionUnit.allCases.firstIndex(of: settings.resolutionUnit) ?? 0)
        resolutionUnitPopUp.isEnabled = rendered

        sharpenCheckbox.state = settings.sharpens ? .on : .off
        sharpenCheckbox.isEnabled = rendered
        sharpenMediumPopUp.selectItem(at: ExportSettings.SharpenMedium.allCases.firstIndex(of: settings.sharpenMedium) ?? 0)
        sharpenAmountPopUp.selectItem(at: ExportSettings.SharpenAmount.allCases.firstIndex(of: settings.sharpenAmount) ?? 0)
        sharpenMediumPopUp.isEnabled = settings.sharpens && rendered
        sharpenAmountPopUp.isEnabled = settings.sharpens && rendered

        metadataPopUp.selectItem(at: ExportSettings.MetadataInclusion.allCases.firstIndex(of: settings.metadata) ?? 0)
        metadataPopUp.isEnabled = rendered
        removePersonCheckbox.state = settings.removesPersonInfo ? .on : .off
        removeLocationCheckbox.state = settings.removesLocationInfo ? .on : .off
        removePersonCheckbox.isEnabled = rendered && settings.metadata.includesDescriptive
        removeLocationCheckbox.isEnabled = rendered && settings.metadata.includesDescriptive
        keywordHierarchyCheckbox.state = settings.writesKeywordHierarchy ? .on : .off
        keywordHierarchyCheckbox.isEnabled = rendered && settings.metadata.includesDescriptive

        rebuildWatermarkMenu()
        watermarkCheckbox.state = settings.watermarks ? .on : .off
        watermarkCheckbox.isEnabled = rendered
        watermarkPopUp.isEnabled = settings.watermarks && rendered

        let bordered = settings.borders && rendered
        borderCheckbox.state = settings.borders ? .on : .off
        borderCheckbox.isEnabled = rendered
        for (color, button) in zip(ExportSettings.BorderColor.allCases, borderColorButtons) {
            button.state = settings.borderColor == color ? .on : .off
            button.isEnabled = bordered
        }
        borderWidthButton.state = settings.borderStyle == .width ? .on : .off
        frameButton.state = settings.borderStyle == .frame ? .on : .off
        borderWidthButton.isEnabled = bordered
        frameButton.isEnabled = bordered
        borderWidthRow.value = settings.borderWidth
        borderWidthRow.isEnabled = bordered && settings.borderStyle == .width
        frameSizePopUp.selectItem(at: ExportSettings.FrameSize.allCases.firstIndex(of: settings.frameSize) ?? 0)
        frameSizePopUp.isEnabled = settings.usesFrame

        afterExportPopUp.selectItem(at: ExportSettings.AfterExport.allCases.firstIndex(of: settings.afterExport) ?? 0)
        applicationLabel.stringValue = settings.applicationPath.map { FileManager.default.displayName(atPath: $0) } ?? String(localized: "Choose an application…")
        applicationLabel.textColor = settings.afterExport == .openInApplication ? .labelColor : .disabledControlTextColor
        chooseApplicationButton.isEnabled = settings.afterExport == .openInApplication
    }

    private func updateExample(_ settings: ExportSettings) {
        exampleLabel.stringValue = example.map {
            ExportNaming.fileName(for: $0.item, index: 0, total: $0.total, settings: settings)
        } ?? ""
    }

    /// Sets a field's text unless it's being typed in.
    private func setText(_ field: NSTextField, _ text: String) {
        guard field.currentEditor() == nil, field.stringValue != text else { return }
        field.stringValue = text
    }

    private func rebuildWatermarkMenu() {
        let menu = NSMenu()
        for preset in watermarks.all {
            let item = NSMenuItem(title: preset.name, action: nil, keyEquivalent: "")
            item.representedObject = preset.name
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let edit = NSMenuItem(title: String(localized: "Edit Watermarks…"), action: #selector(editWatermarks(_:)), keyEquivalent: "")
        edit.target = self
        menu.addItem(edit)
        watermarkPopUp.menu = menu
        if let item = menu.items.first(where: { $0.representedObject as? String == settings.watermarkName }) {
            watermarkPopUp.select(item)
        } else {
            watermarkPopUp.selectItem(at: 0)
        }
    }

    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }

    // MARK: - Sections

    private func exportLocation() -> NSView {
        popUp(destinationPopUp, ExportSettings.Destination.allCases.map(\.title), id: "exportDestination")
        popUp(existingFilesPopUp, ExportSettings.ExistingFiles.allCases.map(\.title))
        folderRow()
        return grid([
            [label(String(localized: "Export To:")), destinationPopUp],
            [label(String(localized: "Folder:")), row(folderLabel, chooseFolderButton)],
            [subfolderCheckbox, subfolderField],
            [label(String(localized: "Existing Files:")), existingFilesPopUp],
        ])
    }

    private func publishLocation() -> NSView {
        folderRow()
        return grid([
            [label(String(localized: "Folder:")), row(folderLabel, chooseFolderButton)],
            [subfolderCheckbox, subfolderField],
        ])
    }

    private func folderRow() {
        chooseFolderButton.target = self
        chooseFolderButton.action = #selector(chooseFolder(_:))
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control(subfolderCheckbox)
        field(subfolderField)
    }

    private func fileNaming() -> NSView {
        control(renameCheckbox)
        templatePopUp.target = self
        templatePopUp.action = #selector(templateChosen(_:))
        templatePopUp.setAccessibilityIdentifier("exportFilenameTemplate")
        popUp(extensionsPopUp, ExportSettings.ExtensionCase.allCases.map(\.title))
        field(customTextField)
        field(startNumberField, width: 70)
        field(dateFormatBox, width: 200)
        dateFormatBox.removeAllItems()
        dateFormatBox.addItems(withObjectValues: ExportSettings.dateFormats)
        dateFormatBox.completes = false
        dateFormatBox.numberOfVisibleItems = ExportSettings.dateFormats.count
        dateFormatBox.toolTip = String(localized: "YYYY or YY is the year, MM the month, DD the day, hh the hour, mm the minutes and ss the seconds")
        dateFormatBox.setAccessibilityLabel(String(localized: "Date Format"))
        dateFormatBox.setAccessibilityIdentifier("exportDateFormat")
        exampleLabel.setAccessibilityIdentifier("exportExampleName")
        let grid = grid([
            [renameCheckbox, templatePopUp],
            [label(String(localized: "Custom Text:")), row(customTextField, label(String(localized: "Start Number:")), startNumberField)],
            [label(String(localized: "Date Format:")), dateFormatBox],
            [label(String(localized: "Example:")), row(exampleLabel, spacer(), label(String(localized: "Extensions:")), extensionsPopUp)],
        ])
        // A combo box's baseline isn't its text's, so its row is centered instead.
        let dateRow = grid.cell(for: dateFormatBox)?.row
        dateRow?.rowAlignment = .none
        dateRow?.yPlacement = .center
        return grid
    }

    private func video() -> NSView {
        let include = NSButton(checkboxWithTitle: String(localized: "Include Video Files"), target: nil, action: nil)
        include.isEnabled = false
        let videoFormat = NSPopUpButton()
        videoFormat.isEnabled = false
        let quality = NSPopUpButton()
        quality.isEnabled = false
        let note = secondaryLabel(String(localized: "Video files can’t be exported or published yet."))
        return grid([
            [NSGridCell.emptyContentView, include],
            [label(String(localized: "Video Format:")), videoFormat],
            [label(String(localized: "Quality:")), quality],
            [NSGridCell.emptyContentView, note],
        ])
    }

    private func fileSettings() -> NSView {
        popUp(formatPopUp, ExportSettings.Format.allCases.map(\.title), id: "exportFormat")
        popUp(colorSpacePopUp, ExportSettings.ColorSpace.allCases.map(\.title))
        popUp(bitDepthPopUp, [String(localized: "8 bits/component"), String(localized: "16 bits/component")])
        popUp(compressionPopUp, ExportSettings.TIFFCompression.allCases.map(\.title))
        qualityRow.onChange = { [weak self] value in self?.change { $0.quality = value } }
        qualityRow.setAccessibilityIdentifier("exportQuality")
        control(losslessCheckbox)
        losslessCheckbox.setAccessibilityIdentifier("exportLossless")
        control(limitSizeCheckbox)
        field(sizeLimitField, width: 70)
        control(hdrCheckbox)
        hdrCheckbox.toolTip = String(localized: "Write photos edited in HDR with their highlights above SDR white. JPEGs get a gain map, so they look right everywhere. Other photos are exported in SDR.")
        hdrCheckbox.setAccessibilityIdentifier("exportHDR")
        return grid([
            [label(String(localized: "Image Format:")), formatPopUp],
            [label(String(localized: "Quality:")), row(qualityRow, limitSizeCheckbox, sizeLimitField, label(String(localized: "K")))],
            [NSGridCell.emptyContentView, hdrCheckbox],
            [label(String(localized: "Color Space:")), row(colorSpacePopUp, label(String(localized: "Bit Depth:")), bitDepthPopUp)],
            [label(String(localized: "Compression:")), row(compressionPopUp, losslessCheckbox)],
        ])
    }

    private func imageSizing() -> NSView {
        control(resizeCheckbox)
        control(dontEnlargeCheckbox)
        popUp(resizeModePopUp, ExportSettings.ResizeMode.allCases.map(\.title), id: "exportResizeMode")
        popUp(sizeUnitPopUp, ExportSettings.SizeUnit.allCases.map(\.title))
        popUp(resolutionUnitPopUp, ExportSettings.ResolutionUnit.allCases.map(\.title))
        field(widthField, width: 80)
        field(heightField, width: 80)
        field(resolutionField, width: 70)
        widthField.setAccessibilityIdentifier("exportWidth")
        return grid([
            [resizeCheckbox, row(resizeModePopUp, dontEnlargeCheckbox)],
            [NSGridCell.emptyContentView, row(widthLabel, widthField, heightLabel, heightField, sizeUnitPopUp, sizeSuffixLabel)],
            [label(String(localized: "Resolution:")), row(resolutionField, resolutionUnitPopUp)],
        ])
    }

    private func outputSharpening() -> NSView {
        control(sharpenCheckbox)
        popUp(sharpenMediumPopUp, ExportSettings.SharpenMedium.allCases.map(\.title))
        popUp(sharpenAmountPopUp, ExportSettings.SharpenAmount.allCases.map(\.title))
        return grid([[sharpenCheckbox, row(sharpenMediumPopUp, label(String(localized: "Amount:")), sharpenAmountPopUp)]])
    }

    private func metadataSection() -> NSView {
        popUp(metadataPopUp, ExportSettings.MetadataInclusion.allCases.map(\.title), id: "exportMetadata")
        control(removePersonCheckbox)
        control(removeLocationCheckbox)
        control(keywordHierarchyCheckbox)
        keywordHierarchyCheckbox.toolTip = String(localized: "Also writes each keyword with its parents (Places|Ireland|Dublin), which Lightroom and other apps read back as a keyword hierarchy. On Flickr, the tags are these paths.")
        return grid([
            [label(String(localized: "Include:")), metadataPopUp],
            [NSGridCell.emptyContentView, row(removePersonCheckbox, removeLocationCheckbox)],
            [NSGridCell.emptyContentView, keywordHierarchyCheckbox],
        ])
    }

    private func watermarking() -> NSView {
        control(watermarkCheckbox)
        watermarkPopUp.target = self
        watermarkPopUp.action = #selector(controlChanged(_:))
        watermarkPopUp.setAccessibilityIdentifier("exportWatermark")
        return grid([[watermarkCheckbox, watermarkPopUp]])
    }

    private func borders() -> NSView {
        control(borderCheckbox)
        for button in borderColorButtons {
            button.target = self
            button.action = #selector(borderColorChanged(_:))
        }
        for button in [borderWidthButton, frameButton] {
            button.target = self
            button.action = #selector(borderStyleChanged(_:))
        }
        popUp(frameSizePopUp, ExportSettings.FrameSize.allCases.map(\.title), id: "exportFrameSize")
        frameSizePopUp.setAccessibilityLabel(String(localized: "Frame Size"))
        borderWidthRow.onChange = { [weak self] value in self?.change { $0.borderWidth = value.rounded() } }
        borderWidthRow.widthAnchor.constraint(equalToConstant: 260).isActive = true
        borderWidthRow.slider.setAccessibilityLabel(String(localized: "Border Width"))
        borderWidthRow.field.setAccessibilityLabel(String(localized: "Border Width in Pixels"))
        borderWidthRow.setAccessibilityIdentifier("exportBorderWidth")
        borderCheckbox.setAccessibilityIdentifier("exportBorder")
        return grid([
            [borderCheckbox, FormLayout.row(borderColorButtons)],
            [borderWidthButton, row(borderWidthRow, label(String(localized: "px")))],
            [frameButton, frameSizePopUp],
            [NSGridCell.emptyContentView, secondaryLabel(String(localized: "Frames use Image Sizing’s Resolution instead of Resize to Fit."))],
        ])
    }

    private func postProcessing() -> NSView {
        popUp(afterExportPopUp, ExportSettings.AfterExport.allCases.map(\.title), id: "exportAfterExport")
        chooseApplicationButton.target = self
        chooseApplicationButton.action = #selector(chooseApplication(_:))
        applicationLabel.lineBreakMode = .byTruncatingMiddle
        applicationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return grid([
            [label(String(localized: "After Export:")), afterExportPopUp],
            [label(String(localized: "Application:")), row(applicationLabel, chooseApplicationButton)],
        ])
    }

    // MARK: Builders

    private func popUp(_ popUp: NSPopUpButton, _ titles: [String], id: String? = nil) {
        popUp.removeAllItems()
        popUp.addItems(withTitles: titles)
        popUp.target = self
        popUp.action = #selector(controlChanged(_:))
        if let id { popUp.setAccessibilityIdentifier(id) }
    }

    private func control(_ button: NSButton) {
        button.target = self
        button.action = #selector(controlChanged(_:))
    }

    private func field(_ field: NSTextField, width: CGFloat? = nil) {
        field.target = self
        field.action = #selector(controlChanged(_:))
        field.delegate = self
        field.cell?.sendsActionOnEndEditing = true
        if let width { field.widthAnchor.constraint(equalToConstant: width).isActive = true }
    }

    private func grid(_ rows: [[NSView]]) -> NSGridView { FormLayout.grid(rows) }
    private func row(_ views: NSView...) -> NSStackView { FormLayout.row(views) }
    private func label(_ title: String) -> NSTextField { FormLayout.label(title) }
    private func secondaryLabel(_ title: String) -> NSTextField { FormLayout.secondaryLabel(title) }
    private func spacer() -> NSView { FormLayout.spacer() }
}

/// Layout for forms laid out like Lightroom's Export dialog: a grid of trailing labels and their controls.
enum FormLayout {
    static func grid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 140
        grid.column(at: 1).xPlacement = .leading
        return grid
    }

    static func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.spacing = 8
        stack.alignment = .firstBaseline
        return stack
    }

    static func label(_ title: String) -> NSTextField {
        NSTextField(labelWithString: title)
    }

    static func secondaryLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.textColor = .secondaryLabelColor
        return label
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }
}

/// Keeps a scroll view's document pinned to the top.
final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}
