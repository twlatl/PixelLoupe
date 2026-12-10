import AppKit

/// Toolbar under the grid: the view buttons, import progress, sort order and thumbnail size. (The
/// photo count is in the filmstrip's info line.)
final class BottomBarViewController: NSViewController {
    private let state: LibraryState

    private lazy var viewModes = ViewModeControl(state: state)
    private let progressIndicator = NSProgressIndicator()
    private let progressLabel = NSTextField(labelWithString: "")
    private let cancelExportButton = NSButton()
    private let sortPopUp = NSPopUpButton()
    private let directionButton = NSButton()
    private let sizeSlider = MonochromeSlider()

    init(state: LibraryState) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        progressIndicator.style = .bar
        progressIndicator.isIndeterminate = false
        progressIndicator.controlSize = .small
        progressIndicator.widthAnchor.constraint(equalToConstant: 140).isActive = true
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)

        cancelExportButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel Export")
        cancelExportButton.isBordered = false
        cancelExportButton.imagePosition = .imageOnly
        cancelExportButton.contentTintColor = .secondaryLabelColor
        cancelExportButton.action = #selector(PixelLoupeActions.cancelExport(_:))
        cancelExportButton.toolTip = String(localized: "Cancel Export")
        cancelExportButton.setAccessibilityIdentifier("cancelExportButton")

        let sortLabel = NSTextField(labelWithString: String(localized: "Sort:"))
        sortLabel.textColor = .secondaryLabelColor
        sortPopUp.controlSize = .small
        sortPopUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for key in PhotoSortKey.allCases {
            sortPopUp.addItem(withTitle: key.title)
            sortPopUp.lastItem?.representedObject = key.rawValue
        }
        sortPopUp.target = self
        sortPopUp.action = #selector(sortChanged(_:))
        sortPopUp.setAccessibilityIdentifier("sortPopUp")

        directionButton.bezelStyle = .toolbar
        directionButton.isBordered = false
        directionButton.imagePosition = .imageOnly
        directionButton.target = self
        directionButton.action = #selector(toggleDirection(_:))
        directionButton.setAccessibilityIdentifier("sortDirectionButton")

        sizeSlider.minValue = LibraryState.thumbnailSizeRange.lowerBound
        sizeSlider.maxValue = LibraryState.thumbnailSizeRange.upperBound
        sizeSlider.controlSize = .small
        sizeSlider.numberOfTickMarks = 0
        sizeSlider.isContinuous = true
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged(_:))
        sizeSlider.toolTip = String(localized: "Thumbnail size")
        sizeSlider.setAccessibilityIdentifier("thumbnailSizeSlider")
        sizeSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true

        let small = symbol("photo", size: 9)
        let large = symbol("photo", size: 15)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [
            viewModes, progressIndicator, progressLabel, cancelExportButton, spacer,
            sortLabel, sortPopUp, directionButton, small, sizeSlider, large,
        ])
        stack.spacing = 8
        stack.setCustomSpacing(16, after: viewModes)
        stack.setCustomSpacing(2, after: sortPopUp)
        stack.setCustomSpacing(16, after: directionButton)
        stack.setCustomSpacing(4, after: small)
        stack.setCustomSpacing(4, after: sizeSlider)
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        view = stack
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        update()
        state.addObserver(self) { [weak self] _ in self?.update() }
    }

    private func symbol(_ name: String, size: CGFloat) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        let view = NSImageView(image: image ?? NSImage())
        view.contentTintColor = .secondaryLabelColor
        return view
    }

    private func update() {
        let filter = state.filter

        let exporting = state.exportStatus
        let publishing = state.publishStatus
        let merging = state.mergeStatus
        let editingIn = state.editInStatus
        let importing = state.importStatus
        let smartPreviews = state.smartPreviewStatus
        let standardPreviews = state.standardPreviewStatus
        let duplicates = state.duplicateStatus
        if let status = exporting ?? publishing ?? merging ?? editingIn ?? importing ?? smartPreviews ?? standardPreviews
            ?? duplicates ?? state.thumbnailStatus {
            progressIndicator.isHidden = false
            progressLabel.isHidden = false
            progressIndicator.maxValue = Double(max(status.total, 1))
            progressIndicator.doubleValue = Double(status.completed)
            progressLabel.stringValue = if exporting != nil {
                String(localized: "Exporting \(status.completed.formatted()) of \(status.total.formatted())")
            } else if publishing != nil {
                String(localized: "Publishing to \(state.publishingServiceName): \(status.completed.formatted()) of \(status.total.formatted())")
            } else if merging != nil {
                state.mergeKind.progressTitle
            } else if editingIn != nil {
                String(localized: "Preparing \(status.total) photos for \(state.editInApplicationName)")
            } else if importing != nil {
                String(localized: "Importing \(status.completed.formatted()) of \(status.total.formatted())")
            } else if smartPreviews != nil {
                String(localized: "Building Smart Previews \(status.completed.formatted()) of \(status.total.formatted())")
            } else if standardPreviews != nil {
                String(localized: "Building Previews \(status.completed.formatted()) of \(status.total.formatted())")
            } else if duplicates != nil {
                String(localized: "Checking for Duplicates \(status.completed.formatted()) of \(status.total.formatted())")
            } else {
                String(localized: "Drawing Thumbnails \(status.completed.formatted()) of \(status.total.formatted())")
            }
        } else if let message = state.mergeMessage {
            progressIndicator.isHidden = true
            progressLabel.isHidden = false
            progressLabel.stringValue = message
        } else {
            progressIndicator.isHidden = true
            progressLabel.isHidden = true
        }
        cancelExportButton.isHidden = exporting == nil && publishing == nil && merging == nil
        let cancelTitle = if exporting != nil { String(localized: "Cancel Export") } else if publishing != nil { String(localized: "Cancel Publish") } else { state.mergeKind.cancelTitle }
        cancelExportButton.action = if exporting != nil {
            #selector(PixelLoupeActions.cancelExport(_:))
        } else if publishing != nil {
            #selector(PixelLoupeActions.cancelPublish(_:))
        } else {
            #selector(PixelLoupeActions.cancelPhotoMerge(_:))
        }
        cancelExportButton.toolTip = cancelTitle
        cancelExportButton.image?.accessibilityDescription = cancelTitle

        sortPopUp.selectItem(at: PhotoSortKey.allCases.firstIndex(of: filter.sortKey) ?? 0)
        directionButton.image = NSImage(
            systemSymbolName: filter.ascending ? "arrow.up" : "arrow.down",
            accessibilityDescription: filter.ascending ? String(localized: "Ascending") : String(localized: "Descending")
        )
        directionButton.toolTip = filter.ascending ? String(localized: "Ascending — click for descending") : String(localized: "Descending — click for ascending")
        updateSizeSlider()
    }

    @objc private func sortChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let key = PhotoSortKey(rawValue: raw) else { return }
        state.filter.sortKey = key
    }

    @objc private func toggleDirection(_ sender: Any?) {
        state.filter.ascending.toggle()
    }

    /// Once the grid has laid out, the slider steps through its stops, one evenly spaced tick per column count
    /// (RAW-337); its value is the stop's index. Until then it sets the size directly.
    private func updateSizeSlider() {
        let stops = state.thumbnailSizeStops
        if stops.isEmpty {
            sizeSlider.numberOfTickMarks = 0
            sizeSlider.allowsTickMarkValuesOnly = false
            sizeSlider.minValue = LibraryState.thumbnailSizeRange.lowerBound
            sizeSlider.maxValue = LibraryState.thumbnailSizeRange.upperBound
            sizeSlider.isEnabled = true
            if sizeSlider.doubleValue != state.thumbnailSize { sizeSlider.doubleValue = state.thumbnailSize }
            return
        }
        // A grid too narrow for two columns has nothing to step through.
        sizeSlider.isEnabled = stops.count > 1
        sizeSlider.minValue = 0
        sizeSlider.maxValue = Double(max(stops.count - 1, 1))
        sizeSlider.numberOfTickMarks = stops.count > 1 ? stops.count : 0
        sizeSlider.allowsTickMarkValuesOnly = true
        sizeSlider.altIncrementValue = 1
        let index = Double(shownStopIndex ?? 0)
        if sizeSlider.doubleValue != index { sizeSlider.doubleValue = index }
    }

    /// The index of the stop showing the grid's columns at the current size.
    private var shownStopIndex: Int? {
        GridSizing.stop(for: state.thumbnailSize, in: state.thumbnailSizeStops).flatMap { state.thumbnailSizeStops.firstIndex(of: $0) }
    }

    @objc private func sizeChanged(_ sender: NSSlider) {
        let stops = state.thumbnailSizeStops
        guard !stops.isEmpty else {
            state.thumbnailSize = sender.doubleValue
            return
        }
        let index = Int(sender.doubleValue.rounded()).clamped(to: 0...(stops.count - 1))
        // Leave a size between stops alone while its stop is the one still chosen.
        guard index != shownStopIndex else { return }
        state.thumbnailSize = stops[index]
    }
}
