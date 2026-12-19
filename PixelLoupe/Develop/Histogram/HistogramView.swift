import AppKit

/// Lightroom-style histogram at the top of Develop's sidebar: overlapping red, green and blue
/// channels, clipping indicators in the top corners, and the shooting settings underneath, then
/// what the photo is drawn from ("Original + Smart Preview"), then the vectorscope.
///
/// Dragging across the histogram adjusts the zone under the pointer (Black Point, Shadows,
/// Exposure, Highlights, White Point); hovering names the zone and its value in place of the
/// shooting settings, as the pointer over the photo shows the color under it. Holding Option while pressing shows
/// only what's clipped, shadows or highlights by the zone, until the mouse button is let go, as in Lightroom.
///
/// In Develop, right-clicking offers what to show (``HistogramSettings``), like Lightroom Classic's.
final class HistogramView: NSView {
    /// The Library's histogram height.
    static let plotHeight: CGFloat = 96
    /// Develop's histogram is as tall as this fraction of its width, as Lightroom Classic's is.
    static let developPlotProportion: CGFloat = 0.4

    var histogram: Histogram? {
        didSet {
            guard histogram != oldValue else { return }
            plot.needsDisplay = true
            updateClipIndicators()
        }
    }

    /// How many stops above SDR white the display shows now: past it, an HDR histogram is shaded.
    var displayHeadroom = 0.0 {
        didSet {
            guard displayHeadroom != oldValue else { return }
            plot.needsDisplay = true
            updateClipIndicators()
        }
    }

    var shootingInfo = ShootingInfo() {
        didSet { updateInfo() }
    }

    /// Nil when there's no photo, or for a video.
    var sourceStatus: PhotoSourceStatus? {
        didSet {
            // A photo drawn from its original needs no note; only Smart Previews and missing originals do.
            statusLabel.stringValue = sourceStatus == .original ? "" : sourceStatus?.title ?? ""
            applySettings()
        }
    }

    /// Whether there's a photo to adjust; dragging does nothing otherwise.
    var isEditingEnabled = false {
        didSet {
            if !isEditingEnabled {
                hoveredZone = nil
                clippingZone = nil
            }
            plot.needsDisplay = true
        }
    }

    /// The clipping triangles (Develop only; the Library's histogram just shows the photo).
    var showsClippingIndicators = true {
        didSet { applySettings() }
    }

    /// What to show, chosen from the right-click menu. Nil (the Library's) offers no menu and shows
    /// only the histogram and its info.
    var settings: HistogramSettings? {
        didSet {
            guard settings != oldValue else { return }
            applySettings()
        }
    }

    /// The right-click menu or the vectorscope's pop-up changed the settings.
    var onSettingsChange: (HistogramSettings) -> Void = { _ in }

    var vectorscope: Vectorscope? {
        get { vectorscopeView.vectorscope }
        set { vectorscopeView.vectorscope = newValue }
    }

    /// The color under the pointer on the photo, shown in place of the shooting settings.
    var pointerColor: PointerColor? {
        didSet {
            guard pointerColor != oldValue else { return }
            updateInfo()
        }
    }

    /// The current settings, read when a drag starts and to show zone values.
    var adjustments: () -> PhotoAdjustments = { PhotoAdjustments() }
    /// A drag changed the settings (`isFinal` on mouse up).
    var onChange: (_ adjustments: PhotoAdjustments, _ isFinal: Bool, _ actionName: String) -> Void = { _, _, _ in }
    /// The clipping overlays to show on the preview changed (toggled, or previewed while hovering).
    var onClippingDisplayChange: (_ shadows: Bool, _ highlights: Bool) -> Void = { _, _ in }

    /// Option-clicking a zone: the preview should show only what's clipped at its end, or the photo again (nil).
    var onClippingZoneChange: (HistogramZone?) -> Void = { _ in }
    /// The zone being Option-clicked.
    private(set) var clippingZone: HistogramZone? {
        didSet { if clippingZone != oldValue { onClippingZoneChange(clippingZone) } }
    }

    /// Clipping overlays switched on (click a triangle, or J for both).
    var showsShadowClipping = false {
        didSet { clippingDisplayChanged() }
    }
    var showsHighlightClipping = false {
        didSet { clippingDisplayChanged() }
    }

    private let plot = HistogramPlotView()
    private let shadowButton = ClippingButton(isShadows: true)
    private let highlightButton = ClippingButton(isShadows: false)
    private let infoLabels = (0..<4).map { _ in NSTextField(labelWithString: "") }
    private let infoRow = NSStackView()
    private let zoneLabel = NSTextField(labelWithString: "")
    private let colorValuesLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let plotArea = NSView()
    private let infoArea = NSView()
    private let vectorscopeView = VectorscopeView()
    /// The constraints stacking the shown areas, rebuilt when one is shown or hidden.
    private var stackConstraints: [NSLayoutConstraint] = []
    private lazy var fixedPlotHeight = plot.heightAnchor.constraint(equalToConstant: Self.plotHeight)
    private lazy var proportionalPlotHeight = plot.heightAnchor.constraint(equalTo: plot.widthAnchor, multiplier: Self.developPlotProportion)
    private static let infoFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let infoRowHeight: CGFloat = 18
    private var hoveredZone: HistogramZone? {
        didSet {
            guard hoveredZone != oldValue else { return }
            plot.highlightedZone = hoveredZone
            updateInfo()
        }
    }
    private var drag: (zone: HistogramZone, startX: CGFloat, start: PhotoAdjustments, moved: Bool)?
    private var previewedClipping: (shadows: Bool, highlights: Bool) = (false, false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Histogram"))
        setAccessibilityIdentifier("histogram")

        plot.source = self
        plot.wantsLayer = true
        plot.layer?.cornerRadius = 6
        plot.layer?.masksToBounds = true
        plot.setAccessibilityElement(false)

        for button in [shadowButton, highlightButton] {
            button.target = self
            button.action = #selector(toggleClipping(_:))
            button.onHover = { [weak self] hovering in self?.previewClipping(button, hovering) }
        }

        for (index, label) in infoLabels.enumerated() {
            label.font = Self.infoFont
            label.textColor = .secondaryLabelColor
            label.alignment = index == 0 ? .left : index == infoLabels.count - 1 ? .right : .center
            label.setAccessibilityIdentifier(["histogramISO", "histogramFocalLength", "histogramAperture", "histogramShutter"][index])
            infoRow.addArrangedSubview(label)
        }
        infoRow.distribution = .equalSpacing
        zoneLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        zoneLabel.textColor = .labelColor
        zoneLabel.alignment = .center
        zoneLabel.isHidden = true
        zoneLabel.setAccessibilityIdentifier("histogramZone")
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.setAccessibilityIdentifier("histogramSourceStatus")
        colorValuesLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        colorValuesLabel.textColor = .labelColor
        colorValuesLabel.alignment = .center
        colorValuesLabel.isHidden = true
        colorValuesLabel.setAccessibilityIdentifier("histogramColorValues")

        vectorscopeView.onColorSpaceChange = { [weak self] space in
            guard let self, var settings else { return }
            settings.vectorscopeColorSpace = space
            changeSettings(to: settings)
        }

        // The histogram with its triangles, the info under it, then the vectorscope; each can be hidden.
        for view in [plot, shadowButton, highlightButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            plotArea.addSubview(view)
        }
        for view in [infoRow, zoneLabel, colorValuesLabel, statusLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            infoArea.addSubview(view)
        }
        for view in [plotArea, infoArea, vectorscopeView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            plot.topAnchor.constraint(equalTo: plotArea.topAnchor),
            plot.leadingAnchor.constraint(equalTo: plotArea.leadingAnchor),
            plot.trailingAnchor.constraint(equalTo: plotArea.trailingAnchor),
            plot.bottomAnchor.constraint(equalTo: plotArea.bottomAnchor),
            shadowButton.topAnchor.constraint(equalTo: plot.topAnchor, constant: 4),
            shadowButton.leadingAnchor.constraint(equalTo: plot.leadingAnchor, constant: 4),
            highlightButton.topAnchor.constraint(equalTo: plot.topAnchor, constant: 4),
            highlightButton.trailingAnchor.constraint(equalTo: plot.trailingAnchor, constant: -4),
            infoRow.topAnchor.constraint(equalTo: infoArea.topAnchor),
            infoRow.leadingAnchor.constraint(equalTo: infoArea.leadingAnchor, constant: 2),
            infoRow.trailingAnchor.constraint(equalTo: infoArea.trailingAnchor, constant: -2),
            // Fixed heights, so the histogram never stretches to take the sidebar's space.
            infoRow.heightAnchor.constraint(equalToConstant: Self.infoRowHeight),
            statusLabel.topAnchor.constraint(equalTo: infoRow.bottomAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: infoArea.leadingAnchor, constant: 2),
            statusLabel.trailingAnchor.constraint(equalTo: infoArea.trailingAnchor, constant: -2),
            statusLabel.bottomAnchor.constraint(equalTo: infoArea.bottomAnchor),
            zoneLabel.centerXAnchor.constraint(equalTo: infoArea.centerXAnchor),
            zoneLabel.centerYAnchor.constraint(equalTo: infoRow.centerYAnchor),
            colorValuesLabel.centerXAnchor.constraint(equalTo: infoArea.centerXAnchor),
            colorValuesLabel.centerYAnchor.constraint(equalTo: infoRow.centerYAnchor),
        ])
        applySettings()
        updateClipIndicators()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Drags adjust the photo; they must never move the window (which a click on a plain,
    /// transparent view in this window otherwise does).
    override var mouseDownCanMoveWindow: Bool { false }


    /// J: both overlays on, or both off if they already are.
    func toggleBothClippingOverlays() {
        let on = !(showsShadowClipping && showsHighlightClipping)
        showsShadowClipping = on
        showsHighlightClipping = on
    }

    // MARK: - Display

    private func updateInfo() {
        let texts = [shootingInfo.isoText, shootingInfo.focalLengthText, shootingInfo.apertureText, shootingInfo.exposureTimeText]
        for (label, text) in zip(infoLabels, texts) { label.stringValue = text ?? "" }
        let shown = effectiveSettings
        if let zone = drag?.zone ?? hoveredZone {
            zoneLabel.stringValue = "\(zone.title)   \(zone.displayValue(in: adjustments()))"
            zoneLabel.isHidden = false
            colorValuesLabel.isHidden = true
            infoRow.isHidden = true
        } else if let pointerColor, settings != nil {
            colorValuesLabel.stringValue = pointerColor.text(shown.colorValues, percentages: shown.showsValuesAsPercentages)
            colorValuesLabel.isHidden = false
            zoneLabel.isHidden = true
            infoRow.isHidden = true
        } else {
            zoneLabel.isHidden = true
            colorValuesLabel.isHidden = true
            infoRow.isHidden = false
        }
    }

    /// The settings in force: the Library's histogram shows only itself and its info.
    private var effectiveSettings: HistogramSettings {
        settings ?? {
            var library = HistogramSettings()
            library.showsVectorscope = false
            return library
        }()
    }

    private func applySettings() {
        let shown = effectiveSettings
        plotArea.isHidden = !shown.showsHistogram
        infoArea.isHidden = !shown.showsInfo
        vectorscopeView.isHidden = !shown.showsVectorscope
        statusLabel.isHidden = statusLabel.stringValue.isEmpty
        // Develop's panel takes Lightroom's proportions; the Library's histogram stays compact.
        fixedPlotHeight.isActive = settings == nil
        proportionalPlotHeight.isActive = settings != nil
        stackShownAreas()
        vectorscopeView.colorSpace = shown.vectorscopeColorSpace
        let indicators = showsClippingIndicators && shown.showsClippingIndicators
        shadowButton.isHidden = !indicators
        highlightButton.isHidden = !indicators
        if !shown.showsClippingOnIndicatorHover || !indicators, previewedClipping != (false, false) {
            previewedClipping = (false, false)
            clippingDisplayChanged()
        }
        updateInfo()
    }

    /// Stacks the shown areas top to bottom; hidden ones take no space.
    private func stackShownAreas() {
        NSLayoutConstraint.deactivate(stackConstraints)
        stackConstraints = []
        var above: NSLayoutYAxisAnchor = topAnchor
        var gap: CGFloat = 0
        for (view, after) in [(plotArea, 4), (infoArea, 6), (vectorscopeView, 0)] as [(NSView, CGFloat)] {
            if view.isHidden {
                // Out of the way: pinned to the top, under whatever is shown.
                stackConstraints.append(view.topAnchor.constraint(equalTo: topAnchor))
                continue
            }
            stackConstraints.append(view.topAnchor.constraint(equalTo: above, constant: gap))
            above = view.bottomAnchor
            gap = after
        }
        stackConstraints.append(above.constraint(equalTo: bottomAnchor))
        // The status line under the info collapses when there's nothing to say.
        stackConstraints.append(statusLabel.heightAnchor.constraint(equalToConstant: statusLabel.isHidden ? 0 : 16))
        NSLayoutConstraint.activate(stackConstraints)
    }

    private func changeSettings(to newValue: HistogramSettings) {
        guard newValue != settings else { return }
        settings = newValue
        onSettingsChange(newValue)
    }

    // MARK: - Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        settings == nil ? nil : makeSettingsMenu()
    }

    /// The right-click menu: Lightroom Classic's, item for item.
    func makeSettingsMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Histogram"))
        let shown = effectiveSettings
        func add(_ title: String, _ action: Selector, on: Bool = false, enabled: Bool = true, object: Any? = nil) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            item.representedObject = object
            menu.addItem(item)
        }
        func toggle(_ title: String, _ keyPath: WritableKeyPath<HistogramSettings, Bool>, enabled: Bool = true) {
            add(title, #selector(toggleSetting(_:)), on: shown[keyPath: keyPath], enabled: enabled, object: keyPath)
        }
        add(String(localized: "Reset All"), #selector(resetSettings(_:)))
        menu.addItem(.separator())
        let clipping = NSMenuItem(title: String(localized: "Show Clipping"), action: #selector(toggleClippingOverlays(_:)), keyEquivalent: "j")
        clipping.keyEquivalentModifierMask = []
        clipping.target = self
        clipping.state = showsShadowClipping && showsHighlightClipping ? .on : .off
        menu.addItem(clipping)
        menu.addItem(.separator())
        toggle(String(localized: "Show Clipping Indicators"), \.showsClippingIndicators)
        toggle(String(localized: "Show Clipping When Mouse is Over Indicator"), \.showsClippingOnIndicatorHover, enabled: shown.showsClippingIndicators)
        menu.addItem(.separator())
        toggle(String(localized: "Show Info"), \.showsInfo)
        menu.addItem(.separator())
        add(String(localized: "Show RGB Color Values"), #selector(chooseColorValues(_:)), on: shown.colorValues == .rgb, object: HistogramSettings.ColorValues.rgb.rawValue)
        add(String(localized: "Show Lab Color Values"), #selector(chooseColorValues(_:)), on: shown.colorValues == .lab, object: HistogramSettings.ColorValues.lab.rawValue)
        menu.addItem(.separator())
        toggle(String(localized: "Show Values as Percentages"), \.showsValuesAsPercentages, enabled: shown.colorValues == .rgb)
        menu.addItem(.separator())
        // One of the two plots always stays, so there's something to right-click.
        toggle(String(localized: "Show Histogram"), \.showsHistogram, enabled: !shown.showsHistogram || shown.showsVectorscope)
        toggle(String(localized: "Show Vectorscope"), \.showsVectorscope, enabled: !shown.showsVectorscope || shown.showsHistogram)
        return menu
    }

    @objc private func toggleSetting(_ sender: NSMenuItem) {
        guard var settings, let keyPath = sender.representedObject as? WritableKeyPath<HistogramSettings, Bool> else { return }
        settings[keyPath: keyPath].toggle()
        changeSettings(to: settings)
    }

    @objc private func chooseColorValues(_ sender: NSMenuItem) {
        guard var settings, let raw = sender.representedObject as? String,
              let values = HistogramSettings.ColorValues(rawValue: raw) else { return }
        settings.colorValues = values
        changeSettings(to: settings)
    }

    @objc private func resetSettings(_ sender: Any?) {
        showsShadowClipping = false
        showsHighlightClipping = false
        changeSettings(to: HistogramSettings())
    }

    @objc private func toggleClippingOverlays(_ sender: Any?) {
        toggleBothClippingOverlays()
    }

    private func updateClipIndicators() {
        shadowButton.clipped = histogram?.clippedChannels(atBlack: true) ?? []
        highlightButton.clipped = histogram?.clippedChannels(atBlack: false, headroom: displayHeadroom) ?? []
        setAccessibilityLabel(histogram?.isHDR == true ? String(localized: "HDR histogram") : String(localized: "Histogram"))
    }

    @objc private func toggleClipping(_ sender: ClippingButton) {
        if sender.isShadows { showsShadowClipping.toggle() } else { showsHighlightClipping.toggle() }
    }

    private func previewClipping(_ button: ClippingButton, _ hovering: Bool) {
        guard !hovering || effectiveSettings.showsClippingOnIndicatorHover else { return }
        if button.isShadows { previewedClipping.shadows = hovering } else { previewedClipping.highlights = hovering }
        clippingDisplayChanged()
    }

    private func clippingDisplayChanged() {
        shadowButton.isOn = showsShadowClipping
        highlightButton.isOn = showsHighlightClipping
        onClippingDisplayChange(showsShadowClipping || previewedClipping.shadows,
                                showsHighlightClipping || previewedClipping.highlights)
    }

    // MARK: - Dragging

    private func zone(at event: NSEvent) -> HistogramZone? {
        let point = plot.convert(event.locationInWindow, from: nil)
        guard isEditingEnabled, !plotArea.isHidden, plot.bounds.contains(point), plot.bounds.width > 0 else { return nil }
        return HistogramZone.at(fraction: Double(point.x / plot.bounds.width), isHDR: histogram?.isHDR == true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        guard drag == nil else { return }
        hoveredZone = zone(at: event)
    }

    override func mouseExited(with event: NSEvent) {
        if drag == nil { hoveredZone = nil }
    }

    override func cursorUpdate(with event: NSEvent) {
        if zone(at: event) != nil { NSCursor.resizeLeftRight.set() } else { super.cursorUpdate(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        guard let zone = zone(at: event) else { return }
        drag = (zone, convert(event.locationInWindow, from: nil).x, adjustments(), false)
        hoveredZone = zone
        if event.modifierFlags.contains(.option) { clippingZone = zone }
        NSCursor.resizeLeftRight.set()
    }

    /// How far an Option-click may move before it's a drag, so looking at the clipping doesn't adjust the zone.
    private static let optionClickSlop: CGFloat = 3

    override func mouseDragged(with event: NSEvent) {
        guard var drag, plot.bounds.width > 0 else { return }
        let moved = convert(event.locationInWindow, from: nil).x - drag.startX
        if clippingZone != nil, !drag.moved, abs(moved) <= Self.optionClickSlop { return }
        let distance = moved / plot.bounds.width
        drag.moved = true
        self.drag = drag
        onChange(drag.zone.applying(Double(distance), to: drag.start), false, drag.zone.actionName)
        updateInfo()
    }

    override func mouseUp(with event: NSEvent) {
        clippingZone = nil
        guard let drag else { return }
        self.drag = nil
        if drag.moved, plot.bounds.width > 0 {
            let distance = (convert(event.locationInWindow, from: nil).x - drag.startX) / plot.bounds.width
            onChange(drag.zone.applying(Double(distance), to: drag.start), true, drag.zone.actionName)
        }
        hoveredZone = zone(at: event)
        updateInfo()
    }

    /// Lets the plot read the histogram it draws.
    fileprivate var plotHistogram: Histogram? { histogram }
}

/// Draws the channels: where all three overlap in gray, two in their mix (yellow, cyan, magenta),
/// one in its own color.
private final class HistogramPlotView: NSView {
    weak var source: HistogramView?
    var highlightedZone: HistogramZone? {
        didSet { if highlightedZone != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
        bounds.fill()

        if let zone = highlightedZone {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            let range = zone.range(isHDR: source?.plotHistogram?.isHDR == true)
            NSRect(x: bounds.width * range.lowerBound, y: 0,
                   width: bounds.width * (range.upperBound - range.lowerBound), height: bounds.height).fill()
        }

        guard let histogram = source?.plotHistogram, let context = NSGraphicsContext.current?.cgContext else { return }
        defer { if let stops = histogram.hdrStops { HDRScale.draw(in: bounds, range: stops, headroom: source?.displayHeadroom ?? 0, labels: true) } }
        let heights = Histogram.normalizedHeights(histogram.channels)
        let scale = window?.backingScaleFactor ?? 2
        let columns = max(1, Int(bounds.width * scale))
        let columnWidth = bounds.width / CGFloat(columns)
        let maxHeight = bounds.height * 0.94

        // Colors for which channels cover a point: index bits are red 1, green 2, blue 4.
        let alpha: CGFloat = dark ? 0.9 : 0.85
        let colors: [CGColor] = [
            NSColor.clear, NSColor(red: 0.84, green: 0.24, blue: 0.24, alpha: alpha),
            NSColor(red: 0.22, green: 0.70, blue: 0.30, alpha: alpha), NSColor(red: 0.82, green: 0.74, blue: 0.22, alpha: alpha),
            NSColor(red: 0.24, green: 0.40, blue: 0.86, alpha: alpha), NSColor(red: 0.70, green: 0.30, blue: 0.78, alpha: alpha),
            NSColor(red: 0.22, green: 0.68, blue: 0.76, alpha: alpha),
            dark ? NSColor(white: 0.78, alpha: 1) : NSColor(white: 0.45, alpha: 1),
        ].map(\.cgColor)

        for column in 0..<columns {
            let position = (Double(column) + 0.5) / Double(columns) * Double(Histogram.binCount - 1)
            let lower = Int(position), upper = min(lower + 1, Histogram.binCount - 1), t = position - Double(lower)
            let channelHeights = (0..<3).map { channel in
                CGFloat(heights[channel][lower] * (1 - t) + heights[channel][upper] * t) * maxHeight
            }
            // Fill from the bottom up: the band below the lowest channel is covered by all three, etc.
            let ordered = channelHeights.enumerated().sorted { $0.element < $1.element }
            var covered = 7, bottom: CGFloat = 0
            for (channel, height) in ordered {
                if height > bottom {
                    context.setFillColor(colors[covered])
                    context.fill(CGRect(x: CGFloat(column) * columnWidth, y: bottom, width: columnWidth, height: height - bottom))
                    bottom = height
                }
                covered &= ~(1 << channel)
            }
        }
    }
}

/// A clipping indicator: a triangle that lights up in the clipped channels' color (white when all
/// three are clipped). Click to show the clipping on the photo; hover to preview it.
private final class ClippingButton: NSButton {
    let isShadows: Bool
    var onHover: (Bool) -> Void = { _ in }

    var clipped: Histogram.ClippedChannels = [] {
        didSet { if clipped != oldValue { updateAppearance() } }
    }

    var isOn = false {
        didSet { if isOn != oldValue { updateAppearance() } }
    }

    init(isShadows: Bool) {
        self.isShadows = isShadows
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        let title = isShadows ? String(localized: "Shadow clipping") : String(localized: "Highlight clipping")
        setAccessibilityLabel(title)
        setAccessibilityIdentifier(isShadows ? "clipShadows" : "clipHighlights")
        toolTip = String(localized: "\(title): click to show it on the photo (J shows both)")
        widthAnchor.constraint(equalToConstant: 16).isActive = true
        heightAnchor.constraint(equalToConstant: 16).isActive = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func updateAppearance() {
        let color: NSColor = switch clipped {
        case []: .tertiaryLabelColor
        case [.red, .green, .blue]: .white
        default: NSColor(
            red: clipped.contains(.red) ? 0.95 : 0.2,
            green: clipped.contains(.green) ? 0.85 : 0.2,
            blue: clipped.contains(.blue) ? 0.95 : 0.2, alpha: 1
        )
        }
        contentTintColor = color
        layer?.borderColor = (isOn ? NSColor.white : NSColor.black.withAlphaComponent(0.35)).cgColor
        layer?.backgroundColor = NSColor.black.withAlphaComponent(isOn ? 0.55 : 0.3).cgColor
        setAccessibilityValue([
            isOn ? String(localized: "shown") : String(localized: "hidden"),
            clipped.isEmpty ? String(localized: "no clipping") : String(localized: "clipped"),
        ].joined(separator: ", "))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}
