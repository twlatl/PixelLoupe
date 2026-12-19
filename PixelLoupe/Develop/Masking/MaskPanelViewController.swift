import AppKit

/// The Masking panel: the photo's masks, a pop-up of mask tools to add a linear or radial gradient, a brush, the
/// subject, sky or background, or a color, luminance or depth range, and the selected mask's sliders (and the brush's,
/// the edge of what was found, or the range it selects). Every edit calls `onChange` (final ones are saved and undoable).
final class MaskPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private(set) var masks: [PhotoAdjustments.LocalAdjustment] = []
    private(set) var selectedID: UUID? {
        // A wheel hidden with its eye belongs to the mask it was hidden in.
        didSet { if selectedID != oldValue, !sections.mutedWheels.isEmpty { clearMutedWheels(); onMuteWheels?(nil, []) } }
    }

    var onChange: ((_ masks: [PhotoAdjustments.LocalAdjustment], _ isFinal: Bool, _ actionName: String) -> Void)?
    var onSelectionChange: ((UUID?) -> Void)?
    /// A Color Grading wheel's eye was switched in the selected mask: the preview should leave out these wheels of it.
    var onMuteWheels: ((_ mask: UUID?, _ wheels: Set<ColorGradingTab>) -> Void)?
    /// For Color Grading's color wells in the mask's sections: the photo's pixels with Color Grading off.
    var ungradedPixels: (() async -> [ColorGradingSwatches.RGB])? {
        get { sections.ungradedPixels }
        set { sections.ungradedPixels = newValue }
    }

    /// Whether the photo is edited in HDR, which the mask's Tone Curve follows.
    var photoIsHDR: Bool {
        get { sections.photoIsHDR }
        set { sections.photoIsHDR = newValue }
    }
    /// How many stops above SDR white the photo covers.
    var hdrStops: Double {
        get { sections.hdrStops }
        set { sections.hdrStops = newValue }
    }
    /// The photo's histogram, drawn behind the mask's Tone Curve.
    var histogram: Histogram? {
        get { sections.histogram }
        set { sections.histogram = newValue }
    }
    /// A color well's eyedropper was switched on for one of the mask's wheels, or off (`nil`).
    var onPickGradingColor: ((ColorGradingTab?) -> Void)? {
        get { sections.onPickGradingColor }
        set { sections.onPickGradingColor = newValue }
    }

    /// A color well's eyedropper was dragged onto the photo for one of the mask's wheels (screen coordinates).
    var onDropGradingColor: ((ColorGradingTab, NSPoint) -> Void)? {
        get { sections.onDropGradingColor }
        set { sections.onDropGradingColor = newValue }
    }

    func closeColorWell() { sections.closeColorWell() }
    func endGradingColorPicking() { sections.endGradingColorPicking() }

    /// Sets one of the selected mask's wheels from a picked color, as one undoable edit (`false` for a gray).
    @discardableResult
    func applyGradingColor(_ color: ColorGradingSwatches.RGB, to tab: ColorGradingTab) -> Bool {
        sections.applyGradingColor(color, to: tab)
    }
    var onAdd: ((MaskKind) -> Void)?
    var onOverlayChange: ((Bool) -> Void)?
    var onBrushChange: ((MaskGeometry.BrushSettings) -> Void)?
    /// Show Luminance Map or Show Depth Map was switched: the preview shows the selected range mask's map.
    var onShowMapChange: ((Bool) -> Void)?

    enum MaskKind: CaseIterable, Sendable {
        case linear, radial, brush, subject, sky, background, colorRange, luminanceRange, depthRange

        /// Its name in the pop-up, and its masks' type.
        var title: String {
            switch self {
            case .linear: String(localized: "Linear Gradient")
            case .radial: String(localized: "Radial Gradient")
            case .brush: String(localized: "Brush")
            case .subject: String(localized: "Subject")
            case .sky: String(localized: "Sky")
            case .background: String(localized: "Background")
            case .colorRange: String(localized: "Color Range")
            case .luminanceRange: String(localized: "Luminance Range")
            case .depthRange: String(localized: "Depth Range")
            }
        }

        var toolTip: String {
            switch self {
            case .linear: String(localized: "Add a Linear Gradient (M)")
            case .radial: String(localized: "Add a Radial Gradient (⇧M)")
            case .brush: String(localized: "Add a Brush (K)")
            case .subject: String(localized: "Select Subject")
            case .sky: String(localized: "Select Sky")
            case .background: String(localized: "Select Background")
            case .colorRange: String(localized: "Select a range of colors sampled from the photo")
            case .luminanceRange: String(localized: "Select a range of brightness sampled from the photo")
            case .depthRange: String(localized: "Select a range of depth sampled from the photo")
            }
        }

        var symbolName: String {
            switch self {
            case .linear: "square.bottomhalf.filled"
            case .radial: "circle.dashed"
            case .brush: "paintbrush.pointed"
            case .subject: "person.crop.rectangle"
            case .sky: "cloud.sun"
            case .background: "photo"
            case .colorRange: "eyedropper.halffull"
            case .luminanceRange: "sun.max"
            case .depthRange: "square.3.layers.3d"
            }
        }

        /// The pop-up's groups: shapes, what's found in the photo, and ranges.
        static let groups: [[MaskKind]] = [[.linear, .radial, .brush], [.subject, .sky, .background], [.colorRange, .luminanceRange, .depthRange]]

        /// The kind a mask was added as (its first shape's).
        init?(_ mask: PhotoAdjustments.LocalAdjustment) {
            switch mask.components.first?.shape {
            case .linear?: self = .linear
            case .radial?: self = .radial
            case .brush?: self = .brush
            case .subject?: self = .subject
            case .sky?: self = .sky
            case .background?: self = .background
            case .colorRange?: self = .colorRange
            case .luminanceRange?: self = .luminanceRange
            case .depthRange?: self = .depthRange
            case nil: return nil
            }
        }
    }

    /// Whether what the selected mask needs found in the photo (its subject, sky or depth) has been found.
    var subjectStatus = SubjectMatteStore.Status.finding {
        didSet { if subjectStatus != oldValue { refreshers.forEach { $0() } } }
    }

    /// Where the sky model is (``SkyModel``), for a Sky mask: while it downloads, the panel says so.
    var skyModelState = SkyModel.shared.state {
        didSet { if skyModelState != oldValue { refreshers.forEach { $0() } } }
    }

    /// Whether the photo's file has a depth map of its own, for Use Device Depth.
    var hasDeviceDepth = false {
        didSet { if hasDeviceDepth != oldValue { refresh() } }
    }

    /// Show Luminance Map / Show Depth Map: the preview shows the selected range mask's map.
    var showsMap: Bool {
        get { showMapCheckbox.state == .on }
        set { showMapCheckbox.state = newValue ? .on : .off }
    }

    /// What the next brush stroke is painted with (the Brush sliders, and [ ] ⇧[ ⇧] on the photo).
    var brush = MaskGeometry.BrushSettings() {
        didSet {
            guard brush != oldValue else { return }
            brushRefreshers.forEach { $0() }
            onBrushChange?(brush)
        }
    }

    var isEditingEnabled = true {
        didSet { setControlsEnabled(isEditingEnabled, in: view) }
    }

    private let kindPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let table = NSTableView()
    private let overlayCheckbox = NSButton(checkboxWithTitle: String(localized: "Show Overlay (O)"), target: nil, action: nil)
    private let kindLabel = NSTextField(labelWithString: "")
    private let invertSwitch = NSSwitch()
    private let sections = AdjustmentsPanelViewController(scope: .mask)
    private let detail = NSStackView()
    private var refreshers: [() -> Void] = []
    private var brushRefreshers: [() -> Void] = []
    private let brushControls = NSStackView()
    private let subjectControls = NSStackView()
    private let refineHint = NSTextField(wrappingLabelWithString: String(localized: "Refine with the brush: drag on the photo to add to the selection, ⌥-drag to take away."))
    private let swatch = NSView()
    private let colorControls = NSStackView()
    private let rangeControls = NSStackView()
    private let rangeBar = MaskRangeBar()
    private let showMapCheckbox = NSButton(checkboxWithTitle: String(localized: "Show Luminance Map"), target: nil, action: nil)
    private let deviceDepthCheckbox = NSButton(checkboxWithTitle: String(localized: "Use Device Depth"), target: nil, action: nil)
    private var actionTargets: [ActionTarget] = []
    /// The targets for each row's checkbox and delete button (replaced whenever the rows are rebuilt).
    private var rowTargets: [UUID: ActionTarget] = [:]
    private var rowDeleteTargets: [UUID: ActionTarget] = [:]
    private let emptyLabel = NSTextField(wrappingLabelWithString: String(localized: "Choose a mask tool to adjust part of the photo: a linear (M) or radial (⇧M) gradient, a brush (K), the subject, sky or background, or a range of colors, luminance or depth."))

    private var selected: PhotoAdjustments.LocalAdjustment? { masks.first { $0.id == selectedID } }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "MASKING"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .secondaryLabelColor

        // A pop-up of mask tools (RAW-318): choosing one adds that kind of mask, and it shows the selected mask's
        // kind ("New Mask" without one).
        kindPicker.controlSize = .small
        kindPicker.setAccessibilityIdentifier("addMask")
        kindPicker.setAccessibilityLabel(String(localized: "Mask Tool"))
        kindPicker.toolTip = String(localized: "Choose a mask tool to add a mask")
        let placeholder = NSMenuItem(title: String(localized: "New Mask"), action: nil, keyEquivalent: "")
        placeholder.isHidden = true
        kindPicker.menu?.addItem(placeholder)
        for (index, group) in MaskKind.groups.enumerated() {
            if index > 0 { kindPicker.menu?.addItem(.separator()) }
            for kind in group {
                let item = NSMenuItem(title: kind.title, action: nil, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)
                item.toolTip = kind.toolTip
                item.representedObject = kind.title
                kindPicker.menu?.addItem(item)
            }
        }
        let pickTarget = ActionTarget { [weak self] control in
            let title = (control as! NSPopUpButton).selectedItem?.representedObject as? String
            guard let kind = MaskKind.allCases.first(where: { $0.title == title }) else { return }
            self?.onAdd?(kind)
            // Back to the selected mask's kind, if adding didn't change it (no photo).
            self?.showSelectedKind()
        }
        kindPicker.target = pickTarget
        kindPicker.action = #selector(ActionTarget.fire(_:))
        actionTargets.append(pickTarget)

        overlayCheckbox.controlSize = .small
        overlayCheckbox.setAccessibilityIdentifier("maskOverlayCheckbox")
        let overlayTarget = ActionTarget { [weak self] button in self?.onOverlayChange?((button as! NSButton).state == .on) }
        overlayCheckbox.target = overlayTarget
        overlayCheckbox.action = #selector(ActionTarget.fire(_:))
        actionTargets.append(overlayTarget)

        let column = NSTableColumn(identifier: .init("mask"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        // Tall enough for each mask's thumbnail.
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.setAccessibilityLabel(String(localized: "Masks"))
        table.setAccessibilityIdentifier("maskList")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .bezelBorder
        // Room for four masks.
        scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight * 4 + 4).isActive = true

        emptyLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        emptyLabel.textColor = .secondaryLabelColor

        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 8
        buildDetail()

        let stack = NSStackView(views: [title, kindPicker, overlayCheckbox, scroll, emptyLabel, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 20, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [kindPicker, scroll, detail] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true }

        let document = FlippedView()
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        let outer = NSScrollView()
        outer.documentView = document
        outer.hasVerticalScroller = true
        outer.autohidesScrollers = true
        outer.drawsBackground = false
        outer.setAccessibilityIdentifier("maskPanel")
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: outer.contentView.widthAnchor).isActive = true
        document.topAnchor.constraint(equalTo: outer.contentView.topAnchor).isActive = true
        view = outer
        refresh()
    }

    // MARK: - Detail

    private func buildDetail() {
        buildHeader()

        let amount = SliderRow(title: String(localized: "Amount"), range: 0...1, defaultValue: 1, format: { String(format: "%.0f", $0 * 100) })
        amount.setAccessibilityIdentifier("slider.Mask.Amount")
        amount.slider.setAccessibilityIdentifier("slider.Mask.Amount")
        amount.onChange = { [weak self] value, isFinal in self?.edit(String(localized: "Mask Amount"), isFinal: isFinal) { $0.amount = value } }
        refreshers.append { [weak self, weak amount] in amount?.value = self?.selected?.amount ?? 1 }
        detail.addArrangedSubview(amount)
        amount.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
        // A Subject, Sky or Background mask shows its edge, then (Subject and Background) the brush that refines it.
        buildSubjectControls()
        buildBrushControls()
        // A Color Range mask shows Refine, a Luminance or Depth Range mask its range (RAW-318).
        buildColorControls()
        buildRangeControls()

        // The mask's own Develop sections (RAW-193), the Adjust panel's controls bound to the mask's settings.
        addChild(sections)
        sections.onChange = { [weak self] adjustments, isFinal, action in
            self?.edit(action, isFinal: isFinal) { $0.settings = PhotoAdjustments.LocalSettings(adjustments) }
        }
        sections.onMuteWheels = { [weak self] wheels in
            guard let self else { return }
            onMuteWheels?(wheels.isEmpty ? nil : selectedID, wheels)
        }
        refreshers.append { [weak self] in
            guard let self else { return }
            sections.display((selected?.settings ?? .init()).adjustments, asShotWhiteBalance: (0, 0), isRaw: false)
        }
        detail.addArrangedSubview(sections.view)
        sections.view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }

    /// Size, Feather, Flow and Density for the next stroke, shown while a brush mask is selected.
    private func buildBrushControls() {
        let percent: (Double) -> String = { String(format: "%.0f", $0 * 100) }
        let defaults = MaskGeometry.BrushSettings()
        let rows: [(String, ClosedRange<Double>, WritableKeyPath<MaskGeometry.BrushSettings, Double>, (Double) -> String)] = [
            (String(localized: "Size"), MaskGeometry.BrushSettings.sizeRange, \.size, { String(format: "%.1f", $0 * 100) }),
            (String(localized: "Feather"), 0...1, \.feather, percent),
            (String(localized: "Flow"), 0...1, \.flow, percent),
            (String(localized: "Density"), 0...1, \.density, percent),
        ]
        brushControls.orientation = .vertical
        brushControls.alignment = .leading
        brushControls.spacing = 8
        brushControls.setAccessibilityIdentifier("brushControls")
        refineHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        refineHint.textColor = .secondaryLabelColor
        refineHint.setAccessibilityIdentifier("refineHint")
        brushControls.addArrangedSubview(refineHint)
        refineHint.widthAnchor.constraint(equalTo: brushControls.widthAnchor).isActive = true
        for (name, range, path, format) in rows {
            let row = SliderRow(title: name, range: range, defaultValue: defaults[keyPath: path], format: format)
            row.setAccessibilityIdentifier("slider.Brush.\(name)")
            row.slider.setAccessibilityIdentifier("slider.Brush.\(name)")
            // Only the next stroke changes, so there is nothing to undo.
            row.onChange = { [weak self] value, _ in self?.brush[keyPath: path] = value }
            brushRefreshers.append { [weak self, weak row] in row?.value = self?.brush[keyPath: path] ?? 0 }
            brushControls.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: brushControls.widthAnchor).isActive = true
        }
        // A line between the brush and the mask's Develop sliders below it.
        let separator = NSBox()
        separator.boxType = .separator
        separator.setAccessibilityIdentifier("brushSeparator")
        brushControls.setCustomSpacing(12, after: brushControls.arrangedSubviews.last!)
        brushControls.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: brushControls.widthAnchor).isActive = true
        brushRefreshers.forEach { $0() }
        refreshers.append { [weak self] in
            guard let self else { return }
            let refines = selected?.usesSubject ?? false
            brushControls.isHidden = !(refines || (selected?.components.contains(where: \.shape.isBrush) ?? false))
            refineHint.isHidden = !refines
        }
        detail.addArrangedSubview(brushControls)
        detail.setCustomSpacing(12, after: brushControls)
        brushControls.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }

    /// Feather and Edge for a Subject or Background mask, and whether its subject has been found.
    private func buildSubjectControls() {
        subjectControls.orientation = .vertical
        subjectControls.alignment = .leading
        subjectControls.spacing = 8
        subjectControls.setAccessibilityIdentifier("subjectControls")

        let status = NSTextField(wrappingLabelWithString: "")
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.setAccessibilityIdentifier("subjectStatus")
        subjectControls.addArrangedSubview(status)

        let rows: [(String, ClosedRange<Double>, WritableKeyPath<PhotoAdjustments.SubjectSelection, Double>, Double, (Double) -> String)] = [
            (String(localized: "Feather"), 0...1, \.feather, PhotoAdjustments.SubjectSelection().feather, { String(format: "%.0f", $0 * 100) }),
            (String(localized: "Edge"), -1...1, \.edge, 0, MaskPanelViewController.signedPercent),
        ]
        var sliders: [SliderRow] = []
        for (name, range, path, defaultValue, format) in rows {
            let row = SliderRow(title: name, range: range, defaultValue: defaultValue, format: format)
            row.setAccessibilityIdentifier("slider.Subject.\(name)")
            row.slider.setAccessibilityIdentifier("slider.Subject.\(name)")
            row.onChange = { [weak self] value, isFinal in
                self?.edit(String(localized: "Mask \(name)"), isFinal: isFinal) { mask in
                    for index in mask.components.indices {
                        mask.components[index].shape = mask.components[index].shape.withSubjectSelection { $0[keyPath: path] = value }
                    }
                }
            }
            refreshers.append { [weak self, weak row] in
                let selection = self?.selected?.components.lazy.compactMap(\.shape.subjectSelection).first
                row?.value = selection?[keyPath: path] ?? defaultValue
            }
            subjectControls.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: subjectControls.widthAnchor).isActive = true
            sliders.append(row)
        }
        let separator = NSBox()
        separator.boxType = .separator
        subjectControls.setCustomSpacing(12, after: sliders.last!)
        subjectControls.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: subjectControls.widthAnchor).isActive = true
        status.widthAnchor.constraint(equalTo: subjectControls.widthAnchor).isActive = true

        refreshers.append { [weak self] in
            guard let self else { return }
            let isSky = selected.flatMap(MaskKind.init) == .sky
            subjectControls.isHidden = !(selected?.usesSubject ?? false) && !isSky
            // Found: just the sliders. Not yet, or nothing found: say so (the sliders have nothing to work on).
            status.stringValue = switch subjectStatus {
            case .finding: isSky ? String(localized: "Finding the sky…") : String(localized: "Finding the subject…")
            case .noSubject: isSky ? String(localized: "No sky found") : String(localized: "No subject found")
            case .found: ""
            }
            // The sky model on its way: the sky shown is found without it, and is found again when it's here.
            if isSky, case .downloading(let progress) = skyModelState {
                let note = String(localized: "Downloading the sky model (\(Int((progress * 100).rounded()))%)…")
                status.stringValue = status.stringValue.isEmpty ? note : status.stringValue + " " + note
            }
            status.isHidden = status.stringValue.isEmpty
            for slider in sliders { slider.isHidden = subjectStatus == .noSubject }
        }
        detail.addArrangedSubview(subjectControls)
        detail.setCustomSpacing(12, after: subjectControls)
        subjectControls.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }

    /// A Color Range mask's Refine, and how to sample.
    private func buildColorControls() {
        colorControls.orientation = .vertical
        colorControls.alignment = .leading
        colorControls.spacing = 8
        colorControls.setAccessibilityIdentifier("colorRangeControls")
        let refine = SliderRow(title: String(localized: "Refine"), range: 0...1, defaultValue: PhotoAdjustments.ColorRange().refine,
                               format: { String(format: "%.0f", $0 * 100) })
        refine.setAccessibilityIdentifier("slider.ColorRange.Refine")
        refine.slider.setAccessibilityIdentifier("slider.ColorRange.Refine")
        refine.onChange = { [weak self] value, isFinal in
            self?.edit(String(localized: "Refine"), isFinal: isFinal) { mask in
                for index in mask.components.indices {
                    if case .colorRange(var range) = mask.components[index].shape {
                        range.refine = value
                        mask.components[index].shape = .colorRange(range)
                    }
                }
            }
        }
        refreshers.append { [weak self] in
            guard let self else { return }
            let range = selected?.components.lazy.compactMap { if case .colorRange(let range) = $0.shape { range } else { nil } }.first
            colorControls.isHidden = range == nil
            refine.value = range?.refine ?? PhotoAdjustments.ColorRange().refine
        }
        colorControls.addArrangedSubview(refine)
        refine.widthAnchor.constraint(equalTo: colorControls.widthAnchor).isActive = true
        addInfo("colors", to: colorControls)
        detail.addArrangedSubview(colorControls)
        detail.setCustomSpacing(12, after: colorControls)
        colorControls.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }

    /// A Luminance or Depth Range mask's range bar, Show Luminance Map or Show Depth Map, Use Device Depth, and how to
    /// sample.
    private func buildRangeControls() {
        rangeControls.orientation = .vertical
        rangeControls.alignment = .leading
        rangeControls.spacing = 8
        rangeControls.setAccessibilityIdentifier("rangeControls")

        let lowerLabel = NSTextField(labelWithString: "0/0"), upperLabel = NSTextField(labelWithString: "100/100")
        for (label, identifier) in [(lowerLabel, "rangeLower"), (upperLabel, "rangeUpper")] {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.setAccessibilityIdentifier(identifier)
            label.setContentHuggingPriority(.required, for: .horizontal)
        }
        lowerLabel.alignment = .left
        upperLabel.alignment = .right
        lowerLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        upperLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        rangeBar.setAccessibilityIdentifier("maskRangeBar")
        rangeBar.onChange = { [weak self, weak lowerLabel, weak upperLabel] range, isFinal in
            guard let self else { return }
            lowerLabel?.stringValue = rangeBar.lowerLabel
            upperLabel?.stringValue = rangeBar.upperLabel
            edit(String(localized: "Mask Range"), isFinal: isFinal) { mask in
                for index in mask.components.indices {
                    switch mask.components[index].shape {
                    case .luminanceRange(var luminance):
                        luminance.range = range
                        mask.components[index].shape = .luminanceRange(luminance)
                    case .depthRange(var depth):
                        depth.range = range
                        mask.components[index].shape = .depthRange(depth)
                    default:
                        break
                    }
                }
            }
        }
        let barRow = NSStackView(views: [lowerLabel, rangeBar, upperLabel])
        barRow.spacing = 4
        barRow.alignment = .top
        rangeControls.addArrangedSubview(barRow)
        barRow.widthAnchor.constraint(equalTo: rangeControls.widthAnchor).isActive = true

        for checkbox in [showMapCheckbox, deviceDepthCheckbox] { checkbox.controlSize = .small }
        showMapCheckbox.setAccessibilityIdentifier("maskShowMap")
        let mapTarget = ActionTarget { [weak self] button in self?.onShowMapChange?((button as! NSButton).state == .on) }
        showMapCheckbox.target = mapTarget
        showMapCheckbox.action = #selector(ActionTarget.fire(_:))
        actionTargets.append(mapTarget)
        deviceDepthCheckbox.setAccessibilityIdentifier("maskUseDeviceDepth")
        deviceDepthCheckbox.toolTip = String(localized: "Use the depth map the camera saved in the photo, rather than depth estimated from it")
        let depthTarget = ActionTarget { [weak self] button in
            let on = (button as! NSButton).state == .on
            self?.edit(String(localized: "Use Device Depth"), isFinal: true) { mask in
                for index in mask.components.indices {
                    if case .depthRange(var depth) = mask.components[index].shape {
                        depth.usesDeviceDepth = on
                        mask.components[index].shape = .depthRange(depth)
                    }
                }
            }
        }
        deviceDepthCheckbox.target = depthTarget
        deviceDepthCheckbox.action = #selector(ActionTarget.fire(_:))
        actionTargets.append(depthTarget)
        rangeControls.addArrangedSubview(showMapCheckbox)
        rangeControls.addArrangedSubview(deviceDepthCheckbox)

        let status = NSTextField(wrappingLabelWithString: "")
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.setAccessibilityIdentifier("depthStatus")
        rangeControls.addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: rangeControls.widthAnchor).isActive = true
        let info = addInfo("luminance", to: rangeControls)

        refreshers.append { [weak self, weak lowerLabel, weak upperLabel] in
            guard let self else { return }
            let shape = selected?.components.first?.shape
            let depth: PhotoAdjustments.DepthRange? = if case .depthRange(let depth)? = shape { depth } else { nil }
            guard shape?.isLevelRange == true else {
                rangeControls.isHidden = true
                return
            }
            rangeControls.isHidden = false
            // Until the eyedropper samples the photo, the whole scale, and nothing to drag.
            rangeBar.range = shape?.range ?? .all
            rangeBar.isEnabled = isEditingEnabled && shape?.range != nil
            rangeBar.setAccessibilityLabel(depth == nil ? String(localized: "Luminance Range") : String(localized: "Depth Range"))
            // Depth goes from near (dark) to far (light), as the depth map shows it.
            lowerLabel?.stringValue = rangeBar.lowerLabel
            upperLabel?.stringValue = rangeBar.upperLabel
            showMapCheckbox.title = depth == nil ? String(localized: "Show Luminance Map") : String(localized: "Show Depth Map")
            deviceDepthCheckbox.isHidden = depth == nil
            // Only a file with its own depth map can use it; without one, the estimate is used whatever it says.
            deviceDepthCheckbox.state = depth?.usesDeviceDepth == true && hasDeviceDepth ? .on : .off
            info.stringValue = Self.info(depth == nil ? "luminance" : "depth")
            status.stringValue = depth != nil && subjectStatus == .finding ? String(localized: "Estimating depth…") : ""
            status.isHidden = status.stringValue.isEmpty
        }
        detail.addArrangedSubview(rangeControls)
        detail.setCustomSpacing(12, after: rangeControls)
        rangeControls.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }

    nonisolated static func info(_ what: String) -> String {
        switch what {
        case "colors": String(localized: "Click anywhere to sample colors. To remove areas, create a subtract tool.")
        case "luminance": String(localized: "Click anywhere to sample luminance. To remove areas, create a subtract tool.")
        case "depth": String(localized: "Click anywhere to sample depth. To remove areas, create a subtract tool.")
        default: "Click anywhere to sample \(what). To remove areas, create a subtract tool."
        }
    }

    /// The ⓘ line saying how a range mask samples the photo.
    @discardableResult
    private func addInfo(_ what: String, to stack: NSStackView) -> NSTextField {
        let icon = NSImageView(image: NSImage(systemSymbolName: "info.circle.fill", accessibilityDescription: String(localized: "Info"))!)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(wrappingLabelWithString: Self.info(what))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityIdentifier("rangeInfo")
        let row = NSStackView(views: [icon, label])
        row.alignment = .top
        row.spacing = 6
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return label
    }

    /// The mask's type on the left (and a Color Range's sampled color) and the Invert switch on the right, above every
    /// mask's controls.
    private func buildHeader() {
        kindLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        kindLabel.setAccessibilityIdentifier("maskKind")
        kindLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        refreshers.append { [weak self] in
            // An imported Lightroom mask can mix shapes; it is named after its first.
            self?.kindLabel.stringValue = self?.selected?.components.first?.shape.title ?? ""
        }
        // A Color Range's first sampled color, once there is one.
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 6
        swatch.layer?.borderWidth = 1
        swatch.setAccessibilityElement(true)
        swatch.setAccessibilityRole(.image)
        swatch.setAccessibilityLabel(String(localized: "Sampled Color"))
        swatch.setAccessibilityIdentifier("colorRangeSwatch")
        swatch.widthAnchor.constraint(equalToConstant: 12).isActive = true
        swatch.heightAnchor.constraint(equalToConstant: 12).isActive = true
        refreshers.append { [weak self] in
            guard let self else { return }
            let sample: PhotoAdjustments.ColorSample? = if case .colorRange(let range)? = selected?.components.first?.shape {
                range.samples.first
            } else { nil }
            swatch.isHidden = sample == nil
            guard let sample else { return }
            let rgb = RangeMaskRenderer.sRGB(lightness: sample.lightness, a: sample.a, b: sample.b)
            swatch.layer?.backgroundColor = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1).cgColor
            swatch.layer?.borderColor = NSColor.separatorColor.cgColor
            swatch.toolTip = sampleCount(of: selected).map { String(localized: "\($0) sampled colors") }
        }

        let invertLabel = NSTextField(labelWithString: String(localized: "Invert"))
        invertLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        invertSwitch.controlSize = .small
        invertSwitch.setAccessibilityLabel(String(localized: "Invert"))
        invertSwitch.setAccessibilityIdentifier("maskInvert")
        let invertTarget = ActionTarget { [weak self] control in
            let on = (control as! NSSwitch).state == .on
            self?.edit(String(localized: "Invert Mask"), isFinal: true) { $0.setInverted(on) }
        }
        invertSwitch.target = invertTarget
        invertSwitch.action = #selector(ActionTarget.fire(_:))
        actionTargets.append(invertTarget)
        refreshers.append { [weak self] in
            self?.invertSwitch.state = (self?.selected?.components.first?.isInverted ?? false) ? .on : .off
        }

        let header = NSStackView(views: [kindLabel, swatch, NSView(), invertLabel, invertSwitch])
        header.spacing = 6
        detail.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
    }

    /// How many colors a Color Range mask has sampled.
    private func sampleCount(of mask: PhotoAdjustments.LocalAdjustment?) -> Int? {
        guard case .colorRange(let range)? = mask?.components.first?.shape else { return nil }
        return range.samples.count
    }

    nonisolated private static func signedPercent(_ value: Double) -> String {
        let rounded = (value * 100).rounded()
        return rounded == 0 ? "0" : String(format: "%+.0f", rounded)
    }

    private func edit(_ action: String, isFinal: Bool, _ change: (inout PhotoAdjustments.LocalAdjustment) -> Void) {
        guard let index = masks.firstIndex(where: { $0.id == selectedID }) else { return }
        change(&masks[index])
        reloadRowOnly(index)
        onChange?(masks, isFinal, action)
    }

    /// Deletes a mask; deleting the selected one selects the next (or the last).
    private func delete(_ id: UUID) {
        guard let index = masks.firstIndex(where: { $0.id == id }) else { return }
        masks.remove(at: index)
        if selectedID == id { selectedID = masks.indices.contains(index) ? masks[index].id : masks.last?.id }
        onSelectionChange?(selectedID)
        onChange?(masks, true, String(localized: "Delete Mask"))
        refresh()
    }

    /// Shows every Color Grading wheel again (another photo is shown).
    func clearMutedWheels() {
        sections.clearMutedWheels()
    }

    // MARK: - Showing

    /// Shows the photo's masks, keeping the selection if it is still there.
    func display(masks: [PhotoAdjustments.LocalAdjustment], selecting id: UUID? = nil) {
        self.masks = masks
        if let id, masks.contains(where: { $0.id == id }) {
            selectedID = id
        } else if !masks.contains(where: { $0.id == selectedID }) {
            selectedID = masks.first?.id
        }
        refresh()
    }

    /// Takes masks edited elsewhere (moved on the preview) without rebuilding the panel, so its next
    /// slider edit starts from them instead of putting the old shapes back.
    func update(masks: [PhotoAdjustments.LocalAdjustment]) {
        self.masks = masks
    }

    func select(_ id: UUID?) {
        selectedID = id
        refresh()
    }

    private func refresh() {
        guard isViewLoaded else { return }
        table.reloadData()
        if let index = masks.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes([index], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        refreshers.forEach { $0() }
        showSelectedKind()
        detail.isHidden = selected == nil
        emptyLabel.isHidden = !masks.isEmpty
        setControlsEnabled(isEditingEnabled, in: view)
    }

    /// Shows the selected mask's kind in the pop-up ("New Mask" without a selection).
    private func showSelectedKind() {
        let title = selected.flatMap(MaskKind.init)?.title
        if let index = kindPicker.itemArray.firstIndex(where: { title != nil && $0.representedObject as? String == title }) {
            kindPicker.selectItem(at: index)
        } else {
            kindPicker.selectItem(at: 0)
        }
    }

    private func reloadRowOnly(_ index: Int) {
        table.reloadData(forRowIndexes: [index], columnIndexes: [0])
        table.selectRowIndexes([index], byExtendingSelection: false)
        updateThumbnailBorders()
    }

    var overlayVisible: Bool {
        get { overlayCheckbox.state == .on }
        set { overlayCheckbox.state = newValue ? .on : .off }
    }

    private func setControlsEnabled(_ enabled: Bool, in view: NSView) {
        for subview in view.subviews {
            // Use Device Depth only for a file with a depth map of its own.
            if let control = subview as? NSControl, control !== table {
                control.isEnabled = enabled && (control !== deviceDepthCheckbox || hasDeviceDepth)
                    && (control !== rangeBar || selected?.components.first?.shape.range != nil)
            }
            setControlsEnabled(enabled, in: subview)
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { masks.count }

    static let rowHeight: CGFloat = 46
    /// A mask's thumbnail in its row, points.
    static let thumbnailSize = CGSize(width: 52, height: 36)

    /// Each mask's thumbnail (what it selects, white on black), by mask; Develop renders them.
    var thumbnails: [UUID: NSImage] = [:] {
        didSet {
            guard isViewLoaded else { return }
            // Only the rows the table has: `update(masks:)` changes `masks` without reloading it, and asking it for a
            // row it doesn't have throws.
            for (row, mask) in masks.enumerated() where row < table.numberOfRows && thumbnails[mask.id] !== oldValue[mask.id] {
                guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false),
                      let view = Self.find("maskThumbnail.\(row)", in: cell) as? NSImageView else { continue }
                view.image = thumbnails[mask.id]
            }
        }
    }

    private static func find(_ identifier: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == identifier { return view }
        return view.subviews.lazy.compactMap { find(identifier, in: $0) }.first
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // The table may lay out rows before it's reloaded after `update(masks:)` changed how many there are.
        guard masks.indices.contains(row) else { return nil }
        let mask = masks[row]
        let id = mask.id
        // An eye to show or hide the mask's adjustment (eye.slash while it's off).
        let eye = NSButton(image: NSImage(systemSymbolName: mask.isEnabled ? "eye" : "eye.slash",
                                          accessibilityDescription: nil)!, target: nil, action: nil)
        eye.isBordered = false
        eye.imagePosition = .imageOnly
        eye.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        eye.contentTintColor = mask.isEnabled ? .labelColor : .tertiaryLabelColor
        eye.setAccessibilityLabel(mask.isEnabled ? String(localized: "Hide \(mask.name)") : String(localized: "Show \(mask.name)"))
        eye.toolTip = mask.isEnabled ? String(localized: "Hide this mask's adjustment") : String(localized: "Show this mask's adjustment")
        eye.setAccessibilityIdentifier("maskVisibility.\(row)")
        eye.isEnabled = isEditingEnabled
        let target = ActionTarget { [weak self] _ in
            self?.selectedID = id
            self?.edit(mask.isEnabled ? String(localized: "Hide Mask") : String(localized: "Show Mask"), isFinal: true) { $0.isEnabled.toggle() }
            self?.onSelectionChange?(id)
        }
        eye.target = target
        eye.action = #selector(ActionTarget.fire(_:))
        rowTargets[id] = target
        eye.widthAnchor.constraint(equalToConstant: 22).isActive = true

        // What the mask selects, white on black (Develop renders it; blank until then).
        let thumbnail = NSImageView()
        thumbnail.image = thumbnails[id]
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.backgroundColor = NSColor.black.cgColor
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.borderWidth = 1
        thumbnail.layer?.borderColor = (id == selectedID ? NSColor.white : NSColor.separatorColor).cgColor
        thumbnail.alphaValue = mask.isEnabled ? 1 : 0.45
        thumbnail.setAccessibilityElement(true)
        thumbnail.setAccessibilityRole(.image)
        thumbnail.setAccessibilityLabel(String(localized: "\(mask.name) mask"))
        thumbnail.setAccessibilityIdentifier("maskThumbnail.\(row)")
        thumbnail.widthAnchor.constraint(equalToConstant: Self.thumbnailSize.width).isActive = true
        thumbnail.heightAnchor.constraint(equalToConstant: Self.thumbnailSize.height).isActive = true

        let name = NSTextField(labelWithString: mask.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize)
        name.textColor = mask.isEnabled ? .labelColor : .tertiaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.setAccessibilityIdentifier("maskName.\(row)")
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let delete = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Delete \(mask.name)"))!,
                              target: nil, action: nil)
        delete.isBordered = false
        delete.symbolConfiguration = NSImage.SymbolConfiguration(paletteColors: [.white, .systemRed])
        delete.toolTip = String(localized: "Delete \(mask.name)")
        delete.setAccessibilityIdentifier("deleteMask.\(row)")
        delete.isEnabled = isEditingEnabled
        let deleteTarget = ActionTarget { [weak self] _ in self?.delete(id) }
        delete.target = deleteTarget
        delete.action = #selector(ActionTarget.fire(_:))
        rowDeleteTargets[id] = deleteTarget

        let cell = NSStackView(views: [eye, thumbnail, name, NSView(), delete])
        cell.spacing = 8
        cell.setCustomSpacing(10, after: eye)
        cell.setCustomSpacing(10, after: thumbnail)
        cell.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 4)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard table.selectedRow >= 0, masks.indices.contains(table.selectedRow) else { return }
        let id = masks[table.selectedRow].id
        guard id != selectedID else { return }
        selectedID = id
        refreshers.forEach { $0() }
        showSelectedKind()
        detail.isHidden = false
        updateThumbnailBorders()
        onSelectionChange?(id)
    }

    /// The selected mask's thumbnail is outlined in white, the others in the separator color.
    private func updateThumbnailBorders() {
        for (row, mask) in masks.enumerated() where row < table.numberOfRows {
            guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false),
                  let view = Self.find("maskThumbnail.\(row)", in: cell) else { continue }
            view.layer?.borderColor = (mask.id == selectedID ? NSColor.white : NSColor.separatorColor).cgColor
        }
    }
}
