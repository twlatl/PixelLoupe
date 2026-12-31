import AppKit
import CoreData
import CoreImage
import MetalKit
import UniformTypeIdentifiers

/// The Develop module: a Metal preview of the selected photo rendered through Apple's RAW engine,
/// with the Adjust panel on the right. Edits are non-destructive and saved per photo.
final class DevelopViewController: NSViewController, MTKViewDelegate {
    private let store: CatalogStore
    private let state: LibraryState

    private let device = MTLCreateSystemDefaultDevice()
    private lazy var commandQueue = device?.makeCommandQueue()
    /// On ``commandQueue``, so a frame can wait for Core Image's own command buffers to be scheduled (see `draw(in:)`).
    private lazy var ciContext: CIContext? = commandQueue.map {
        CIContext(mtlCommandQueue: $0, options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!])
    }
    private let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    /// The canvas's while it shows a photo edited in HDR: 1 is SDR white, and highlights go above it.
    private let hdrColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    private var metalView: MTKView!
    private lazy var previewContainer = DevelopMatteView(store: store)
    private lazy var referencePane = ReferencePaneView(store: store)
    private let activeLabel = NSTextField(labelWithString: String(localized: "Active"))
    /// The canvas's top and leading edges, which move to make room for Reference View.
    private var canvasTop: NSLayoutConstraint!
    private var canvasLeading: NSLayoutConstraint!
    private var referenceConstraints: [NSLayoutConstraint] = []
    private let panel = AdjustmentsPanelViewController()
    private let infoLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    /// Shown with the message when the photo's file can't be found.
    private let locateButton = NSButton(title: String(localized: "Locate…"), target: nil, action: #selector(PixelLoupeActions.locateMissingPhoto(_:)))
    private let spinner = NSProgressIndicator()

    private var source: DevelopSource?
    /// A second decoder for the loupe, so its full-resolution renders don't disturb the preview's
    /// reduced-scale RAW decode (and vice versa).
    private var loupeSource: DevelopSource?
    private let loupeSettings = LoupeSettings()
    private lazy var loupeOverlay = LoupeOverlayView(settings: loupeSettings)
    private var geometry: PreviewGeometry?
    /// The Before/After views' labels and Split Screen's line.
    let beforeAfterOverlay = BeforeAfterOverlayView()
    /// Click-to-zoom and panning over the preview (not while a tool's overlay takes the clicks).
    private let zoomClickView = ZoomClickView()
    /// The zoomed view as last drawn (drawable pixels), for panning.
    private var zoomedDraw: (viewport: CompareViewport, imageSize: CGSize, pane: CGRect, backingScale: CGFloat)?
    /// Where the photo was last drawn, zoomed or not (drawable pixels), for a ⌘⇧ zoom drag to start from.
    private var lastPlacement: (imageSize: CGSize, rect: CGRect, pane: CGRect, backingScale: CGFloat)?
    /// A ⌘⇧ zoom drag under way: the zoom it began at, and the photo point (unit) under where it began (drawable pixels).
    private var scrubStart: (scale: Double, photoPoint: CGPoint, anchor: CGPoint)?
    /// Zooming in or out animates the preview between the two sizes (drawable pixels), as the Library does.
    private var zoomAnimation: (from: CGRect, start: CFTimeInterval)?
    /// Where the photo was last drawn (drawable pixels), where an animation starts.
    private var lastDrawnRect: CGRect?
    /// A zoom change (not a pan) waiting for the next draw to animate it.
    private var pendingZoomAnimation = false
    private var lastZoom = PhotoZoom()
    /// How many zoom animations have started (for tests: one lasts only `zoomAnimationDuration`, so a
    /// test on a busy machine can miss it while it runs, but not that it started).
    private(set) var zoomAnimationsStarted = 0
    /// Whether the photo has been drawn (for tests: a zoom only animates from a photo already on screen).
    var hasDrawnPhoto: Bool { lastDrawnRect != nil }
    /// The preview's layer (for tests: how a frame drawn for another size is shown).
    var canvasLayer: CALayer? { metalView.layer }
    /// The scale the photo was last rendered at (for tests).
    var renderedScale: CGFloat? { lastPreviewScale }
    private let cropPanel = CropPanelViewController()
    private let cropOverlay = CropOverlayView()
    /// The crop when the crop tool was opened for the current photo, restored by Esc.
    private var cropSessionStart: PhotoAdjustments.Crop?
    private let adjustToolButton = NSButton()
    private let lightingToolButton = NSButton()
    private let lightingPanel = LightingPanelViewController()
    /// Lightroom presets (RAW-13), in a section at the top of the Adjust panel (RAW-260).
    private let presetsPanel = PresetsPanelViewController(embedded: true)
    private let cropToolButton = NSButton()
    private let maskToolButton = NSButton()
    private let removeToolButton = NSButton()
    private let retouchToolButton = NSButton()
    private let historyToolButton = NSButton()
    private let historyPanel = HistoryPanelViewController()
    /// The history step the photo was last taken back to; the next edit continues from it.
    private var historyCursor: UUID?
    private let retouchPanel = RetouchPanelViewController()
    private let retouchOverlay = RetouchOverlayView()
    private let removePanel = RemovePanelViewController()
    private let removeOverlay = RemoveOverlayView()
    /// Show Focus Points (RAW-308).
    private let focusOverlay = FocusPointsOverlayView()
    private var focusTask: Task<Void, Never>?
    /// The spot selected in Remove.
    private var removeSelectedID: UUID?
    /// Finding the object a stroke went round (Detect Objects).
    private var detectionTask: Task<Void, Never>?
    private var fillObserver: NSObjectProtocol?
    /// The preview as last drawn in the Masking or Spot Removal tool, for finding an eye to click.
    /// The scale the preview was last rendered at in Masking or Spot Removal, for finding red eyes on the
    /// whole frame at the size shown.
    private var lastFrameScale: CGFloat?
    private let maskPanel = MaskPanelViewController()
    private let maskOverlay = MaskOverlayView()
    /// Whether the selected mask is painted red over the preview (O).
    private var showsMaskOverlay = false
    /// Show Luminance Map / Show Depth Map: the preview shows the selected range mask's map, under its overlay.
    private var showsMaskMap = false
    /// Lens Corrections, in a section at the bottom of the Adjust panel (RAW-260).
    private let lensPanel = LensPanelViewController(embedded: true)
    /// The AI panel, in a section after Lens Corrections (RAW-340).
    private let aiPanel = DevelopAIPanelViewController()
    /// The AI section in the Adjust panel, so the toolbar's sparkle can open it.
    private var aiSection: AdjustmentSectionView?
    /// What's known about the displayed photo's lens: its built-in profile, the LensFun profile that
    /// matches it, and the profiles that fit its camera.
    private var lensContext: LensContext?
    private var lensContextTask: Task<Void, Never>?
    private let fringePicker = FringePickerView()
    /// While Option-dragging the Masking slider, the preview shows the sharpening mask.
    private var showsSharpenMask = false
    let whiteBalancePicker = WhiteBalancePickerView()
    /// Covers the preview while a Color Grading well's eyedropper is on.
    private let gradingPicker = FringePickerView(
        label: String(localized: "Pick a color on the photo for Color Grading"), identifier: "colorGradingPicker", cursor: .eyedropper
    )
    /// The wheel that eyedropper picks for, and whether it's the selected mask's.
    private var gradingPick: (tab: ColorGradingTab, isMask: Bool)?
    /// The preview as last drawn, for the defringe eyedropper: the image and where it's shown (points).
    private var lastPreview: (image: CIImage, rect: CGRect)?
    /// The scale `lastPreview` was rendered at.
    private var lastPreviewScale: CGFloat?
    /// Keeps the render scale while the canvas changes size, so each frame is only re-fitted.
    private var scaleHold = PreviewScaleHold()
    /// Ends `scaleHold`'s resize once the size has stopped changing.
    private var resizeSettle: DispatchWorkItem?
    private let histogramView = HistogramView()
    /// The header that opens and closes ``histogramView``, like the Adjust panel's sections.
    private let histogramSection = AdjustmentSectionView(
        title: String(localized: "Histogram / Vectorscope"), symbolName: "chart.bar.xaxis", hasToggle: false, expandedByDefault: true,
        contentInsets: NSEdgeInsets(), isCompact: true
    )
    /// The clipping overlays drawn on the preview (switched on, or previewed by hovering).
    private var clippingDisplay: (shadows: Bool, highlights: Bool) = (false, false)
    /// The histogram zone being Option-clicked, which shows only what's clipped.
    private var clippingZone: HistogramZone?
    /// What the histogram was last computed for, so redraws that change nothing (such as the
    /// loupe moving) don't recompute it.
    private var histogramKey: HistogramKey?
    private var histogramTask: Task<Void, Never>?
    /// A newer image to compute once the current computation finishes (drags only ever wait for one).
    private var pendingHistogram: (key: HistogramKey, input: HistogramCalculator.Input)?
    /// The edited photo the histogram was last asked for, read for the color under the pointer.
    private var histogramInput: HistogramCalculator.Input?
    /// Where the pointer is over the photo (0…1 across and up it), while the color under it is shown.
    private var pointerFraction: CGPoint?
    private var pointerColorTask: Task<Void, Never>?
    /// The pointer moved during a read: read again once it finishes.
    private var pointerColorPending = false
    private var pointerTrackingArea: NSTrackingArea?
    /// The photo's grid thumbnail, shown while the full decode loads so switching to Develop never
    /// flashes an empty preview.
    private var placeholder: CIImage?
    private var keyMonitor: Any?
    private var adjustments = PhotoAdjustments() {
        // However the settings change (an edit, undo, another photo, a preset), the Rim Light panel shows them.
        didSet {
            if adjustments.portraitLighting != oldValue.portraitLighting { lightingPanel.portraitLighting.display(adjustments.portraitLighting) }
            if adjustments.rimLight != oldValue.rimLight { lightingPanel.rimLight.display(adjustments.rimLight) }
            if adjustments.hdr.isEnabled != oldValue.hdr.isEnabled {
                maskPanel.photoIsHDR = adjustments.hdr.isEnabled
                presetsPanel.photo?.isHDR = adjustments.hdr.isEnabled
            }
        }
    }
    private var displayedPhotoID: NSManagedObjectID?
    private var loadTask: Task<Void, Never>?
    /// The original of the Super Resolution result shown, for View ▸ Before/After ▸ Original/Super Resolution.
    private var comparison: (source: DevelopSource, adjustments: PhotoAdjustments)?
    private var comparisonTask: Task<Void, Never>?
    private var superResolutionObserver: NSObjectProtocol?
    /// Where its line is, as a fraction of the photo's visible width.
    private var comparisonDivider: CGFloat = 0.5
    /// Where Compare HDR and SDR's line is, likewise.
    private var renditionDivider: CGFloat = 0.5

    init(store: CatalogStore, state: LibraryState) {
        self.store = store
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let container = NSView()

        metalView = MTKView(frame: .zero, device: device)
        metalView.delegate = self
        metalView.framebufferOnly = false
        metalView.colorPixelFormat = .bgra8Unorm
        metalView.colorspace = colorSpace
        metalView.enableSetNeedsDisplay = true
        metalView.isPaused = true
        // Present in step with Core Animation so the lens moves in the same frame as the loupe
        // graphic drawn over it.
        metalView.presentsWithTransaction = true
        metalView.layer?.isOpaque = false
        // A frame drawn for the old size stays as drawn, centred over the matte behind, until the next
        // one: not stretched to the new shape, or shrunk into it (RAW-254). The photo is centred in each
        // frame, so where its size doesn't change (a portrait photo as the panels slide), this is what
        // the next frame shows.
        metalView.layerContentsPlacement = .center
        metalView.layer?.contentsGravity = .center
        metalView.setAccessibilityElement(true)
        metalView.setAccessibilityRole(.image)
        metalView.setAccessibilityIdentifier("developImageView")

        infoLabel.textColor = .secondaryLabelColor
        infoLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.setAccessibilityIdentifier("developInfo")
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        locateButton.isHidden = true
        locateButton.setAccessibilityIdentifier("developLocateButton")
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false

        addChild(panel)
        addChild(cropPanel)
        addChild(lensPanel)
        addChild(aiPanel)
        addChild(lightingPanel)
        // The panel isn't part of this view: it lives in the window's right column, shared with the
        // Library's inspector (see ``MainSplitViewController``).
        sidebarView = makeSidebar()
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(previewContainer)
        cropOverlay.isHidden = true
        fringePicker.isHidden = true
        whiteBalancePicker.isHidden = true
        gradingPicker.isHidden = true
        maskOverlay.isHidden = true
        retouchOverlay.isHidden = true
        removeOverlay.isHidden = true
        for view in [metalView!, zoomClickView, beforeAfterOverlay, loupeOverlay, cropOverlay, focusOverlay, maskOverlay, retouchOverlay, removeOverlay, fringePicker, whiteBalancePicker, gradingPicker, infoLabel, messageLabel, locateButton, spinner] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            previewContainer.addSubview(view)
        }
        beforeAfterOverlay.onDrag = { [weak self] fraction in
            guard let self else { return }
            if case .renditions? = beforeAfterOverlay.arrangement {
                renditionDivider = fraction.clamped(to: 0...1)
            } else {
                comparisonDivider = fraction.clamped(to: 0...1)
            }
            metalView.needsDisplay = true
        }
        // Right-clicking the photo offers HDR, and Enhance, as in Lightroom; the catalog window handles it.
        let photoMenu = NSMenu()
        photoMenu.addItem(MainMenu.hdrItem())
        photoMenu.addItem(MainMenu.enhanceItem())
        zoomClickView.menu = photoMenu
        // Redraw the preview when the theme or Matte Color changes.
        previewContainer.onMatteChange = { [weak self] in self?.metalView.needsDisplay = true }

        referencePane.isHidden = true
        activeLabel.isHidden = true
        activeLabel.font = .systemFont(ofSize: 13, weight: .medium)
        activeLabel.textColor = .secondaryLabelColor
        for view in [referencePane, activeLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            previewContainer.addSubview(view)
        }
        referencePane.onClose = { [weak self] in self?.state.referenceView = nil }
        previewContainer.onDropPhoto = { [weak self] id, point in self?.dropped(id, at: point) }
        canvasTop = metalView.topAnchor.constraint(equalTo: previewContainer.safeAreaLayoutGuide.topAnchor, constant: 12)
        canvasLeading = metalView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 12)
        referenceConstraints = [
            referencePane.topAnchor.constraint(equalTo: previewContainer.safeAreaLayoutGuide.topAnchor, constant: 12),
            referencePane.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 12),
            referencePane.trailingAnchor.constraint(equalTo: previewContainer.centerXAnchor, constant: -8),
            referencePane.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            metalView.leadingAnchor.constraint(equalTo: previewContainer.centerXAnchor, constant: 8),
            activeLabel.topAnchor.constraint(equalTo: referencePane.topAnchor),
            activeLabel.centerXAnchor.constraint(equalTo: metalView.centerXAnchor),
            metalView.topAnchor.constraint(equalTo: activeLabel.bottomAnchor, constant: 8),
        ]

        NSLayoutConstraint.activate([
            previewContainer.topAnchor.constraint(equalTo: container.topAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            canvasTop,
            canvasLeading,
            metalView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -12),
            metalView.bottomAnchor.constraint(equalTo: infoLabel.topAnchor, constant: -8),
            beforeAfterOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            beforeAfterOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            beforeAfterOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            beforeAfterOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            zoomClickView.topAnchor.constraint(equalTo: metalView.topAnchor),
            zoomClickView.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            zoomClickView.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            zoomClickView.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            cropOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            cropOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            cropOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            cropOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            fringePicker.topAnchor.constraint(equalTo: metalView.topAnchor),
            fringePicker.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            fringePicker.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            fringePicker.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            retouchOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            retouchOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            retouchOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            retouchOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            focusOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            focusOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            focusOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            focusOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            removeOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            removeOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            removeOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            removeOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            maskOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            maskOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            maskOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            maskOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            gradingPicker.topAnchor.constraint(equalTo: metalView.topAnchor),
            gradingPicker.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            gradingPicker.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            gradingPicker.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            whiteBalancePicker.topAnchor.constraint(equalTo: metalView.topAnchor),
            whiteBalancePicker.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            whiteBalancePicker.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            whiteBalancePicker.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            loupeOverlay.topAnchor.constraint(equalTo: metalView.topAnchor),
            loupeOverlay.leadingAnchor.constraint(equalTo: metalView.leadingAnchor),
            loupeOverlay.trailingAnchor.constraint(equalTo: metalView.trailingAnchor),
            loupeOverlay.bottomAnchor.constraint(equalTo: metalView.bottomAnchor),
            infoLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: previewContainer.trailingAnchor, constant: -12),
            infoLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -8),
            messageLabel.centerXAnchor.constraint(equalTo: metalView.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: metalView.centerYAnchor),
            locateButton.centerXAnchor.constraint(equalTo: metalView.centerXAnchor),
            locateButton.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 12),
            spinner.centerXAnchor.constraint(equalTo: metalView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: metalView.centerYAnchor),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        panel.onPreview = { [weak self] adjustments in self?.previewSettings(adjustments) }
        panel.onMuteWheels = { [weak self] wheels in
            self?.mutedWheels = wheels
            self?.metalView.needsDisplay = true
        }
        panel.onChange = { [weak self] adjustments, isFinal, actionName in
            self?.adjustmentsChanged(adjustments, isFinal: isFinal, actionName: actionName)
        }
        panel.autoLight = { [weak self] in
            guard let self, let source, let ciContext else { return nil }
            return AdjustmentPipeline.autoLight(for: source, current: adjustments, context: ciContext)
        }
        panel.onHDRDisplayChange = { [weak self] in self?.metalView.needsDisplay = true }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersDidChange(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        panel.onPickWhiteBalance = { [weak self] on in
            guard let self else { return }
            whiteBalancePicker.isHidden = !(on && state.developTool == .adjust)
        }
        whiteBalancePicker.onPick = { [weak self] point in self?.pickWhiteBalance(at: point) }
        whiteBalancePicker.sample = { [weak self] point in self?.neutralTargetSample(at: point) }
        panel.ungradedPixels = { [weak self] in await self?.ungradedPixels() ?? [] }
        panel.onPickGradingColor = { [weak self] tab in
            if let tab { self?.startGradingColorPicking(tab, isMask: false) } else { self?.endGradingColorPicking() }
        }
        panel.onDropGradingColor = { [weak self] tab, point in self?.dropGradingColor(tab, at: point, isMask: false) }
        gradingPicker.onPick = { [weak self] point in self?.pickGradingColor(at: point) }
        panel.autoWhiteBalance = { [weak self] in self?.autoWhiteBalance() }
        panel.onUprightLevel = { [weak self] in self?.levelWithUpright() }
        panel.onSharpenMaskPreview = { [weak self] on in
            guard let self, showsSharpenMask != on else { return }
            showsSharpenMask = on
            metalView.needsDisplay = true
        }
        panel.isEditingEnabled = false
        configureCrop()
        configureMasks()
        configureRetouch()
        configureRemove()
        configureHistory()
        configureHistogram()
        configurePresets()
        configureLens()
        configureLighting()

        loupeOverlay.geometry = { [weak self] in self?.geometry }
        loupeOverlay.onChange = { [weak self] in self?.metalView.needsDisplay = true }
        loupeOverlay.onHide = { [weak self] in self?.state.isLoupeVisible = false }
        loupeOverlay.isLoupeVisible = state.isLoupeVisible

        state.addObserver(self) { [weak self] change in
            guard let self else { return }
            switch change {
            case .selection where view.window != nil: loadSelectedPhoto()
            case .loupe: loupeOverlay.isLoupeVisible = state.isLoupeVisible && state.developTool != .crop
            case .developTool:
                // Crop, Masking, Remove and Spot Removal show the photo their own way, so they end Before/After.
                if [.crop, .mask, .remove, .retouch].contains(state.developTool) { state.beforeAfter = nil }
                updateTool()
                zoomClickView.zoomDidChange()
                retouchOverlay.zoomDidChange()
            case .beforeAfter:
                metalView.needsDisplay = true
                updateSuperResolutionStatus()
            case .importStatus:
                updateSuperResolutionStatus()
            case .referenceView:
                updateReferenceView()
            case .focusPoints:
                loadFocusPoints()
                metalView.needsDisplay = true
            case .zoom:
                let zoom = state.zoom
                // A dragged zoom follows the pointer, without animating.
                if zoom.freeScale == nil,
                   zoom.isZoomed != lastZoom.isZoomed || zoom.fit != lastZoom.fit || (zoom.isZoomed && zoom.ratio != lastZoom.ratio) {
                    pendingZoomAnimation = true
                }
                lastZoom = zoom
                zoomClickView.zoomDidChange()
                retouchOverlay.zoomDidChange()
                metalView.needsDisplay = true
            default: break
            }
        }
        configureZoom()
        updateReferenceView()
        NotificationCenter.default.addObserver(
            self, selector: #selector(contextObjectsDidChange(_:)),
            name: .NSManagedObjectContextObjectsDidChange, object: store.viewContext
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(photoFileDidChange(_:)),
            name: ExternalEditMonitor.photoFileDidChangeNotification, object: store.externalEdits
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceStatusDidChange(_:)),
            name: SmartPreviewStore.didChangeNotification, object: store.smartPreviews
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceStatusDidChange(_:)),
            name: FileAvailability.didChangeNotification, object: store.availability
        )
    }

    /// The photo's original went missing or came back, or it got or lost a Smart Preview.
    @objc private func sourceStatusDidChange(_ notification: Notification) {
        histogramView.sourceStatus = displayedPhoto.flatMap(store.sourceStatus)
    }

    /// Another app saved the photo being developed (Photo ▸ Edit In): decode it again. The zoom
    /// stays, since it's kept in the window's state.
    @objc private func photoFileDidChange(_ notification: Notification) {
        guard let uuid = notification.userInfo?["id"] as? UUID, displayedPhoto?.id == uuid else { return }
        displayedPhotoID = nil
        loadSelectedPhoto()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        loadSelectedPhoto()
        installKeyMonitor()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        // Leaving Develop closes the crop tool, keeping the crop.
        if state.developTool == .crop { state.developTool = .adjust }
        endFringePicking()
        closeColorWells()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        loupeOverlay.isPlacementKeyDown = false
    }

    /// The right panel (histogram, tools and their controls), shown in the window's right column.
    private(set) var sidebarView: NSView!

    /// Whether ⌘U (Auto Light) can run: the photo must be decoded.
    var canAutoLight: Bool { source != nil }

    func applyAutoLight() {
        panel.applyAutoLight()
    }

    // MARK: - Tools

    /// The header at the top of the sidebar: Adjust (the RAW tools) and Crop & Straighten.
    private func makeSidebar() -> NSView {
        for (button, symbol, title, identifier) in [
            (adjustToolButton, "slider.horizontal.3", String(localized: "Adjust"), "developTool.adjust"),
            (lightingToolButton, "", String(localized: "Lighting"), "developTool.lighting"),
            (cropToolButton, "crop.rotate", String(localized: "Crop & Straighten (R)"), "developTool.crop"),
            (maskToolButton, "circle.dashed.inset.filled", String(localized: "Masking (⇧W)"), "developTool.mask"),
            (removeToolButton, "eraser.fill", String(localized: "Remove (Q)"), "developTool.remove"),
            (retouchToolButton, "bandage", String(localized: "Spot Removal (⇧Q)"), "developTool.retouch"),
            (historyToolButton, "clock.arrow.circlepath", String(localized: "History and Snapshots"), "developTool.history"),
        ] {
            button.image = symbol.isEmpty
                ? Self.lightingIcon(title)
                : NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(.init(pointSize: 28, weight: .regular))
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.target = self
            button.action = #selector(toolButtonClicked(_:))
            button.setAccessibilityLabel(title)
            button.setAccessibilityIdentifier(identifier)
        }
        let header = NSStackView(views: [adjustToolButton, lightingToolButton, cropToolButton, maskToolButton, removeToolButton, retouchToolButton, historyToolButton])
        // Adjust flush left, History flush right, and the same space between each pair of icons.
        header.distribution = .equalSpacing
        header.spacing = 8
        // Exactly as tall as the tallest icon, so the line sits 10pt below the icons and the
        // panels get the rest of the sidebar.
        header.setHuggingPriority(.required, for: .vertical)
        header.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 0, right: 14)
        let headerLine = NSBox()
        headerLine.boxType = .separator

        let sidebar = NSView()
        addChild(presetsPanel)
        // Presets above the Adjust panel's sections and Lens Corrections below them, as Lightroom's Develop panels are.
        panel.addEmbeddedSection(String(localized: "Presets"), symbol: "photo.on.rectangle.angled", content: presetsPanel.view, atTop: true)
        panel.addEmbeddedSection(String(localized: "Lens Corrections"), symbol: "camera", content: lensPanel.view, atTop: false)
        // AI is the last section: after Lens Corrections, the panel it follows in Develop (RAW-340).
        aiPanel.context = { [weak self] in
            guard let self, let source, let id = displayedPhoto?.id else { return nil }
            return AIEditContext(
                settings: adjustments, asShot: source.asShotWhiteBalance, frameSize: source.frameSize(adjustments),
                thumbnail: store.thumbnails.url(for: id)
            )
        }
        aiPanel.onApply = { [weak self] settings, actionName in
            guard let self, let source else { return }
            panel.display(settings, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
            // The settings start from the current ones, so their crop is the one to keep.
            adjustmentsChanged(settings, isFinal: true, actionName: actionName, replacesEverything: true)
        }
        aiSection = panel.addEmbeddedSection(String(localized: "AI"), symbol: "sparkles", content: aiPanel.view, atTop: false)
        aiPanel.section = aiSection
        let content = [panel.view, lightingPanel.view, cropPanel.view, maskPanel.view, removePanel.view, retouchPanel.view, historyPanel.view]
        histogramSection.addControl(histogramView)
        // The vectorscope isn't worked out while it's closed, so opening it redraws.
        histogramSection.onExpansionChange = { [weak self] in self?.metalView.needsDisplay = true }
        for view in [histogramSection, header, activeToolDot, headerLine] + content {
            view.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            histogramSection.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 8),
            histogramSection.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 14),
            histogramSection.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -14),
            header.topAnchor.constraint(equalTo: histogramSection.bottomAnchor, constant: 2),
            header.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            // The active tool's dot under the icons, then the separator below it.
            activeToolDot.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 5),
            activeToolDot.widthAnchor.constraint(equalToConstant: ToolDot.diameter),
            activeToolDot.heightAnchor.constraint(equalToConstant: ToolDot.diameter),
            headerLine.topAnchor.constraint(equalTo: activeToolDot.bottomAnchor, constant: 7),
            headerLine.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            headerLine.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            headerLine.heightAnchor.constraint(equalToConstant: 1),
        ])
        for view in content {
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            ])
            // On a short screen the tool's panel keeps room to work in; the vectorscope gives way first
            // (VectorscopeView.Priority). Below the window's own size, so neither ever grows the window.
            let room = view.heightAnchor.constraint(greaterThanOrEqualToConstant: 240)
            room.priority = VectorscopeView.Priority.panelRoom
            room.isActive = true
        }
        // Only the current tool's panel shows (the rest are stacked in the same place). Without this,
        // the Mask, Spot Removal and History panels drew over Adjust until a tool was chosen.
        let tool = state.developTool
        panel.view.isHidden = tool != .adjust
        lightingPanel.view.isHidden = tool != .lighting
        cropPanel.view.isHidden = tool != .crop
        maskPanel.view.isHidden = tool != .mask
        removePanel.view.isHidden = tool != .remove
        retouchPanel.view.isHidden = tool != .retouch
        historyPanel.view.isHidden = tool != .history
        updateToolButtons()
        Accent.apply(in: sidebar)
        return sidebar
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        state.developTool = sender === lightingToolButton ? .lighting : sender === cropToolButton ? .crop : sender === maskToolButton ? .mask : sender === removeToolButton ? .remove : sender === retouchToolButton ? .retouch : sender === historyToolButton ? .history : .adjust
    }

    private func updateToolButtons() {
        for (button, tool) in [(adjustToolButton, DevelopTool.adjust), (lightingToolButton, .lighting), (cropToolButton, .crop), (maskToolButton, .mask), (removeToolButton, .remove), (retouchToolButton, .retouch), (historyToolButton, .history)] {
            let active = state.developTool == tool
            button.contentTintColor = active ? Accent.color : .systemGray
            button.setAccessibilityValue(active ? String(localized: "active") : String(localized: "inactive"))
            if active, activeToolDot.superview != nil, button.superview != nil {
                activeToolDotCenter?.isActive = false
                activeToolDotCenter = activeToolDot.centerXAnchor.constraint(equalTo: button.centerXAnchor)
                activeToolDotCenter?.isActive = true
            }
        }
    }

    /// The dot under the active tool's icon.
    private let activeToolDot = ToolDot()
    private var activeToolDotCenter: NSLayoutConstraint?

    /// A small accent-colored dot (drawn, so a change to Monochrome Mode redraws it in the new accent).
    final class ToolDot: NSView {
        static let diameter: CGFloat = 5

        override func draw(_ dirtyRect: NSRect) {
            Accent.color.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }

    /// The softbox (Design/RimLight-Softbox.svg), a template so it's tinted like the symbols beside it, at their size.
    private static func lightingIcon(_ title: String) -> NSImage? {
        guard let image = NSImage(named: "RimLight")?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 30, height: 30)
        image.isTemplate = true
        image.accessibilityDescription = title
        return image
    }

    // MARK: - HDR

    var canToggleHDR: Bool { source != nil && panel.isEditingEnabled }
    var isEditingHDR: Bool { adjustments.hdr.isEnabled }

    /// ⇧H, Photo ▸ Edit in HDR and the photo's context menu: the HDR checkbox in Light.
    func toggleHDR() { panel.toggleHDR() }

    /// What the preview shows of a photo edited in HDR: its highlights above SDR white, unless Preview for SDR Display is on.
    private func previewRange(_ adjustments: PhotoAdjustments) -> PhotoDynamicRange {
        adjustments.hdr.isEnabled && !panel.previewsSDR ? .high : .standard
    }

    /// How many stops above SDR white the window's screen shows at its current brightness. Before anything HDR is on
    /// screen it reports none, so then the most it could.
    private var displayHeadroom: Double {
        guard let screen = view.window?.screen else { return 0 }
        let current = screen.maximumExtendedDynamicRangeColorComponentValue
        let brightest = current > 1 ? current : screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        return log2(max(Double(brightest), 1)).clamped(to: 0...HDRTone.ceilingStops)
    }

    /// The display's brightness, and so its headroom, changed (this comes often), or the screens did.
    @objc private func screenParametersDidChange(_ notification: Notification) {
        guard isViewLoaded, adjustments.hdr.isEnabled else { return }
        let headroom = displayHeadroom
        guard abs(headroom - histogramView.displayHeadroom) > 0.05 else { return }
        histogramView.displayHeadroom = headroom
        if clippingDisplay.highlights { metalView.needsDisplay = true }
    }

    /// Switches the canvas between its 8-bit SDR pixels and floating-point HDR ones.
    private func setCanvasHDR(_ isHDR: Bool) {
        let format: MTLPixelFormat = isHDR ? .rgba16Float : .bgra8Unorm
        guard metalView.colorPixelFormat != format else { return }
        metalView.colorPixelFormat = format
        metalView.colorspace = isHDR ? hdrColorSpace : colorSpace
        metalView.layer?.preferredDynamicRange = isHDR ? .high : .standard
    }

    // MARK: - Histogram

    private func configureHistogram() {
        histogramView.adjustments = { [weak self] in self?.adjustments ?? PhotoAdjustments() }
        histogramView.onChange = { [weak self] newValue, isFinal, actionName in
            guard let self, let source else { return }
            panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
            adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
        }
        histogramView.onClippingDisplayChange = { [weak self] shadows, highlights in
            self?.clippingDisplay = (shadows, highlights)
            self?.metalView.needsDisplay = true
        }
        histogramView.onClippingZoneChange = { [weak self] zone in
            self?.clippingZone = zone
            self?.metalView.needsDisplay = true
        }
        histogramView.settings = HistogramSettings.load()
        histogramView.onSettingsChange = { [weak self] settings in
            guard let self else { return }
            settings.save()
            if !settings.showsVectorscope { histogramView.vectorscope = nil }
            // Redraw, which recomputes the vectorscope if it's newly shown or in another color space.
            metalView.needsDisplay = true
            readPointerColor()
        }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
        metalView.addTrackingArea(tracking)
        pointerTrackingArea = tracking
    }

    /// J (Lightroom's Show Clipping): both clipping overlays on, or off if they already are.
    func toggleClipping() {
        histogramView.toggleBothClippingOverlays()
    }

    var isShowingClipping: Bool { histogramView.showsShadowClipping && histogramView.showsHighlightClipping }

    nonisolated private struct HistogramKey: Equatable {
        let photo: NSManagedObjectID
        let adjustments: PhotoAdjustments
        let cropping: Bool
        /// The stops above SDR white it covers; nil in SDR.
        let hdrStops: Double?
        /// The vectorscope's color space, or nil when it's hidden.
        let vectorscope: VectorscopeColorSpace?
    }

    /// Computes the histogram of the photo as drawn, off the main thread. While one is computing,
    /// only the newest request waits, so slider and histogram drags stay live.
    private func requestHistogram(for image: CIImage, adjustments: PhotoAdjustments, cropping: Bool, hdrStops: Double?) {
        guard let photo = displayedPhotoID else { return }
        let settings = histogramView.settings ?? HistogramSettings()
        let key = HistogramKey(photo: photo, adjustments: adjustments, cropping: cropping, hdrStops: hdrStops,
                               vectorscope: settings.showsVectorscope && histogramSection.isExpanded ? settings.vectorscopeColorSpace : nil)
        guard key != histogramKey else { return }
        let photoChanged = key.photo != histogramKey?.photo || key.adjustments != histogramKey?.adjustments || key.cropping != histogramKey?.cropping
            || key.hdrStops != histogramKey?.hdrStops
        histogramKey = key
        let input = HistogramCalculator.Input(image: image, hdrStops: hdrStops)
        histogramInput = cropping ? nil : input
        if photoChanged { readPointerColor() }
        if histogramTask != nil {
            pendingHistogram = (key, input)
            return
        }
        computeHistogram(input, key: key)
    }

    /// Shows the photo's histogram in the Histogram and behind the Tone Curves.
    private func showHistogram(_ histogram: Histogram?) {
        histogramView.histogram = histogram
        panel.histogram = histogram
        maskPanel.histogram = histogram
    }

    private func computeHistogram(_ input: HistogramCalculator.Input, key: HistogramKey) {
        histogramTask = Task { [weak self] in
            async let computedHistogram = HistogramCalculator.histogram(of: input)
            let vectorscope: Vectorscope? = if let space = key.vectorscope {
                await VectorscopeCalculator.vectorscope(of: input, in: space)
            } else {
                nil
            }
            let histogram = await computedHistogram
            guard let self else { return }
            histogramTask = nil
            if key.photo == displayedPhotoID {
                showHistogram(histogram)
                histogramView.vectorscope = vectorscope
            }
            if let pending = pendingHistogram {
                pendingHistogram = nil
                computeHistogram(pending.input, key: pending.key)
            }
        }
    }

    // MARK: - Color under the pointer

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updatePointer(event)
    }

    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === pointerTrackingArea else { return super.mouseEntered(with: event) }
        updatePointer(event)
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === pointerTrackingArea else { return super.mouseExited(with: event) }
        pointerFraction = nil
        readPointerColor()
    }

    /// Follows the pointer over the photo (the after, side by side). Elsewhere, nothing is shown.
    private func updatePointer(_ event: NSEvent) {
        let point = metalView.convert(event.locationInWindow, from: nil)
        var fraction: CGPoint?
        if let rect = geometry?.imageRect, rect.width > 0, rect.height > 0,
           metalView.visibleRect.contains(point), rect.contains(point) {
            fraction = CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
        }
        guard fraction != pointerFraction else { return }
        pointerFraction = fraction
        readPointerColor()
    }

    /// Reads the color under the pointer off the main thread; while one read runs, only the newest waits.
    private func readPointerColor() {
        guard let settings = histogramView.settings, settings.showsInfo,
              let fraction = pointerFraction, let input = histogramInput, state.developTool != .crop else {
            pointerColorPending = false
            histogramView.pointerColor = nil
            return
        }
        if pointerColorTask != nil {
            pointerColorPending = true
            return
        }
        let extent = input.image.extent
        let point = CGPoint(x: extent.minX + fraction.x * extent.width, y: extent.minY + fraction.y * extent.height)
        let photo = displayedPhotoID
        pointerColorTask = Task { [weak self] in
            let color = await PointerColorSampler.color(of: input, at: point, in: settings.vectorscopeColorSpace)
            guard let self else { return }
            pointerColorTask = nil
            if photo == displayedPhotoID, pointerFraction != nil { histogramView.pointerColor = color }
            if pointerColorPending {
                pointerColorPending = false
                readPointerColor()
            }
        }
    }

    // MARK: - Lens Corrections

    /// What's known about the displayed photo's lens, found off the main thread.
    nonisolated private struct LensContext: @unchecked Sendable {
        let photo: NSManagedObjectID
        let hasBuiltIn: Bool
        let builtInAlwaysOn: Bool
        /// The LensFun profile matching the camera and lens, resolved for the photo.
        let match: PhotoAdjustments.LensProfile?
        let catalog: LensCatalog
        let cropFactor: Double?
        let shooting: ShootingInfo
    }

    nonisolated private struct LensLookup: Sendable {
        let match: PhotoAdjustments.LensProfile?
        let catalog: LensCatalog
        let cropFactor: Double?
        let shooting: ShootingInfo
    }

    private func configureLighting() {
        lightingPanel.portraitLighting.display(adjustments.portraitLighting)
        lightingPanel.portraitLighting.onChange = { [weak self] portraitLighting, isFinal, actionName in
            guard let self, let source else { return }
            var newValue = adjustments
            newValue.portraitLighting = portraitLighting
            // Keep the Adjust panel's copy current, or its next edit would undo this one.
            panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
            adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
            refreshLightingStatus()
        }
        lightingPanel.rimLight.display(adjustments.rimLight)
        lightingPanel.rimLight.onChange = { [weak self] rimLight, isFinal, actionName in
            guard let self, let source else { return }
            var newValue = adjustments
            newValue.rimLight = rimLight
            // Keep the Adjust panel's copy current, or its next edit would undo this one.
            panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
            adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
            refreshLightingStatus()
        }
    }

    /// Tells the Lighting panel's sections whether the photo's people and subject have been found (they're found when
    /// the effect first renders).
    private func refreshLightingStatus() {
        lightingPanel.portraitLighting.peopleStatus = source.map {
            $0.subjectMattes.status(for: $0, adjustments: adjustments, kind: .person, refined: true)
        }
        lightingPanel.rimLight.subjectStatus = source.map { $0.subjectMattes.status(for: $0, adjustments: adjustments, refined: true) }
    }

    private func clearLightingStatus() {
        lightingPanel.portraitLighting.peopleStatus = nil
        lightingPanel.rimLight.subjectStatus = nil
    }

    private func configureLens() {
        lensPanel.onChange = { [weak self] lens, isFinal, actionName in
            self?.lensChanged(lens, isFinal: isFinal, actionName: actionName)
        }
        lensPanel.onSelectProfile = { [weak self] maker, model, variant in
            self?.selectLensProfile(maker: maker, model: model, variant: variant)
        }
        lensPanel.onImportProfiles = { [weak self] in self?.importLensProfiles() }
        lensPanel.onPickFringe = { [weak self] on in
            guard let self else { return }
            fringePicker.isHidden = !(on && state.developTool == .adjust)
        }
        fringePicker.onPick = { [weak self] point in self?.pickFringe(at: point) }
    }

    private func showLens() {
        let context = lensContext.flatMap { $0.photo == displayedPhotoID ? $0 : nil }
        let status: LensPanelViewController.ProfileStatus = if source == nil {
            .unavailable
        } else if let context {
            context.hasBuiltIn ? .builtIn : (adjustments.lens.profile != nil || context.match != nil ? .matched : .noMatch)
        } else {
            .searching
        }
        lensPanel.display(adjustments.lens, status: status, catalog: context?.catalog ?? LensCatalog(),
                          builtInAlwaysOn: context?.builtInAlwaysOn ?? false, onSmartPreview: source?.isSmartPreview ?? false)
    }

    /// Finds the photo's built-in profile, matching LensFun profile and the profiles that fit its
    /// camera (the database loads on first use).
    private func loadLensContext() {
        guard let id = displayedPhotoID, let photo = displayedPhoto, let source, lensContext?.photo != id else {
            showLens()
            return
        }
        let hasBuiltIn = source.hasBuiltInLensProfile
        let builtInAlwaysOn = source.isBuiltInLensProfileApplied(PhotoAdjustments())
        // The file opened: a Smart Preview keeps its original's EXIF.
        let make = photo.cameraMake, model = photo.cameraModel, lensModel = photo.lensModel, url = source.url
        showLens()
        lensContextTask?.cancel()
        lensContextTask = Task { [weak self] in
            let lookup = await Self.lookUpLens(make: make, model: model, lens: lensModel, url: url)
            guard let self, !Task.isCancelled, displayedPhotoID == id else { return }
            lensContextTask = nil
            lensContext = LensContext(
                photo: id, hasBuiltIn: hasBuiltIn, builtInAlwaysOn: builtInAlwaysOn, match: lookup.match,
                catalog: lookup.catalog, cropFactor: lookup.cropFactor, shooting: lookup.shooting
            )
            // A photo set to use the matching profile that doesn't have it yet gets it now.
            var lens = adjustments.lens
            if lens.enableProfileCorrections, lens.setup == .auto, lens.profile == nil, !hasBuiltIn, let match = lookup.match {
                lens.profile = match
                applyLens(lens, isFinal: true, actionName: String(localized: "Lens Corrections"))
            }
            showLens()
        }
    }

    @concurrent
    nonisolated private static func lookUpLens(make: String?, model: String?, lens: String?, url: URL) async -> LensLookup {
        let database = LensFunDatabase.shared
        let shooting = ShootingInfo.read(from: url)
        let camera = database.camera(make: make, model: model)
        let cropFactor = camera?.cropFactor ?? shooting.cropFactor
        // Photos cataloged before the lens was read from {ExifAux} have none recorded, or Lightroom's
        // "24.0-120.0 mm f/4.0", which names no lens; the file has the real name.
        var lensMatch = database.match(make: make, model: model, lens: lens)
        if lensMatch == nil, let fileLens = ImageMetadata.read(from: url)?.lensModel, fileLens != lens {
            lensMatch = database.match(make: make, model: model, lens: fileLens)
        }
        let match = lensMatch.map {
            LensFunDatabase.profile(for: $0, cropFactor: cropFactor, focalLength: shooting.focalLength,
                                    aperture: shooting.aperture, distance: shooting.subjectDistance)
        }
        return LensLookup(match: match, catalog: LensCatalog(lenses: database.lenses(for: camera)),
                          cropFactor: cropFactor, shooting: shooting)
    }

    @concurrent
    nonisolated private static func resolveProfile(
        maker: String, model: String, variant: String, cropFactor: Double?, shooting: ShootingInfo
    ) async -> PhotoAdjustments.LensProfile? {
        let candidates = LensFunDatabase.shared.lenses.filter { $0.maker == maker && $0.model == model && $0.hasCorrections }
        guard let lens = candidates.first(where: { $0.variantTitle == variant }) ?? candidates.first else { return nil }
        return LensFunDatabase.profile(for: lens, cropFactor: cropFactor, focalLength: shooting.focalLength,
                                       aperture: shooting.aperture, distance: shooting.subjectDistance)
    }

    private func applyLens(_ lens: PhotoAdjustments.LensCorrections, isFinal: Bool, actionName: String) {
        guard let source else { return }
        var newValue = adjustments
        newValue.lens = lens
        // Keep the Adjust panel's copy current, or its next edit would undo this one.
        panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
        adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
    }

    private func lensChanged(_ new: PhotoAdjustments.LensCorrections, isFinal: Bool, actionName: String) {
        let old = adjustments.lens
        var lens = new
        let context = lensContext.flatMap { $0.photo == displayedPhotoID ? $0 : nil }
        // Turning on profile corrections with Auto, or switching back to Auto, uses the matching profile.
        if lens.enableProfileCorrections, lens.setup == .auto, !old.enableProfileCorrections || old.setup != .auto,
           let context, !context.hasBuiltIn {
            lens.profile = context.match
        }
        // Remove Chromatic Aberration without profile data measures the photo first; the edit is
        // saved (as one undo step) once that's done.
        let measuring = lens.removeChromaticAberration && !old.removeChromaticAberration && needsMeasuredAberration(lens)
        applyLens(lens, isFinal: isFinal && !measuring, actionName: actionName)
        if measuring { measureChromaticAberration(actionName: actionName) }
    }

    /// Whether Remove Chromatic Aberration has to measure the photo (its profile has no data).
    private func needsMeasuredAberration(_ lens: PhotoAdjustments.LensCorrections) -> Bool {
        let builtIn = source?.isBuiltInLensProfileApplied(adjustments) ?? false
        return !(lens.appliesProfile && !builtIn && !(lens.profile?.tcaRed.isEmpty ?? true))
    }

    private func measureChromaticAberration(actionName: String) {
        guard let source, let id = displayedPhotoID else { return }
        let input = ChromaticAberrationEstimator.Input(image: source.baseImage(with: adjustments, scale: source.scale(toFit: 2000)))
        metalView.needsDisplay = true
        Task { [weak self] in
            let scale = await ChromaticAberrationEstimator.estimate(input)
            guard let self, displayedPhotoID == id, adjustments.lens.removeChromaticAberration else { return }
            var lens = adjustments.lens
            // Nothing measurable leaves the colors as they are (but the setting is still saved).
            lens.chromaticAberration = scale ?? .init()
            applyLens(lens, isFinal: true, actionName: actionName)
        }
    }

    private func selectLensProfile(maker: String, model: String, variant: String) {
        guard let context = lensContext, context.photo == displayedPhotoID else { return }
        Task { [weak self] in
            let profile = await Self.resolveProfile(
                maker: maker, model: model, variant: variant, cropFactor: context.cropFactor, shooting: context.shooting
            )
            guard let self, displayedPhotoID == context.photo, let profile else { return }
            var lens = adjustments.lens
            lens.profile = profile
            lens.setup = .custom
            lens.enableProfileCorrections = true
            applyLens(lens, isFinal: true, actionName: String(localized: "Lens Profile"))
        }
    }

    /// The Lens Corrections panel's Import…: copies Adobe `.lcp` profiles (files or folders) into the
    /// library, then looks the photo's profile up again so they're offered (and matched) right away.
    private func importLensProfiles() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose Adobe lens profiles (.lcp files), or folders of them, to use alongside LensFun's.")
        panel.prompt = String(localized: "Import")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: LensProfileLibrary.fileExtension) ?? .xml, .folder]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { [weak self] in
                let outcome = await Self.importLensProfiles(urls)
                self?.lensProfilesImported(outcome)
            }
        }
    }

    @concurrent
    nonisolated private static func importLensProfiles(_ urls: [URL]) async -> Result<LensProfileLibrary.ImportResult, any Error> {
        let result = Result { try LensProfileLibrary.importProfiles(from: urls) }
        LensFunDatabase.reloadImported()
        return result
    }

    private func lensProfilesImported(_ outcome: Result<LensProfileLibrary.ImportResult, any Error>) {
        // The menus and the Auto match now include the new profiles.
        lensContextTask?.cancel()
        lensContextTask = nil
        lensContext = nil
        loadLensContext()

        let message: (text: String, detail: String)?
        switch outcome {
        case .failure(let error):
            message = (String(localized: "The lens profiles couldn't be imported."), error.localizedDescription)
        case .success(let result) where result.imported.isEmpty && result.rejected.isEmpty && result.fisheye.isEmpty:
            message = (String(localized: "No lens profiles were found."), String(localized: "Choose Adobe lens profile (.lcp) files, or folders that contain them."))
        case .success(let result) where !result.rejected.isEmpty || !result.fisheye.isEmpty:
            message = Self.lensImportMessage(result)
        case .success:
            message = nil
        }
        guard let message, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = message.text
        alert.informativeText = message.detail
        alert.beginSheetModal(for: window)
    }

    /// What an import left out: fisheye profiles (named by lens) and files that aren't profiles.
    static func lensImportMessage(_ result: LensProfileLibrary.ImportResult) -> (text: String, detail: String) {
        func list(_ names: [String]) -> String {
            // A lens's RAW and JPEG profiles are listed once.
            var seen = Set<String>()
            let lenses = names.compactMap { LightroomLensResolver.lensNames(inProfile: $0).first }.filter { seen.insert($0).inserted }
            return lenses.prefix(6).map { "• \($0)" }.joined(separator: "\n") + (lenses.count > 6 ? String(localized: "\n• and \(lenses.count - 6) more") : "")
        }
        var parts: [String] = []
        if !result.imported.isEmpty {
            parts.append(String(localized: "\(result.imported.count) profiles were imported."))
        }
        if !result.fisheye.isEmpty {
            parts.append(String(localized: "Fisheye profiles aren't supported yet; PixelLoupe corrects rectilinear lenses:\n\(list(result.fisheye))"))
        }
        if !result.rejected.isEmpty {
            parts.append(String(localized: "These files aren't Adobe lens profiles PixelLoupe can read:\n\(list(result.rejected))"))
        }
        let text = result.imported.isEmpty ? String(localized: "No lens profiles were imported.") : String(localized: "Some lens profiles weren't imported.")
        return (text, parts.joined(separator: "\n\n"))
    }

    private func endFringePicking() {
        fringePicker.isHidden = true
        lensPanel.endFringePicking()
        endWhiteBalancePicking()
        endGradingColorPicking()
    }

    private func endWhiteBalancePicking() {
        whiteBalancePicker.isHidden = true
        panel.endWhiteBalancePicking()
    }

    /// W (Lightroom's White Balance Selector): click something that should be neutral gray.
    func toggleWhiteBalancePicker() {
        guard state.developTool == .adjust, source != nil else { return }
        panel.toggleWhiteBalancePicking()
    }

    /// The average color of the preview (display RGB) over `rect` of the image, or the whole image.
    private func previewColor(around point: CGPoint?) -> [Double]? {
        guard let preview = lastPreview else { return nil }
        return averageColor(of: preview.image, shownIn: preview.rect, around: point, in: CGColorSpace(name: CGColorSpace.displayP3))
    }

    /// The average color of `image`, shown at `rect` (points), over a 5-point square around `point`, or all of it.
    private func averageColor(of image: CIImage, shownIn rect: CGRect, around point: CGPoint?, in colorSpace: CGColorSpace?) -> [Double]? {
        guard let ciContext else { return nil }
        let extent = image.extent
        var bounds = extent
        if let point {
            guard rect.contains(point) else { return nil }
            let x = extent.minX + (point.x - rect.minX) / rect.width * extent.width
            let y = extent.minY + (point.y - rect.minY) / rect.height * extent.height
            // A 5-point square of the preview, so noise doesn't decide.
            let side = max(3, (5 * extent.width / rect.width).rounded())
            bounds = CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side).intersection(extent).integral
        }
        guard !bounds.isEmpty, let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: bounds),
        ]), let average = filter.outputImage else { return nil }
        var pixel = [Float](repeating: 0, count: 4)
        ciContext.render(average, toBitmap: &pixel, rowBytes: 16, bounds: average.extent, format: .RGBAf, colorSpace: colorSpace)
        return pixel.prefix(3).map(Double.init)
    }

    // MARK: Color Grading wells

    /// A well's eyedropper was switched on: until it's switched off (or its well closes), each click on the photo
    /// picks for that wheel.
    private func startGradingColorPicking(_ tab: ColorGradingTab, isMask: Bool) {
        guard source != nil else {
            NSSound.beep()
            return isMask ? maskPanel.endGradingColorPicking() : panel.endGradingColorPicking()
        }
        fringePicker.isHidden = true
        lensPanel.endFringePicking()
        endWhiteBalancePicking()
        // Only one eyedropper at a time: the other panel's goes off.
        isMask ? panel.endGradingColorPicking() : maskPanel.endGradingColorPicking()
        gradingPick = (tab, isMask)
        gradingPicker.isHidden = false
        // The popover took key when its eyedropper was clicked, and the eyedropper pointer (a cursor rect) only shows
        // in the key window; the popover stays open.
        view.window?.makeKey()
        view.window?.invalidateCursorRects(for: gradingPicker)
    }

    /// The well's eyedropper was dragged out of its popover and let go at `screenPoint`: pick the photo there.
    private func dropGradingColor(_ tab: ColorGradingTab, at screenPoint: NSPoint, isMask: Bool) {
        guard let window = view.window, source != nil else { return NSSound.beep() }
        let armed = gradingPick
        gradingPick = (tab, isMask)
        pickGradingColor(at: gradingPicker.convert(window.convertPoint(fromScreen: screenPoint), from: nil))
        gradingPick = armed
    }

    /// Switches the eyedropper off (the wells stay open).
    private func endGradingColorPicking() {
        gradingPick = nil
        gradingPicker.isHidden = true
        panel.endGradingColorPicking()
        maskPanel.endGradingColorPicking()
    }

    /// Closes any open color well, and with it the eyedropper.
    private func closeColorWells() {
        panel.closeColorWell()
        maskPanel.closeColorWell()
        endGradingColorPicking()
    }

    /// The settings with Color Grading off (the photo's and every mask's), so swatches and picks show the photo's own
    /// colors rather than the current grade.
    private var ungradedAdjustments: PhotoAdjustments {
        var settings = adjustments
        settings.color.isEnabled = false
        for index in settings.masks.indices { settings.masks[index].settings.color.isEnabled = false }
        return settings
    }

    /// A small copy of the photo with Color Grading off, as sRGB pixels, for the wells' swatches.
    private func ungradedPixels() async -> [ColorGradingSwatches.RGB] {
        guard let source else { return [] }
        let settings = ungradedAdjustments
        let frame = source.frameSize(settings)
        let scale = min(1, ColorGradingSwatches.sampleSide / max(frame.width, frame.height, 1))
        return await Self.readPixels(NavigatorPreviewInput(image: source.image(with: settings, scale: scale)))
    }

    @concurrent
    private nonisolated static func readPixels(_ input: NavigatorPreviewInput) async -> [ColorGradingSwatches.RGB] {
        LargeStack.run { ColorGradingSwatches.pixels(of: input.image, context: navigatorContext) }
    }

    /// A well's eyedropper: sets the wheel from the clicked spot of the photo with Color Grading off, as one undoable edit.
    /// The eyedropper stays on for more picks, as Lightroom's does.
    private func pickGradingColor(at point: CGPoint) {
        guard let pick = gradingPick else { return }
        guard let source, let preview = lastPreview, let scale = lastPreviewScale,
              let color = averageColor(
                  of: source.image(with: ungradedAdjustments, scale: scale), shownIn: preview.rect, around: point,
                  in: CGColorSpace(name: CGColorSpace.sRGB)
              ), color.count == 3
        else { return NSSound.beep() }
        let rgb = ColorGradingSwatches.RGB(color[0], color[1], color[2]).clamped(lowerBound: .zero, upperBound: .one)
        let applied = pick.isMask ? maskPanel.applyGradingColor(rgb, to: pick.tab) : panel.applyGradingColor(rgb, to: pick.tab)
        if !applied { NSSound.beep() }
    }

    /// The 5 × 5 grid of the preview around `point` (one square per screen point) for the White
    /// Balance Selector's loupe, or `nil` off the photo.
    func neutralTargetSample(at point: CGPoint) -> NeutralTargetSample? {
        guard let preview = lastPreview, let ciContext else { return nil }
        return NeutralTargetSample.read(preview.image, shownIn: preview.rect, at: point, context: ciContext)
    }

    /// The white balance eyedropper: makes the clicked spot neutral, as one undoable edit.
    private func pickWhiteBalance(at point: CGPoint) {
        defer { endWhiteBalancePicking() }
        guard let color = neutralTargetSample(at: point)?.average ?? previewColor(around: point),
              let result = WhiteBalanceEstimator.neutralizing(color, current: panel.currentWhiteBalance) else {
            NSSound.beep()
            return
        }
        panel.applyWhiteBalance(temperature: result.temperature, tint: result.tint, preset: nil)
    }

    /// Auto white balance: assumes the photo averages to gray.
    private func autoWhiteBalance() -> (temperature: Double, tint: Double)? {
        previewColor(around: nil).flatMap { WhiteBalanceEstimator.neutralizing($0, current: panel.currentWhiteBalance) }
    }

    /// The defringe eyedropper: sets Purple or Green Hue around the clicked fringe's color.
    private func pickFringe(at point: CGPoint) {
        defer { endFringePicking() }
        guard let preview = lastPreview, preview.rect.contains(point), let ciContext else { return }
        let extent = preview.image.extent
        let x = extent.minX + (point.x - preview.rect.minX) / preview.rect.width * extent.width
        let y = extent.minY + (point.y - preview.rect.minY) / preview.rect.height * extent.height
        var pixels = [Float](repeating: 0, count: 9 * 4)
        ciContext.render(preview.image, toBitmap: &pixels, rowBytes: 3 * 16,
                         bounds: CGRect(x: x.rounded(.down) - 1, y: y.rounded(.down) - 1, width: 3, height: 3),
                         format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
        let color = (0..<3).map { channel in (0..<9).reduce(0.0) { $0 + Double(pixels[$1 * 4 + channel]) } / 9 }
        guard let lens = Self.defringe(adjustments.lens, picking: color) else {
            NSSound.beep()
            return
        }
        applyLens(lens, isFinal: true, actionName: String(localized: "Defringe"))
    }

    /// Defringe settings targeting a picked color (display RGB), or nil when it isn't a fringe color.
    nonisolated static func defringe(_ lens: PhotoAdjustments.LensCorrections, picking color: [Double]) -> PhotoAdjustments.LensCorrections? {
        let high = color.max() ?? 0, low = color.min() ?? 0, chroma = high - low
        guard high > 0, chroma / high > 0.08 else { return nil }
        var hue: Double
        if high == color[0] { hue = (color[1] - color[2]) / chroma }
        else if high == color[1] { hue = (color[2] - color[0]) / chroma + 2 }
        else { hue = (color[0] - color[1]) / chroma + 4 }
        hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
        // Position along each slider: Purple runs 200°–20°, Green 30°–210°.
        let purple = (hue - 200 + 360).truncatingRemainder(dividingBy: 360) / 180
        let green = (hue - 30 + 360).truncatingRemainder(dividingBy: 360) / 180
        func range(around position: Double) -> PhotoAdjustments.LensCorrections.HueRange {
            let lower = (position - 0.1).clamped(to: 0...0.8)
            return .init(lower: (lower * 100).rounded() / 100, upper: ((lower + 0.2) * 100).rounded() / 100)
        }
        var result = lens
        let isPurple = purple <= 1 && (green > 1 || abs(purple - 0.5) <= abs(green - 0.5))
        if isPurple {
            result.purpleHue = range(around: purple)
            result.purpleAmount = max(lens.purpleAmount, 0.25)
        } else if green <= 1 {
            result.greenHue = range(around: green)
            result.greenAmount = max(lens.greenAmount, 0.25)
        } else {
            return nil
        }
        return result
    }

    private func configureCrop() {
        cropPanel.onChange = { [weak self] crop, _ in self?.cropChanged(crop) }
        cropOverlay.onChange = { [weak self] crop, _ in self?.cropChanged(crop) }
        cropOverlay.toolOverlay = cropPanel.toolOverlay
        cropOverlay.guideOverlay = .saved
        cropOverlay.guideOrientation = CropGuideOverlay.saved.savedOrientation
        cropOverlay.aspectRatios = CropGuideOverlay.shownAspectRatios
        cropOverlay.gridCells = CropGuideOverlay.gridCells
        cropOverlay.onGridCellsChange = { CropGuideOverlay.gridCells = $0 }
        cropPanel.onOverlayChange = { [weak self] overlay in self?.cropOverlay.toolOverlay = overlay }
        cropPanel.onAspect = { [weak self] aspect in self?.setCropAspect(aspect) }
        cropPanel.onAuto = { [weak self] in self?.autoStraighten() }
        cropPanel.onReset = { [weak self] in self?.cropChanged(PhotoAdjustments.Crop()) }
        cropPanel.onClose = { [weak self] in self?.state.developTool = .adjust }
        cropPanel.onStraightenTool = { [weak self] active in self?.cropOverlay.isStraightening = active }
        cropOverlay.onStraighten = { [weak self] turn in
            guard let self else { return }
            var crop = adjustments.crop
            crop.angle = (((crop.angle + turn) * 100).rounded() / 100).clamped(to: CropGeometry.angleRange)
            cropChanged(crop)
            // Like Lightroom, the straighten tool turns off after use.
            cropOverlay.isStraightening = false
            cropPanel.setStraightenToolActive(false)
        }
    }

    private func updateTool() {
        updateToolButtons()
        let cropping = state.developTool == .crop
        panel.view.isHidden = state.developTool != .adjust
        lightingPanel.view.isHidden = state.developTool != .lighting
        if state.developTool == .lighting { refreshLightingStatus() }
        if state.developTool != .adjust { endPresetPreview() }
        cropPanel.view.isHidden = !cropping
        maskPanel.view.isHidden = state.developTool != .mask
        maskOverlay.isHidden = state.developTool != .mask
        retouchPanel.view.isHidden = state.developTool != .retouch
        removePanel.view.isHidden = state.developTool != .remove
        removeOverlay.isHidden = state.developTool != .remove
        if state.developTool == .remove { showRemove() } else { _ = cancelPendingRemove() }
        historyPanel.view.isHidden = state.developTool != .history
        if state.developTool == .history { showHistory() }
        retouchOverlay.isHidden = state.developTool != .retouch
        if state.developTool == .mask { showMasks() }
        if state.developTool == .retouch { showRetouch() }
        cropOverlay.isHidden = !cropping
        loupeOverlay.isLoupeVisible = state.isLoupeVisible && !cropping
        if state.developTool == .adjust { loadLensContext() } else { endFringePicking() }
        closeColorWells()
        if cropping {
            cropSessionStart = adjustments.crop
            showCrop(adjustments.crop)
        } else {
            commitCrop()
            cropOverlay.isStraightening = false
            cropPanel.setStraightenToolActive(false)
        }
        metalView.needsDisplay = true
    }

    private func showCrop(_ crop: PhotoAdjustments.Crop) {
        cropOverlay.crop = crop
        cropPanel.display(crop)
    }

    /// Live crop edits; saved when the crop tool closes (Close, Return, R or switching tools).
    private func cropChanged(_ crop: PhotoAdjustments.Crop) {
        var crop = crop
        if crop.constrainToImage, let source,
           !CropGeometry.isInsidePhoto(crop.rect, angle: crop.angle, imageSize: source.frameSize(adjustments)) {
            crop.rect = CropGeometry.fit(crop.rect, angle: crop.angle, imageSize: source.frameSize(adjustments))
        }
        adjustments.crop = crop
        showCrop(crop)
        metalView.needsDisplay = true
    }

    /// Saves the crop as one undoable edit.
    func commitCrop() {
        refreshPanelCrop()
        guard let photo = displayedPhoto, photo.adjustments.crop != adjustments.crop else { return }
        var saved = photo.adjustments
        saved.crop = adjustments.crop
        photo.adjustments = saved
        photo.editDate = Date()
        store.viewContext.undoManager?.setActionName(String(localized: "Crop & Straighten"))
        store.save()
        cropSessionStart = adjustments.crop
    }

    /// Esc: discards crop changes made since the tool opened, and closes it.
    func cancelCrop() {
        if let cropSessionStart { adjustments.crop = cropSessionStart }
        showCrop(adjustments.crop)
        state.developTool = .adjust
        refreshPanelCrop()
    }

    /// Crop edits don't go through the Adjust panel, so bring its copy of the settings up to date when a
    /// crop session ends; otherwise its previews (Profile, White Balance) would show the old crop.
    private func refreshPanelCrop() {
        guard let source, panel.adjustments.crop != adjustments.crop else { return }
        var refreshed = panel.adjustments
        refreshed.crop = adjustments.crop
        panel.display(refreshed, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
    }

    /// X: swaps the crop between landscape and portrait, keeping its aspect ratio.
    /// The crop's composition guide (View ▸ Crop Guide Overlay).
    var cropGuideOverlay: CropGuideOverlay { cropOverlay.guideOverlay }

    /// O while cropping: the next guide.
    func cycleCropGuideOverlay() { setCropGuideOverlay(cropOverlay.guideOverlay.next) }

    /// Shows a guide and flashes its name. With Tool Overlay on Never it turns to Always, so the change
    /// is visible.
    func setCropGuideOverlay(_ overlay: CropGuideOverlay) {
        CropGuideOverlay.saved = overlay
        cropOverlay.guideOverlay = overlay
        cropOverlay.guideOrientation = overlay.savedOrientation
        if cropPanel.toolOverlay == .never { cropPanel.setToolOverlay(.always) }
        cropOverlay.flashGuideName()
    }

    /// View ▸ Crop Guide Overlay ▸ Choose Overlays to Cycle…: a sheet of the guides O visits and the
    /// ratios the Aspect Ratios guide shows. Changes show on the crop as they're made.
    func showCropGuideOptions() {
        guard let window = view.window else { return }
        let options = CropGuideOptionsView()
        options.onChange = { [weak self] in self?.cropOverlay.aspectRatios = CropGuideOverlay.shownAspectRatios }
        let alert = NSAlert()
        alert.messageText = String(localized: "Choose Overlays to Cycle")
        alert.informativeText = String(localized: "O cycles through the ticked overlays. View ▸ Crop Guide Overlay can still show any of them.")
        alert.accessoryView = options
        alert.addButton(withTitle: String(localized: "Done"))
        alert.beginSheetModal(for: window)
    }

    /// ⇧O while cropping: turns Triangle or the Golden Spiral. Returns false for the symmetric guides.
    @discardableResult
    func cycleCropGuideOrientation() -> Bool {
        let overlay = cropOverlay.guideOverlay
        guard overlay.orientationCount > 1 else { return false }
        let orientation = (cropOverlay.guideOrientation + 1) % overlay.orientationCount
        overlay.savedOrientation = orientation
        cropOverlay.guideOrientation = orientation
        if cropPanel.toolOverlay == .never { cropPanel.setToolOverlay(.always) }
        cropOverlay.flashGuideName()
        return true
    }

    func flipCropOrientation() {
        guard let source else { return }
        var crop = adjustments.crop
        let size = source.frameSize(adjustments)
        let ratio = crop.aspect.landscapeRatio(imageSize: size)
            ?? Double(crop.rect.width * size.width / max(crop.rect.height * size.height, 1))
        let portrait = CropGeometry.isPortrait(crop.rect, imageSize: size)
        crop.rect = CropGeometry.largestRect(ratio: max(ratio, 1 / ratio), portrait: !portrait, angle: crop.angle, imageSize: size)
        cropChanged(crop)
    }

    private func setCropAspect(_ aspect: CropAspect) {
        guard let source else { return }
        let size = source.frameSize(adjustments)
        var crop = adjustments.crop
        crop.aspect = aspect
        crop.isAspectLocked = aspect != .custom
        if let ratio = aspect.landscapeRatio(imageSize: size) {
            // Keep the crop's orientation (the photo's, for Original), filling as much as the ratio allows.
            let portrait = aspect == .original || aspect == .asShot
                ? size.height > size.width
                : CropGeometry.isPortrait(crop.rect, imageSize: size)
            crop.rect = CropGeometry.largestRect(ratio: ratio, portrait: portrait, angle: crop.angle, imageSize: size)
        }
        cropChanged(crop)
    }

    /// Transform ▸ Upright ▸ Level: measures the tilt (horizon, else straight edges) and sets Rotate.
    private func levelWithUpright() {
        guard let source else { return }
        var plain = adjustments
        plain.crop = PhotoAdjustments.Crop()
        plain.transform = PhotoAdjustments.Transform()
        let image = HorizonDetector.Input(image: source.image(with: plain, scale: source.scale(toFit: 1024)))
        Task { [weak self] in
            let angle = await HorizonDetector.straighteningAngle(for: image)
            guard let self else { return }
            guard let angle else {
                NSSound.beep()
                return
            }
            // The detector's angle turns the photo counterclockwise to level it; Rotate is clockwise.
            panel.applyUprightLevel(rotation: (-angle).clamped(to: -10...10))
        }
    }

    /// Auto: levels the photo by its horizon, or failing that its strongest straight edges.
    private func autoStraighten() {
        guard let source else { return }
        var level = adjustments
        level.crop = PhotoAdjustments.Crop()
        let image = HorizonDetector.Input(image: source.image(with: level, scale: source.scale(toFit: 1024)))
        Task { [weak self] in
            let angle = await HorizonDetector.straighteningAngle(for: image)
            guard let self else { return }
            guard let angle else {
                NSSound.beep()
                cropPanel.showAutoStatus(String(localized: "No horizon or straight lines found"))
                return
            }
            var crop = adjustments.crop
            crop.angle = ((angle * 100).rounded() / 100).clamped(to: CropGeometry.angleRange)
            // Crop in far enough that the straightened photo has no empty corners, even when
            // Constrain to Image is off.
            if let source = self.source {
                crop.rect = CropGeometry.fit(crop.rect, angle: crop.angle, imageSize: source.frameSize(adjustments))
            }
            cropChanged(crop)
        }
    }

    // MARK: - Masks

    private func configureMasks() {
        maskPanel.onChange = { [weak self] masks, isFinal, actionName in self?.masksChanged(masks, isFinal: isFinal, actionName: actionName) }
        maskPanel.onSelectionChange = { [weak self] id in
            self?.maskOverlay.adjustment = self?.adjustments.masks.first { $0.id == id }
            self?.refreshSubjectStatus()
            self?.metalView.needsDisplay = true
        }
        maskPanel.onAdd = { [weak self] kind in self?.addMask(kind) }
        maskPanel.onMuteWheels = { [weak self] mask, wheels in
            self?.mutedMaskWheels = mask.map { ($0, wheels) }
            self?.metalView.needsDisplay = true
        }
        maskPanel.ungradedPixels = { [weak self] in await self?.ungradedPixels() ?? [] }
        maskPanel.onPickGradingColor = { [weak self] tab in
            if let tab { self?.startGradingColorPicking(tab, isMask: true) } else { self?.endGradingColorPicking() }
        }
        maskPanel.onDropGradingColor = { [weak self] tab, point in self?.dropGradingColor(tab, at: point, isMask: true) }
        maskPanel.onBrushChange = { [weak self] brush in self?.maskOverlay.brush = brush }
        maskOverlay.onBrushChange = { [weak self] brush in self?.maskPanel.brush = brush }
        maskOverlay.brush = maskPanel.brush
        maskPanel.onOverlayChange = { [weak self] on in
            self?.showsMaskOverlay = on
            self?.metalView.needsDisplay = true
        }
        maskPanel.onShowMapChange = { [weak self] on in
            self?.showsMaskMap = on
            self?.metalView.needsDisplay = true
        }
        maskOverlay.onSample = { [weak self] area, adding in self?.sampleRange(area, adding: adding) }
        maskOverlay.onChange = { [weak self] adjustment, isFinal, actionName in
            guard let self, let index = adjustments.masks.firstIndex(where: { $0.id == adjustment.id }) else { return }
            var masks = adjustments.masks
            masks[index] = adjustment
            masksChanged(masks, isFinal: isFinal, actionName: actionName)
        }
        maskOverlay.onClickEmpty = { }
        observeDenoise()
        // The subject a Subject or Background mask needs, found in the background: draw it now.
        // The sky model downloading, or arrived: say so, and (once it's here) find the sky again with it.
        skyModelObserver = NotificationCenter.default.addObserver(forName: SkyModel.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.maskPanel.skyModelState = SkyModel.shared.state
                self?.refreshSubjectStatus()
                self?.metalView.needsDisplay = true
            }
        }
        subjectObserver = NotificationCenter.default.addObserver(forName: SubjectMatteStore.didFind, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSubjectStatus()
                if self?.state.developTool == .mask { self?.scheduleMaskThumbnails() }
                self?.refreshLightingStatus()
                self?.refreshBlemishes()
                self?.metalView.needsDisplay = true
            }
        }
    }

    private var subjectObserver: NSObjectProtocol?
    private var skyModelObserver: NSObjectProtocol?
    private var denoiseObservers: [NSObjectProtocol] = []

    /// Redraws when AI Denoise's model arrives (the photo is then denoised) or a photo has been denoised (RAW-316), and
    /// keeps the Super Resolution section up with its model's download (RAW-317).
    private func observeDenoise() {
        superResolutionObserver = NotificationCenter.default.addObserver(
            forName: SuperResolutionModel.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSuperResolutionStatus() }
        }
        denoiseObservers = [DenoiseStore.didDenoise, DenoiseModel.didChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDenoiseStatus()
                    if self?.adjustments.denoise.isActive == true { self?.metalView.needsDisplay = true }
                }
            }
        }
        // Progress only moves the Denoise section's bar.
        denoiseObservers.append(NotificationCenter.default.addObserver(forName: DenoiseStore.didProgress, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDenoiseStatus() }
        })
    }

    /// Tells the Adjust panel's Denoise section where the photo stands.
    private func refreshDenoiseStatus() {
        panel.denoiseStatus = source.map { $0.denoiser.status(for: $0, adjustments: adjustments) }
    }

    /// Tells the Masking panel whether what the selected mask needs found in the photo (its subject, sky or depth)
    /// has been found, and starts finding what any mask needs.
    private func refreshSubjectStatus() {
        guard let source else { return }
        maskPanel.hasDeviceDepth = !source.isSmartPreview && DepthMap.hasDeviceDepth(source.url)
        let kinds = adjustments.masks.map { matteKind(for: $0.needs, source: source) }
        for kind in Set(kinds.compactMap(\.self)) where source.subjectMattes.status(for: source, adjustments: adjustments, kind: kind) == .finding {
            _ = source.subjectMattes.matte(for: source, adjustments: adjustments, kind: kind, waiting: false)
        }
        guard let selected = adjustments.masks.first(where: { $0.id == maskPanel.selectedID }),
              let kind = matteKind(for: selected.needs, source: source) else { return }
        maskPanel.subjectStatus = source.subjectMattes.status(for: source, adjustments: adjustments, kind: kind)
    }

    /// What a mask with `needs` has found in the photo: its subject, sky, or depth (the file's own, or estimated).
    private func matteKind(for needs: PhotoAdjustments.MaskNeeds, source: DevelopSource) -> SubjectMatteStore.Kind? {
        if needs.contains(.subject) { return .subject }
        if needs.contains(.sky) { return .sky }
        if needs.contains(.deviceDepth), !source.isSmartPreview, DepthMap.hasDeviceDepth(source.url) { return .deviceDepth }
        if needs.contains(.depth) { return .depth }
        return nil
    }

    // MARK: Mask thumbnails

    private var maskThumbnailWork: DispatchWorkItem?
    /// What each mask's thumbnail was drawn from, so an unchanged mask isn't drawn again.
    private var maskThumbnailKeys: [UUID: Data] = [:]

    /// Draws the Masking panel's thumbnails a moment after the last change (not on every step of a drag).
    private func scheduleMaskThumbnails() {
        maskThumbnailWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.drawMaskThumbnails() }
        maskThumbnailWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Each mask as it selects, white on black, cropped as the photo is, at the size of its row's thumbnail.
    private func drawMaskThumbnails() {
        guard let source, let ciContext, state.developTool == .mask else { return }
        let backing = view.window?.backingScaleFactor ?? 2
        let box = CGSize(width: MaskPanelViewController.thumbnailSize.width * backing,
                         height: MaskPanelViewController.thumbnailSize.height * backing)
        // Masks are made over the whole frame at the preview's scale (its decode is already there).
        let scale = lastPreviewScale ?? source.scale(toFit: 1024)
        let frame = source.frameSize(adjustments)
        let frameExtent = CGRect(x: 0, y: 0, width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        var withoutMasks = adjustments
        withoutMasks.masks = []
        let photoKey = (try? JSONEncoder().encode(withoutMasks)) ?? Data()
        var photo: CIImage?
        var thumbnails: [UUID: NSImage] = [:]
        var keys: [UUID: Data] = [:]
        struct Key: Encodable {
            var components: [PhotoAdjustments.MaskComponent]
            var amount: Double
            var found: [Bool]
            var photo: Data?
            var width: Double
        }
        for mask in adjustments.masks {
            var sources = source.subjectMattes.maskSources(for: source, adjustments: adjustments, needs: mask.needs, waiting: false)
            let usesPixels = mask.needs.contains(.pixels)
            let key = (try? JSONEncoder().encode(Key(
                components: mask.components, amount: mask.amount,
                found: [sources.subject, sources.sky, sources.depth, sources.deviceDepth].map { $0 != nil },
                photo: usesPixels ? photoKey : nil, width: Double(box.width)
            ))) ?? Data()
            keys[mask.id] = key
            if maskThumbnailKeys[mask.id] == key, let drawn = maskPanel.thumbnails[mask.id] {
                thumbnails[mask.id] = drawn
                continue
            }
            if usesPixels {
                if photo == nil { photo = source.maskedImage(with: adjustments, scale: scale) }
                sources.photo = photo
            }
            guard let frameMask = LocalAdjustmentRenderer.mask(for: mask, extent: frameExtent, sources: sources) else { continue }
            let cropped = CropRenderer.apply(adjustments.crop, to: frameMask, frame: frameExtent, rendering: .cropped)
            let extent = cropped.extent
            guard extent.width >= 1, extent.height >= 1, !extent.isInfinite else { continue }
            let fit = min(box.width / extent.width, box.height / extent.height)
            let small = cropped
                .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: fit, kCIInputAspectRatioKey: 1])
            let bounds = CGRect(x: 0, y: 0, width: (extent.width * fit).rounded(.down), height: (extent.height * fit).rounded(.down))
            guard !bounds.isEmpty,
                  let image = ciContext.createCGImage(small, from: bounds, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            else { continue }
            thumbnails[mask.id] = NSImage(cgImage: image, size: CGSize(width: bounds.width / backing, height: bounds.height / backing))
        }
        maskThumbnailKeys = keys
        maskPanel.thumbnails = thumbnails
    }

    /// Shows the photo's masks in the Masking panel and on the preview.
    private func showMasks() {
        maskPanel.isEditingEnabled = source != nil
        maskPanel.display(masks: adjustments.masks)
        maskOverlay.adjustment = adjustments.masks.first { $0.id == maskPanel.selectedID }
        refreshSubjectStatus()
        scheduleMaskThumbnails()
    }

    private func masksChanged(_ masks: [PhotoAdjustments.LocalAdjustment], isFinal: Bool, actionName: String) {
        var newValue = adjustments
        newValue.masks = masks
        // Keep the Adjust panel's copy current, or its next edit would undo this one.
        if let source { panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw) }
        // Likewise the Masking panel's, or a slider touched after moving a mask puts it back (RAW-136).
        maskPanel.update(masks: masks)
        adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
        maskOverlay.adjustment = masks.first { $0.id == maskPanel.selectedID }
    }

    /// M, ⇧M and K, and Select Subject and Select Background: adds a mask (and opens the Masking tool).
    func addMask(_ kind: MaskPanelViewController.MaskKind) {
        guard source != nil else { return }
        var mask = PhotoAdjustments.LocalAdjustment()
        let number = adjustments.masks.count + 1
        switch kind {
        case .linear:
            mask.components = [.init(shape: .linear(MaskGeometry.defaultLinear()))]
            mask.name = String(localized: "Linear Gradient \(number)")
        case .radial:
            mask.components = [.init(shape: .radial(MaskGeometry.defaultRadial()))]
            mask.name = String(localized: "Radial Gradient \(number)")
        case .brush:
            mask.components = [.init(shape: .brush(.init()))]
            mask.name = String(localized: "Brush \(number)")
        case .subject:
            mask.components = [.init(shape: .subject(.init()))]
            mask.name = String(localized: "Subject \(number)")
        case .background:
            mask.components = [.init(shape: .background(.init()))]
            mask.name = String(localized: "Background \(number)")
        case .sky:
            // A hard edge, as Lightroom's Select Sky starts (the sky is found to the pixel).
            mask.components = [.init(shape: .sky(.init(feather: 0)))]
            mask.name = String(localized: "Sky \(number)")
            // The sky model, the first time: until it's here the sky is found without it, then found again with it.
            SkyModel.shared.download()
        case .colorRange:
            mask.components = [.init(shape: .colorRange(.init()))]
            mask.name = String(localized: "Color Range \(number)")
        case .luminanceRange:
            mask.components = [.init(shape: .luminanceRange(.init()))]
            mask.name = String(localized: "Luminance Range \(number)")
        case .depthRange:
            mask.components = [.init(shape: .depthRange(.init()))]
            mask.name = String(localized: "Depth Range \(number)")
        }
        mask.settings.exposure = -0.5
        if state.developTool != .mask { state.developTool = .mask }
        var masks = adjustments.masks
        masks.append(mask)
        masksChanged(masks, isFinal: true, actionName: String(localized: "Add Mask"))
        maskPanel.display(masks: masks, selecting: mask.id)
        maskOverlay.adjustment = mask
        refreshSubjectStatus()
    }

    /// A Color, Luminance or Depth Range mask's eyedropper sampled `area` of the frame (unit coordinates; a click's
    /// is zero-sized): a color's sample replaces the mask's (or with ⇧ is added to them), a luminance or depth range
    /// is set around what was sampled. One undoable edit.
    private func sampleRange(_ area: CGRect, adding: Bool) {
        guard let source, let index = adjustments.masks.firstIndex(where: { $0.id == maskPanel.selectedID }),
              var shape = adjustments.masks[index].components.first?.shape else { return }
        let actionName: String
        switch shape {
        case .colorRange(var range):
            guard let pixels = maskedPixels(in: area, source: source), let sample = RangeMaskRenderer.colorSample(fromLinearRGBA: pixels)
            else { return NSSound.beep() }
            range.samples = adding && range.samples.count < PhotoAdjustments.ColorRange.maximumSamples ? range.samples + [sample] : [sample]
            shape = .colorRange(range)
            actionName = String(localized: "Sample Color")
        case .luminanceRange(var luminance):
            guard let pixels = maskedPixels(in: area, source: source),
                  let range = RangeMaskRenderer.range(sampling: RangeMaskRenderer.luminanceLevels(fromLinearRGBA: pixels))
            else { return NSSound.beep() }
            luminance.range = range
            shape = .luminanceRange(luminance)
            actionName = String(localized: "Sample Luminance")
        case .depthRange(var depth):
            // The depth map the mask uses, once it's been found.
            guard let kind = matteKind(for: shape.needs, source: source),
                  let matte = source.subjectMattes.matte(for: source, adjustments: adjustments, kind: kind, waiting: false), matte.hasSubject,
                  let range = RangeMaskRenderer.range(sampling: Self.levels(of: matte, in: area))
            else { return NSSound.beep() }
            depth.range = range
            shape = .depthRange(depth)
            actionName = String(localized: "Sample Depth")
        default:
            return
        }
        var masks = adjustments.masks
        masks[index].components[0].shape = shape
        masksChanged(masks, isFinal: true, actionName: actionName)
        maskPanel.display(masks: masks)
    }

    /// The pixels (linear sRGB, RGBA) masks see in `area` of the frame (unit coordinates): around the point of a
    /// click, a few screen points wide; a drag's rectangle at most a few hundred pixels across.
    private func maskedPixels(in area: CGRect, source: DevelopSource) -> [Float]? {
        guard let ciContext else { return nil }
        let frame = source.frameSize(adjustments)
        var scale = lastPreviewScale ?? source.scale(toFit: 1024)
        let isClick = area.width == 0 && area.height == 0
        if !isClick {
            // Enough pixels to judge the colors, without rendering a large area.
            let pixels = area.width * frame.width * scale * area.height * frame.height * scale
            if pixels > 65_536 { scale *= sqrt(65_536 / pixels) }
        }
        let width = frame.width * scale, height = frame.height * scale
        var rect = CGRect(x: area.minX * width, y: area.minY * height, width: area.width * width, height: area.height * height)
        if isClick { rect = rect.insetBy(dx: -1.5, dy: -1.5) }
        rect = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height).integral)
        guard !rect.isEmpty else { return nil }
        let image = source.maskedImage(with: adjustments, scale: scale)
        var pixels = [Float](repeating: 0, count: Int(rect.width) * Int(rect.height) * 4)
        ciContext.render(image, toBitmap: &pixels, rowBytes: Int(rect.width) * 16, bounds: rect, format: .RGBAf,
                         colorSpace: RangeMaskRenderer.linearSRGB)
        return pixels
    }

    /// A depth map's levels (0…1) in `area` of the frame (unit coordinates, origin bottom-left; a click's around its point).
    nonisolated static func levels(of matte: SubjectMatteStore.Matte, in area: CGRect) -> [Double] {
        let width = matte.width, height = matte.height
        guard width > 0, height > 0 else { return [] }
        // Rows from the top.
        var minX = Int((area.minX * CGFloat(width)).rounded(.down)), maxX = Int((area.maxX * CGFloat(width)).rounded(.up))
        var minY = Int(((1 - area.maxY) * CGFloat(height)).rounded(.down)), maxY = Int(((1 - area.minY) * CGFloat(height)).rounded(.up))
        if maxX - minX < 3 { minX -= 1; maxX = minX + 3 }
        if maxY - minY < 3 { minY -= 1; maxY = minY + 3 }
        minX = max(0, minX); minY = max(0, minY); maxX = min(width, maxX); maxY = min(height, maxY)
        guard minX < maxX, minY < maxY else { return [] }
        var levels: [Double] = []
        levels.reserveCapacity((maxX - minX) * (maxY - minY))
        for y in minY..<maxY { for x in minX..<maxX { levels.append(Double(matte.bytes[y * width + x]) / 255) } }
        return levels
    }

    /// Whether a brush mask, or a Subject or Background mask the brush refines, is selected in the Masking tool,
    /// so [ ] ⇧[ ⇧] size and soften the brush.
    var isBrushing: Bool {
        guard state.developTool == .mask, let selected = adjustments.masks.first(where: { $0.id == maskPanel.selectedID }) else { return false }
        return selected.usesSubject || selected.components.contains(where: \.shape.isBrush)
    }

    /// [ and ]: a smaller or larger brush.
    func stepBrushSize(_ steps: Int) { maskPanel.brush.stepSize(steps) }

    /// ⇧[ and ⇧]: a harder or softer brush.
    func stepBrushFeather(_ steps: Int) { maskPanel.brush.stepFeather(steps) }

    /// O: paints the selected mask red over the preview.
    func toggleMaskOverlay() {
        guard state.developTool == .mask else { return }
        showsMaskOverlay.toggle()
        maskPanel.overlayVisible = showsMaskOverlay
        metalView.needsDisplay = true
    }

    // MARK: - Spot removal

    private func configureRetouch() {
        retouchPanel.onChange = { [weak self] spots, eyes, isFinal, action in self?.retouchChanged(spots, eyes, isFinal: isFinal, actionName: action) }
        retouchPanel.onSelectionChange = { [weak self] id in self?.retouchOverlay.selectedID = id }
        retouchOverlay.onChange = { [weak self] spots, eyes, isFinal, action in self?.retouchChanged(spots, eyes, isFinal: isFinal, actionName: action) }
        retouchOverlay.onSelect = { [weak self] id in
            self?.retouchPanel.select(id)
            self?.retouchOverlay.selectedID = id
        }
        retouchOverlay.onPlace = { [weak self] point in self?.placeRetouch(at: point) }
    }

    private func showRetouch() {
        retouchPanel.isEditingEnabled = source != nil
        retouchPanel.display(spots: adjustments.spots, redEyes: adjustments.redEyes)
        retouchOverlay.spots = adjustments.spots
        retouchOverlay.redEyes = adjustments.redEyes
        retouchOverlay.selectedID = retouchPanel.selectedID
    }

    private func retouchChanged(
        _ spots: [PhotoAdjustments.Spot], _ eyes: [PhotoAdjustments.RedEyeSpot],
        blemishRemoval: PhotoAdjustments.BlemishRemoval? = nil, isFinal: Bool, actionName: String
    ) {
        var newValue = adjustments
        if let blemishRemoval { newValue.blemishRemoval = blemishRemoval }
        newValue.spots = spots
        newValue.redEyes = eyes
        if let source { panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw) }
        adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
        retouchOverlay.spots = spots
        retouchOverlay.redEyes = eyes
        retouchPanel.display(spots: spots, redEyes: eyes)
        // Remove shows the same spots.
        removeOverlay.spots = spots
        refreshRemoveFills()
        refreshBlemishes()
        // Resizing a spot sets the size of the next one, as it looks on screen now.
        if [String(localized: "Resize Spot"), String(localized: "Spot Size")].contains(actionName), let spot = spots.first(where: { $0.id == retouchPanel.selectedID }) {
            spotBrushRadius = spot.radius * retouchOverlay.zoomFactor
        }
    }

    /// The size of the next heal or clone spot, as a fraction of the photo's long edge while it fits:
    /// zoomed in, a new spot is as big on screen as it would be unzoomed, not as big on the photo.
    private var spotBrushRadius = 0.02

    /// The whole frame, uncropped and unstraightened, at the size the preview shows it: spots are placed in it.
    private func frameImage(_ source: DevelopSource) -> CIImage? {
        guard let scale = lastFrameScale else { return nil }
        var uncropped = adjustments
        uncropped.crop = PhotoAdjustments.Crop()
        return source.image(with: uncropped, scale: scale)
    }

    /// A click in the Spot Removal tool: a heal or clone spot with a source beside it, or a red eye.
    private func placeRetouch(at point: PhotoAdjustments.UnitPoint) {
        guard let source else { return }
        let size = source.frameSize(adjustments)
        var spots = adjustments.spots, eyes = adjustments.redEyes
        let id: UUID
        let action: String
        switch retouchPanel.mode {
        case .heal, .clone:
            var spot = PhotoAdjustments.Spot()
            spot.kind = retouchPanel.mode == .clone ? .clone : .heal
            spot.center = point
            spot.radius = (spotBrushRadius / retouchOverlay.zoomFactor).clamped(to: RetouchOverlayView.radiusRange)
            spot.source = LightroomDevelopMapper.automaticSource(for: point, radius: spot.radius, imageSize: size)
            spots.append(spot)
            id = spot.id
            action = String(localized: "Add Spot")
        case .redEye:
            var eye = PhotoAdjustments.RedEyeSpot()
            eye.center = point
            if let image = frameImage(source), let ciContext, let found = RetouchRenderer.findRedEye(near: point, in: image, context: ciContext) {
                eye.center = found.center
                eye.radius = max(found.radius * 1.15, 0.003)
            } else {
                // Nothing red to find: a small eye where it was clicked.
                eye.radius = 0.006
            }
            eyes.append(eye)
            id = eye.id
            action = String(localized: "Add Red Eye")
        }
        retouchChanged(spots, eyes, isFinal: true, actionName: action)
        retouchPanel.display(spots: spots, redEyes: eyes, selecting: id)
        retouchOverlay.selectedID = id
    }

    /// Delete in Spot Removal: removes the selected spot, if there is one.
    func deleteSelectedSpot() -> Bool {
        (state.developTool == .retouch && retouchPanel.deleteSelectedSpot()) || (state.developTool == .remove && deleteSelectedRemoveSpot())
    }

    // MARK: - Remove

    private func configureRemove() {
        removePanel.onModeChange = { [weak self] mode in self?.removeOverlay.mode = mode }
        removePanel.onBrushChange = { [weak self] in
            guard let self else { return }
            removeOverlay.brushSize = removePanel.brushSize
        }
        removePanel.onToolOverlayChange = { [weak self] overlay in self?.removeOverlay.toolOverlay = overlay }
        removePanel.onSubtractChange = { [weak self] on in self?.removeOverlay.subtracts = on }
        removeOverlay.onOptionChange = { [weak self] down in self?.removePanel.showOptionDown(down) }
        removePanel.onCommitPending = { [weak self] in _ = self?.commitPendingRemove() }
        removePanel.onCancelPending = { [weak self] in _ = self?.cancelPendingRemove() }
        removePanel.onEditSelected = { [weak self] spot, isFinal, action in self?.editRemoveSpot(spot, isFinal: isFinal, actionName: action) }
        removePanel.onDeleteSelected = { [weak self] in _ = self?.deleteSelectedRemoveSpot() }
        removePanel.onReset = { [weak self] in
            guard let self, !adjustments.spots.isEmpty || adjustments.blemishRemoval != .init() else { return }
            selectRemoveSpot(nil)
            retouchChanged([], adjustments.redEyes, blemishRemoval: .init(), isFinal: true, actionName: String(localized: "Clear Spots"))
        }
        removePanel.onClose = { [weak self] in self?.state.developTool = .adjust }
        removePanel.onBlemishApply = { [weak self] on in
            self?.changeBlemishRemoval(String(localized: "Blemish Removal")) { $0.isEnabled = on }
        }
        // The sliders: live while dragging (the outlines follow), one undo step when the drag ends.
        removePanel.onBlemishChange = { [weak self] setting, isFinal, action in
            self?.changeBlemishRemoval(action, isFinal: isFinal) { $0 = setting }
        }
        removePanel.onBlemishFocusChange = { [weak self] focused in self?.removeOverlay.isBlemishFocused = focused }
        removeOverlay.onToggleBlemish = { [weak self] id in
            guard let self else { return }
            let isExcluded = adjustments.blemishRemoval.excluded.contains(id)
            changeBlemishRemoval(isExcluded ? String(localized: "Include Blemish") : String(localized: "Exclude Blemish")) {
                if isExcluded { $0.excluded.remove(id) } else { $0.excluded.insert(id) }
            }
        }
        removeOverlay.onStroke = { [weak self] stroke in self?.removeStroke(stroke) }
        removeOverlay.onPlace = { [weak self] point in self?.placeRemoveCircle(at: point) }
        removeOverlay.onSelect = { [weak self] id in self?.selectRemoveSpot(id) }
        removeOverlay.onChange = { [weak self] spot, isFinal, action in self?.editRemoveSpot(spot, isFinal: isFinal, actionName: action) }
        removeOverlay.onBrushResize = { [weak self] size in self?.removePanel.setBrushSize(size) }
        removeOverlay.mode = removePanel.mode
        removeOverlay.brushSize = removePanel.brushSize
        removeOverlay.toolOverlay = removePanel.toolOverlay
        // A fill made in the background: draw it now.
        fillObserver = NotificationCenter.default.addObserver(forName: RemoveFillStore.didFill, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshRemoveFills()
                self?.refreshBlemishes()
                self?.metalView.needsDisplay = true
            }
        }
    }

    private func showRemove() {
        removePanel.isEditingEnabled = source != nil
        if let id = removeSelectedID, !adjustments.spots.contains(where: { $0.id == id }) { removeSelectedID = nil }
        removeOverlay.spots = adjustments.spots
        removeOverlay.selectedID = removeSelectedID
        removePanel.showSelected(adjustments.spots.first { $0.id == removeSelectedID })
        refreshRemoveFills()
        refreshBlemishes()
    }

    /// Changes Blemish Removal's settings, as one undo step once `isFinal`.
    private func changeBlemishRemoval(_ actionName: String, isFinal: Bool = true, _ edit: (inout PhotoAdjustments.BlemishRemoval) -> Void) {
        guard let source else { return }
        var newValue = adjustments
        edit(&newValue.blemishRemoval)
        // Keep the Adjust panel's copy current, or its next edit would undo this one.
        panel.display(newValue, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
        adjustmentsChanged(newValue, isFinal: isFinal, actionName: actionName)
        refreshBlemishes()
    }

    /// Shows what Blemish Removal found and removed: the panel's line and the outlines. The blemishes are found when the
    /// preview first draws with it on, which posts `SubjectMatteStore.didFind`; their fills post `RemoveFillStore.didFill`.
    private func refreshBlemishes() {
        let setting = adjustments.blemishRemoval
        guard let source, state.developTool == .remove, setting.isEnabled else {
            removeOverlay.blemishMarks = []
            removePanel.showBlemishRemoval(setting, status: nil)
            return
        }
        guard let candidates = source.blemishes.knownCandidates(for: source, adjustments: adjustments) else {
            removeOverlay.blemishMarks = []
            removePanel.showBlemishRemoval(setting, status: String(localized: "Finding blemishes…"))
            return
        }
        let spots = setting.spots(for: candidates)
        let chosen = setting.outlined(candidates)
        removeOverlay.blemishMarks = chosen.compactMap { candidate, isExcluded in
            candidate.spot.area.map { .init(id: candidate.id, area: $0, isExcluded: isExcluded) }
        }
        let status: String
        if chosen.isEmpty {
            status = String(localized: "No blemishes found.")
        } else if spots.isEmpty {
            status = String(localized: "No blemishes removed.")
        } else if !source.removeFills.blemishFillsReady(for: source, adjustments: adjustments, spots: spots) {
            status = String(localized: "Removing \(spots.count) blemishes…")
        } else {
            status = String(localized: "\(spots.count) blemishes removed.")
        }
        removePanel.showBlemishRemoval(setting, status: status)
    }

    /// Marks the pins of spots whose fills are still being made.
    private func refreshRemoveFills() {
        guard let source, state.developTool == .remove else {
            removeOverlay.unfilledIDs = []
            return
        }
        removeOverlay.unfilledIDs = Set(adjustments.spots.indices
            .filter { !source.removeFills.isReady(for: source, adjustments: adjustments, spotIndex: $0) }
            .map { adjustments.spots[$0].id })
    }

    private func selectRemoveSpot(_ id: UUID?) {
        removeSelectedID = id
        removeOverlay.selectedID = id
        removePanel.showSelected(adjustments.spots.first { $0.id == id })
    }

    private func editRemoveSpot(_ spot: PhotoAdjustments.Spot, isFinal: Bool, actionName: String) {
        guard let index = adjustments.spots.firstIndex(where: { $0.id == spot.id }), let source else { return }
        var spot = spot
        // A filled spot turned into Heal or Clone needs somewhere to copy from.
        if spot.kind != .remove, adjustments.spots[index].kind == .remove, !spot.hasCustomSource {
            spot.source = LightroomDevelopMapper.automaticSource(for: spot.center, radius: spot.radius, imageSize: source.frameSize(adjustments))
        }
        var spots = adjustments.spots
        spots[index] = spot
        retouchChanged(spots, adjustments.redEyes, isFinal: isFinal, actionName: actionName)
        removePanel.showSelected(spot)
    }

    /// A stroke in Remove: more (or less) of the area waiting to be removed, an area to find the object in, or a
    /// spot.
    private func removeStroke(_ stroke: PhotoAdjustments.BrushStroke) {
        guard source != nil else { return }
        switch removePanel.pending {
        case .ready(var area)?:
            area.brush.strokes.append(stroke)
            setPendingRemove(.ready(area))
            return
        case .detecting?:
            return
        case nil:
            break
        }
        var stroke = stroke
        stroke.isErasing = false
        let painted = PhotoAdjustments.RemoveArea(brush: PhotoAdjustments.BrushMask(strokes: [stroke]))
        switch removePanel.mode {
        case .remove where removePanel.detectsObjects:
            detectObject(stroke)
        case .remove:
            addRemoveSpot(painted)
        case .heal, .clone:
            addCopySpot(kind: removePanel.mode.kind, area: painted, at: nil)
        }
    }

    /// A click in Heal or Clone: a round spot the brush's size.
    private func placeRemoveCircle(at point: PhotoAdjustments.UnitPoint) {
        guard removePanel.pending == nil else { return }
        addCopySpot(kind: removePanel.mode.kind, area: nil, at: point)
    }

    private func addRemoveSpot(_ area: PhotoAdjustments.RemoveArea) {
        guard let source, !area.isEmpty else { return }
        var spot = PhotoAdjustments.Spot()
        spot.kind = .remove
        spot.area = area
        spot.seed = UInt64.random(in: 1...UInt64.max)
        spot.usesGenerativeAI = removePanel.usesGenerativeAI
        let size = source.frameSize(adjustments)
        spot.fitCircleToArea(aspect: Double(size.width / max(size.height, 1)))
        spot.source = spot.center
        append(spot, actionName: String(localized: "Remove"))
    }

    private func addCopySpot(kind: PhotoAdjustments.Spot.Kind, area: PhotoAdjustments.RemoveArea?, at point: PhotoAdjustments.UnitPoint?) {
        guard let source else { return }
        let size = source.frameSize(adjustments)
        var spot = PhotoAdjustments.Spot()
        spot.kind = kind
        spot.feather = removePanel.feather
        if let area {
            spot.area = area
            spot.fitCircleToArea(aspect: Double(size.width / max(size.height, 1)))
        } else if let point {
            spot.center = point
            spot.radius = removePanel.brushSize
        }
        spot.source = LightroomDevelopMapper.automaticSource(for: spot.center, radius: spot.radius, imageSize: size)
        append(spot, actionName: String(localized: "Add Spot"))
    }

    private func append(_ spot: PhotoAdjustments.Spot, actionName: String) {
        removeSelectedID = spot.id
        retouchChanged(adjustments.spots + [spot], adjustments.redEyes, isFinal: true, actionName: actionName)
        selectRemoveSpot(spot.id)
    }

    /// Shows an area waiting for Remove (or being looked at by Detect Objects), or none.
    private func setPendingRemove(_ pending: RemovePanelViewController.Pending?, marked: PhotoAdjustments.RemoveArea? = nil) {
        removePanel.showPending(pending)
        switch pending {
        case .ready(let area)?: removeOverlay.pendingArea = area
        case .detecting?: removeOverlay.pendingArea = marked
        case nil: removeOverlay.pendingArea = nil
        }
        removeOverlay.isDetecting = pending == .detecting
        if pending != nil { selectRemoveSpot(nil) }
    }

    /// Detect Objects: the object the stroke went round, found in the background, waits for Remove.
    private func detectObject(_ stroke: PhotoAdjustments.BrushStroke) {
        guard let source else { return }
        let marked = PhotoAdjustments.RemoveArea(brush: PhotoAdjustments.BrushMask(strokes: [stroke]))
        setPendingRemove(.detecting, marked: marked)
        var geometry = PhotoAdjustments()
        geometry.lens = adjustments.lens
        geometry.orientation = adjustments.orientation
        geometry.transform = adjustments.transform
        let url = source.url, isSmartPreview = source.isSmartPreview, photo = displayedPhotoID
        detectionTask?.cancel()
        detectionTask = Task { [weak self] in
            let matte = await Self.detectObject(stroke: stroke, url: url, isSmartPreview: isSmartPreview, geometry: geometry)
            guard let self, !Task.isCancelled, displayedPhotoID == photo, removePanel.pending == .detecting else { return }
            detectionTask = nil
            setPendingRemove(.ready(matte.map { PhotoAdjustments.RemoveArea(object: $0) } ?? marked))
        }
    }

    @concurrent
    nonisolated private static func detectObject(
        stroke: PhotoAdjustments.BrushStroke, url: URL, isSmartPreview: Bool, geometry: PhotoAdjustments
    ) async -> PhotoAdjustments.ObjectMatte? {
        guard let source = isSmartPreview ? DevelopSource(smartPreview: url) : DevelopSource(url: url) else { return nil }
        return ObjectDetector.detect(stroke: stroke, source: source, geometry: geometry)
    }

    /// Remove (or Return): removes the area waiting; `false` when there isn't one.
    @discardableResult
    func commitPendingRemove() -> Bool {
        guard state.developTool == .remove, let pending = removePanel.pending else { return false }
        guard case .ready(let area) = pending else { return true }
        setPendingRemove(nil)
        addRemoveSpot(area)
        return true
    }

    /// Cancel (or Esc): forgets the area waiting; `false` when there isn't one.
    @discardableResult
    func cancelPendingRemove() -> Bool {
        guard removePanel.pending != nil else { return false }
        detectionTask?.cancel()
        detectionTask = nil
        setPendingRemove(nil)
        return true
    }

    private func deleteSelectedRemoveSpot() -> Bool {
        guard let id = removeSelectedID, adjustments.spots.contains(where: { $0.id == id }) else { return false }
        selectRemoveSpot(nil)
        retouchChanged(adjustments.spots.filter { $0.id != id }, adjustments.redEyes, isFinal: true, actionName: String(localized: "Delete Spot"))
        return true
    }

    /// The Remove panel and overlay (for tests).
    var removePanelForTesting: RemovePanelViewController { removePanel }
    var removeOverlayForTesting: RemoveOverlayView { removeOverlay }

    // MARK: - Loupe

    /// The grave accent (`) key: press it to show or hide the loupe, or hold it and click to place
    /// the loupe on a spot.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { (self?.handleHandKey(event) ?? false) || (self?.handleLoupeKey(event) ?? false) }
            return handled ? nil : event
        }
    }

    /// The masks the Masking panel shows.
    var shownMasks: [PhotoAdjustments.LocalAdjustment] { maskPanel.masks }

    /// Whether Space is held for Masking's hand.
    var isMaskHandHeld: Bool { maskOverlay.isHandHeld }

    /// Space held in Masking or Remove: a hand that moves the photo (as in Lightroom), not Toggle Zoom. A tap
    /// without a drag still toggles the zoom.
    func handleHandKey(_ event: NSEvent) -> Bool {
        let spaceKeyCode: UInt16 = 49
        guard event.keyCode == spaceKeyCode, event.window === view.window,
              !((view.window?.firstResponder as? NSText)?.isEditable ?? false)
        else { return false }
        if event.type == .keyUp {
            if removeOverlay.isHandHeld {
                // A tap without a drag still toggles the zoom.
                removeOverlay.isHandHeld = false
                if !removeOverlay.didPanWithHand { state.zoom.toggle() }
                return true
            }
            guard maskOverlay.isHandHeld else { return false }
            maskOverlay.isHandHeld = false
            if !maskOverlay.didPanWithHand { state.zoom.toggle() }
            return true
        }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty else { return false }
        // In Remove, zoomed: the brush's hand. (At fit, Space toggles the zoom as everywhere.)
        if state.developTool == .remove, state.zoom.isZoomed, source != nil {
            if !event.isARepeat, !removeOverlay.isHandHeld { removeOverlay.beginHand() }
            return true
        }
        // In Masking, whatever the mask (or none).
        guard state.developTool == .mask else { return false }
        if !event.isARepeat, !maskOverlay.isHandHeld { maskOverlay.beginHand() }
        return true
    }

    private func handleLoupeKey(_ event: NSEvent) -> Bool {
        let graveKeyCode: UInt16 = 50
        guard event.keyCode == graveKeyCode,
              event.window === view.window,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
              !((view.window?.firstResponder as? NSText)?.isEditable ?? false)
        else { return false }
        if event.type == .keyDown {
            if !event.isARepeat { loupeOverlay.isPlacementKeyDown = true }
        } else {
            // Ignore a key-up without its key-down here, e.g. when ` in Library just opened Develop.
            guard loupeOverlay.isPlacementKeyDown else { return true }
            loupeOverlay.isPlacementKeyDown = false
            if !loupeOverlay.didPlaceDuringKeyHold { state.isLoupeVisible.toggle() }
        }
        return true
    }

    private var displayedPhoto: Photo? {
        displayedPhotoID.flatMap { try? store.viewContext.existingObject(with: $0) as? Photo }
    }

    // MARK: - Editing

    private func adjustmentsChanged(
        _ newValue: PhotoAdjustments, isFinal: Bool, actionName: String, recordsHistory: Bool = true, replacesEverything: Bool = false
    ) {
        // The Adjust panel's copy of the crop may be stale; keep the current one (except on Revert,
        // or when a history step or snapshot replaces the settings).
        var newValue = newValue
        // Any other edit ends the preset's Amount slider (as in Lightroom).
        if !isApplyingPreset { endPresetAmount() }
        endPresetPreview()
        if actionName != String(localized: "Revert to Original"), !replacesEverything { newValue.crop = adjustments.crop }
        let lensChanged = newValue.lens != adjustments.lens
        adjustments = newValue
        refreshDenoiseStatus()
        if state.developTool == .crop { showCrop(newValue.crop) }
        if lensChanged { showLens() }
        metalView.needsDisplay = true
        if state.developTool == .mask { scheduleMaskThumbnails() }
        guard isFinal, let photo = displayedPhoto, photo.adjustments != newValue else { return }
        if recordsHistory { recordHistory(before: photo.adjustments, after: newValue, name: actionName, photo: photo) }
        photo.adjustments = newValue
        photo.editDate = Date()
        store.viewContext.undoManager?.setActionName(actionName)
        store.save()
        if state.developTool == .history { showHistory() }
    }

    // MARK: - Presets

    private func configurePresets() {
        presetsPanel.onApply = { [weak self] preset in self?.applyPreset(preset) }
        presetsPanel.onAmountChange = { [weak self] amount, isFinal in self?.setPresetAmount(amount, isFinal: isFinal) }
        presetsPanel.currentSettings = { [weak self] in self?.currentAdjustments }
        presetsPanel.onHover = { [weak self] preset in self?.previewPreset(preset) }
    }

    // MARK: Hover preview

    /// The settings a preset under the pointer would give the photo: drawn in place of its own, and in
    /// the Navigator, until the pointer leaves (nothing is saved).
    private var presetPreview: PhotoAdjustments?
    private var navigatorPreviewTask: Task<Void, Never>?

    var isPreviewingPreset: Bool { presetPreview != nil }

    /// Color Grading wheels hidden by their eye buttons, the photo's and one mask's: left out of what's drawn, never
    /// saved. Cleared when another photo is shown.
    private var mutedWheels: Set<ColorGradingTab> = []
    private var mutedMaskWheels: (mask: UUID, wheels: Set<ColorGradingTab>)?

    /// The photo's settings as drawn: without any wheels hidden by their eyes.
    private var drawnAdjustments: PhotoAdjustments {
        Self.muting(adjustments, wheels: mutedWheels, maskWheels: mutedMaskWheels)
    }

    /// What the canvas shows: a hover preview in place of the photo's settings, with the same wheels hidden
    /// (RAW-282), since a preview is the committed render with only the hovered setting swapped.
    private var shownAdjustments: PhotoAdjustments {
        presetPreview.map { Self.muting($0, wheels: mutedWheels, maskWheels: mutedMaskWheels) } ?? drawnAdjustments
    }

    static func muting(
        _ adjustments: PhotoAdjustments, wheels: Set<ColorGradingTab>, maskWheels: (mask: UUID, wheels: Set<ColorGradingTab>)?
    ) -> PhotoAdjustments {
        guard !wheels.isEmpty || maskWheels != nil else { return adjustments }
        var muted = adjustments
        muted.color = ColorGradingTab.muting(wheels, in: muted.color)
        if let maskWheels, let index = muted.masks.firstIndex(where: { $0.id == maskWheels.mask }) {
            muted.masks[index].settings.color = ColorGradingTab.muting(maskWheels.wheels, in: muted.masks[index].settings.color)
        }
        return muted
    }

    private func clearMutedWheels() {
        mutedWheels = []
        mutedMaskWheels = nil
        panel.clearMutedWheels()
        maskPanel.clearMutedWheels()
    }

    /// Previews a preset on the photo (`nil` ends the preview).
    func previewPreset(_ preset: DevelopPreset?) {
        guard let preset, let photo = displayedPhoto, presetsPanel.isEditingEnabled else {
            endPresetPreview()
            return
        }
        previewSettings(preset.applied(to: adjustments, isRaw: SupportedImageTypes.isRaw(photo.fileURL), cameraModel: photo.cameraModel,
                                       iso: photo.iso > 0 ? Double(photo.iso) : nil))
    }

    /// Shows `previewed` in place of the photo's settings, here and in the Navigator, without saving
    /// anything (a preset under the pointer, a profile highlighted in the Profile menu); `nil` ends it.
    func previewSettings(_ previewed: PhotoAdjustments?) {
        guard var previewed, displayedPhoto != nil, let source else {
            endPresetPreview()
            return
        }
        // The Adjust panel's copy of the crop may be stale (as in `adjustmentsChanged`); a preview only
        // swaps the looks, so it always shows the photo's current crop.
        previewed.crop = adjustments.crop
        presetPreview = previewed
        metalView.needsDisplay = true
        // The Navigator's copy, small and off the main thread.
        let drawn = Self.muting(previewed, wheels: mutedWheels, maskWheels: mutedMaskWheels)
        let image = source.image(with: drawn, scale: source.scale(toFit: 480, adjustments: drawn))
        navigatorPreviewTask?.cancel()
        navigatorPreviewTask = Task { [weak self] in
            let rendered = await Self.renderNavigatorPreview(.init(image: image))
            guard let self, !Task.isCancelled, presetPreview == previewed else { return }
            state.navigatorPreview = rendered
        }
    }

    private func endPresetPreview() {
        navigatorPreviewTask?.cancel()
        navigatorPreviewTask = nil
        if state.navigatorPreview != nil { state.navigatorPreview = nil }
        guard presetPreview != nil else { return }
        presetPreview = nil
        metalView.needsDisplay = true
    }

    nonisolated struct NavigatorPreviewInput: @unchecked Sendable {
        let image: CIImage
    }

    private nonisolated static let navigatorContext = CIContext(options: [.cacheIntermediates: false])

    @concurrent
    private nonisolated static func renderNavigatorPreview(_ input: NavigatorPreviewInput) async -> CGImage? {
        let extent = input.image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        return LargeStack.run {
            navigatorContext.createCGImage(input.image, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
        }
    }

    /// The Presets panel (for tests).
    var presetsPanelForTesting: PresetsPanelViewController { presetsPanel }
    var aiPanelForTesting: DevelopAIPanelViewController { aiPanel }

    /// Expands the AI section and puts the cursor in its field, for the toolbar's sparkle.
    func focusAI() {
        aiSection?.expand()
        view.layoutSubtreeIfNeeded()
        panel.view.layoutSubtreeIfNeeded()
        aiPanel.view.scrollToVisible(aiPanel.view.bounds)
        aiPanel.focus()
    }
    /// The Adjust and Crop panels, and the settings a hover preview is showing (for tests).
    var adjustmentsPanelForTesting: AdjustmentsPanelViewController { panel }
    var cropPanelForTesting: CropPanelViewController { cropPanel }
    var previewedAdjustmentsForTesting: PhotoAdjustments? { presetPreview }
    var shownAdjustmentsForTesting: PhotoAdjustments { shownAdjustments }

    /// The preset last applied, for its Amount slider: the settings before it and with it at 100%.
    private var presetAmount: (photo: NSManagedObjectID, preset: DevelopPreset, before: PhotoAdjustments, full: PhotoAdjustments)?
    /// Set while the preset or its amount is being applied (so the change doesn't end the slider).
    private var isApplyingPreset = false

    private func endPresetAmount() {
        guard presetAmount != nil else { return }
        presetAmount = nil
        presetsPanel.showAmount(for: nil)
    }

    /// The Amount slider moved: the preset at `amount` (0…2) from the settings before it.
    func setPresetAmount(_ amount: Double, isFinal: Bool) {
        guard let context = presetAmount, context.photo == displayedPhotoID, let source else { return }
        let settings = PresetAmount.settings(before: context.before, full: context.full, amount: amount)
        isApplyingPreset = true
        defer { isApplyingPreset = false }
        panel.display(settings, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
        adjustmentsChanged(settings, isFinal: isFinal, actionName: String(localized: "Preset: \(context.preset.name) \(Int((amount * 100).rounded()))%"))
    }

    /// The settings shown (including edits not saved yet, such as a slider being dragged).
    var currentAdjustments: PhotoAdjustments? { displayedPhoto == nil ? nil : adjustments }

    /// Applies a preset to the photo, as one undoable edit and history step named after it.
    func applyPreset(_ preset: DevelopPreset) {
        guard let photo = displayedPhoto, let source else { return }
        let before = adjustments
        let applied = preset.applied(to: before, isRaw: SupportedImageTypes.isRaw(photo.fileURL), cameraModel: photo.cameraModel,
                                     iso: photo.iso > 0 ? Double(photo.iso) : nil)
        guard applied != before else { return }
        isApplyingPreset = true
        defer { isApplyingPreset = false }
        panel.display(applied, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
        adjustmentsChanged(applied, isFinal: true, actionName: String(localized: "Preset: \(preset.name)"))
        if preset.supportsAmount, let id = displayedPhotoID {
            presetAmount = (id, preset, before, applied)
            presetsPanel.showAmount(for: preset.name, amount: 1)
        } else {
            endPresetAmount()
        }
    }

    // MARK: - History and snapshots

    private func configureHistory() {
        historyPanel.onSelectStep = { [weak self] id in self?.applyHistoryStep(id) }
        historyPanel.onSelectSnapshot = { [weak self] id in self?.applySnapshot(id) }
        historyPanel.onCreateSnapshot = { [weak self] in self?.createSnapshot() }
        historyPanel.onUpdateSnapshot = { [weak self] id in self?.updateSnapshot(id) }
        historyPanel.onDeleteSnapshot = { [weak self] id in self?.deleteSnapshot(id) }
        historyPanel.onRenameSnapshot = { [weak self] id, name in self?.renameSnapshot(id, to: name) }
        historyPanel.onClearHistory = { [weak self] in self?.clearHistory() }
    }

    /// Adds the step for an edit: the starting point first if the photo has no history yet, and going
    /// forward from a step the photo was taken back to drops the steps after it.
    private func recordHistory(before: PhotoAdjustments, after: PhotoAdjustments, name: String, photo: Photo) {
        if photo.historySteps.isEmpty { DevelopHistory.record(before, name: String(localized: "Original"), for: photo) }
        let cursor = historyCursor.flatMap { id in photo.historySteps.first { $0.id == id } }
        DevelopHistory.record(after, name: name, for: photo, after: cursor)
        historyCursor = nil
    }

    /// Lists the photo's history and snapshots in the panel.
    func showHistory() {
        historyPanel.isEditingEnabled = source != nil
        guard let photo = displayedPhoto else {
            historyPanel.display(steps: [], current: nil, snapshots: [])
            return
        }
        let steps = DevelopHistory.steps(for: photo)
        historyPanel.display(
            steps: steps.map { .init(id: $0.id, name: $0.name, date: $0.date) },
            current: historyCursor ?? steps.last?.id,
            snapshots: DevelopHistory.snapshots(for: photo).map { .init(id: $0.id, name: $0.name) })
    }

    private func applyHistoryStep(_ id: UUID) {
        guard let photo = displayedPhoto, let step = photo.historySteps.first(where: { $0.id == id }),
              let stored = DevelopHistory.adjustments(of: step) else { return }
        historyCursor = id
        if let source { panel.display(stored, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw) }
        adjustmentsChanged(stored, isFinal: true, actionName: String(localized: "History: \(step.name)"), recordsHistory: false, replacesEverything: true)
        showHistory()
    }

    private func applySnapshot(_ id: UUID) {
        guard let photo = displayedPhoto, let snapshot = photo.snapshots.first(where: { $0.id == id }),
              let stored = DevelopHistory.adjustments(of: snapshot) else { return }
        if let source { panel.display(stored, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw) }
        adjustmentsChanged(stored, isFinal: true, actionName: String(localized: "Snapshot: \(snapshot.name)"), replacesEverything: true)
        showHistory()
    }

    /// ⌘N in Develop: saves the current settings as a snapshot named after the time.
    func createSnapshot() {
        guard let photo = displayedPhoto, source != nil else { return }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let name = String(localized: "Snapshot \(DevelopHistory.snapshots(for: photo).count + 1) – \(formatter.string(from: Date()))")
        DevelopHistory.createSnapshot(named: name, adjustments: adjustments, for: photo)
        store.viewContext.undoManager?.setActionName(String(localized: "Create Snapshot"))
        store.save()
        if state.developTool != .history { state.developTool = .history } else { showHistory() }
    }

    private func updateSnapshot(_ id: UUID) {
        guard let photo = displayedPhoto, let snapshot = photo.snapshots.first(where: { $0.id == id }) else { return }
        snapshot.data = DevelopHistory.store(adjustments)
        snapshot.lightroomData = nil
        snapshot.date = Date()
        store.viewContext.undoManager?.setActionName(String(localized: "Update Snapshot"))
        store.save()
        showHistory()
    }

    private func deleteSnapshot(_ id: UUID) {
        guard let photo = displayedPhoto, let snapshot = photo.snapshots.first(where: { $0.id == id }) else { return }
        store.viewContext.delete(snapshot)
        store.viewContext.undoManager?.setActionName(String(localized: "Delete Snapshot"))
        store.save()
        showHistory()
    }

    private func renameSnapshot(_ id: UUID, to name: String) {
        guard let photo = displayedPhoto, let snapshot = photo.snapshots.first(where: { $0.id == id }) else { return }
        snapshot.name = name
        store.viewContext.undoManager?.setActionName(String(localized: "Rename Snapshot"))
        store.save()
        showHistory()
    }

    private func clearHistory() {
        guard let photo = displayedPhoto else { return }
        DevelopHistory.clearHistory(for: photo)
        historyCursor = nil
        store.viewContext.undoManager?.setActionName(String(localized: "Clear History"))
        store.save()
        showHistory()
    }

    // MARK: - Reference View

    private func updateReferenceView() {
        let reference = state.referenceView
        let isOpen = reference != nil
        if isOpen == referencePane.isHidden {
            // Off before on, so the two never conflict.
            if isOpen {
                NSLayoutConstraint.deactivate([canvasTop, canvasLeading])
                NSLayoutConstraint.activate(referenceConstraints)
            } else {
                NSLayoutConstraint.deactivate(referenceConstraints)
                NSLayoutConstraint.activate([canvasTop, canvasLeading])
            }
            referencePane.isHidden = !isOpen
            activeLabel.isHidden = !isOpen
            previewContainer.acceptsPhotos = isOpen
            metalView.needsDisplay = true
        }
        referencePane.show(reference?.photoID)
    }

    private func dropped(_ id: NSManagedObjectID, at point: CGPoint) {
        if point.x < previewContainer.bounds.midX {
            state.referenceView?.photoID = id
            // Pressing on the filmstrip selected the dragged photo; the Active photo stays what it was.
            if let before = state.selectionBeforeDrag, !before.isEmpty { state.selectedPhotoIDs = before }
        } else {
            state.selectedPhotoIDs = [id]
        }
        state.selectionBeforeDrag = nil
    }

    /// Picks up changes made elsewhere, such as undo, for the photo being shown.
    @objc private func contextObjectsDidChange(_ notification: Notification) {
        // The Reference photo was removed from the catalog.
        let deleted = notification.userInfo?[NSDeletedObjectsKey] as? Set<NSManagedObject> ?? []
        if let id = state.referenceView?.photoID, deleted.contains(where: { $0.objectID == id }) {
            state.referenceView?.photoID = nil
        }
        guard let photo = displayedPhoto else { return }
        let updated = notification.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? []
        let refreshed = notification.userInfo?[NSRefreshedObjectsKey] as? Set<NSManagedObject> ?? []
        guard updated.contains(photo) || refreshed.contains(photo) else { return }
        let stored = photo.adjustments
        guard stored != adjustments, let source else { return }
        adjustments = stored
        panel.display(stored, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
        if state.developTool == .crop { showCrop(stored.crop) }
        showLens()
        // The masks and spots too, or their panels would show (and their next edit put back) what was undone.
        showMasks()
        showRetouch()
        showRemove()
        metalView.needsDisplay = true
    }

    // MARK: - Loading

    /// Reads the shown photo's focus points while Show Focus Points is on (RAW-308).
    private func loadFocusPoints() {
        focusTask?.cancel()
        focusOverlay.focusPoints = nil
        focusOverlay.noPointRecorded = false
        guard state.showsFocusPoints, let photo = displayedPhoto, !photo.isVideo else { return }
        let url = photo.fileURL
        let fileOrientation = Int(photo.orientation)
        let id = displayedPhotoID
        focusTask = Task { [weak self] in
            let points = await FocusPointsCache.shared.points(for: url)
            guard let self, !Task.isCancelled, displayedPhotoID == id else { return }
            focusOverlay.focusPoints = points.map { ($0, fileOrientation) }
            focusOverlay.noPointRecorded = FocusPointsNoteView.applies(to: points, url: url)
        }
    }

    private func loadSelectedPhoto() {
        guard let id = state.selectedPhotoIDs.first,
              let photo = try? store.viewContext.existingObject(with: id) as? Photo else {
            endPresetPreview()
            displayedPhotoID = nil
            presetsPanel.photo = nil
            source = nil
            endComparison()
            loadFocusPoints()
            loupeSource = nil
            placeholder = nil
            panel.isEditingEnabled = false
            presetsPanel.isEditingEnabled = false
            aiPanel.photoID = nil
            panel.display(PhotoAdjustments(), asShotWhiteBalance: (6500, 0))
            panel.denoiseStatus = nil
            panel.superResolutionView.status = nil
            lensContext = nil
            lensPanel.isEditingEnabled = false
            lensPanel.display(.init(), status: .unavailable, catalog: LensCatalog())
            lightingPanel.isEditingEnabled = false
            clearLightingStatus()
            endFringePicking()
            closeColorWells()
            histogramView.isEditingEnabled = false
            showHistogram(nil)
            histogramView.vectorscope = nil
            histogramInput = nil
            readPointerColor()
            histogramView.shootingInfo = ShootingInfo()
            histogramView.sourceStatus = nil
            histogramKey = nil
            show(message: String(localized: "Select a photo in the Library to develop it."))
            infoLabel.stringValue = ""
            return
        }
        guard id != displayedPhotoID else { return }
        if state.developTool == .crop { commitCrop() }
        endPresetAmount()
        endPresetPreview()
        clearMutedWheels()
        closeColorWells()
        displayedPhotoID = id
        aiPanel.photoID = photo.id
        loadFocusPoints()
        historyCursor = nil
        _ = cancelPendingRemove()
        removeSelectedID = nil
        source = nil
        loupeSource = nil
        endComparison()
        placeholder = (store.standardPreviews.cachedImage(for: photo.id) ?? store.thumbnails.cachedImage(for: photo.id))
            .map { CIImage(cgImage: $0) }
        adjustments = photo.adjustments
        if state.developTool == .crop {
            cropSessionStart = adjustments.crop
            showCrop(adjustments.crop)
        }
        panel.isEditingEnabled = false
        presetsPanel.isEditingEnabled = false
        histogramView.isEditingEnabled = false
        showHistogram(nil)
        histogramView.vectorscope = nil
        histogramInput = nil
        readPointerColor()
        histogramView.shootingInfo = ShootingInfo()
        histogramView.sourceStatus = store.sourceStatus(of: photo)
        histogramKey = nil
        endFringePicking()
        lensContext = nil
        lensPanel.isEditingEnabled = false
        lightingPanel.isEditingEnabled = false
        clearLightingStatus()
        showLens()
        panel.cameraModel = photo.cameraModel
        loadSuperResolutionStatus()
        presetsPanel.photo = .init(cameraModel: photo.cameraModel)
        presetsPanel.photo?.isHDR = adjustments.hdr.isEnabled
        infoLabel.stringValue = [
            photo.fileName,
            [photo.cameraMake, photo.cameraModel].compactMap { $0 }.joined(separator: " "),
            photo.lensModel ?? "",
            photo.pixelWidth > 0 ? "\(photo.pixelWidth) × \(photo.pixelHeight)" : "",
        ].filter { !$0.isEmpty }.joined(separator: "  ·  ")

        let url = photo.fileURL
        let location = store.sourceLocation(of: photo)
        loadTask?.cancel()
        // Videos are shown and played in the Library; there is nothing to develop.
        if photo.isVideo {
            spinner.stopAnimation(nil)
            show(message: String(localized: "“\(photo.fileName)” is a video. Videos can’t be edited; play it in the Library."))
            return
        }
        show(message: nil)
        spinner.startAnimation(nil)
        let thumbnails = store.thumbnails
        let previews = store.standardPreviews
        let uuid = photo.id
        let showsPreview = previews.isCurrent(uuid) && previews.cachedImage(for: uuid) == nil
        let isHDR = adjustments.hdr.isEnabled
        loadTask = Task { [weak self] in
            let info = await Self.readShootingInfo(location)
            if self?.displayedPhotoID == id { self?.histogramView.shootingInfo = info }
            if self?.placeholder == nil, let thumbnail = await thumbnails.image(for: uuid) {
                guard let self, displayedPhotoID == id, source == nil else { return }
                placeholder = CIImage(cgImage: thumbnail)
                metalView.needsDisplay = true
            }
            // The Standard preview, a larger rendering, until the photo is decoded (RAW-84).
            if showsPreview, let preview = await previews.image(for: uuid) {
                guard let self, displayedPhotoID == id, source == nil else { return }
                placeholder = CIImage(cgImage: preview)
                metalView.needsDisplay = true
            }
            let loaded = await Self.loadSource(location, preparingHDR: isHDR)
            guard let self, !Task.isCancelled, displayedPhotoID == id else { return }
            spinner.stopAnimation(nil)
            guard let source = loaded?.source else {
                if await Self.fileIsMissing(url) {
                    show(message: String(localized: "The file “\(url.lastPathComponent)” could not be found."), canLocate: true)
                } else {
                    show(message: String(localized: "Unable to open \(url.lastPathComponent)."))
                }
                return
            }
            self.source = source
            panel.display(adjustments, asShotWhiteBalance: source.asShotWhiteBalance, isRaw: source.isRaw)
            refreshDenoiseStatus()
            panel.isEditingEnabled = true
            presetsPanel.isEditingEnabled = true
            histogramView.isEditingEnabled = true
            lensPanel.isEditingEnabled = true
            lightingPanel.isEditingEnabled = true
            refreshLightingStatus()
            if state.developTool == .adjust { loadLensContext() }
            if state.developTool == .remove { showRemove() }
            // Masking open before the photo loaded (as when the app opens in it): its controls, and whether what the
            // masks need has been found (a render off the main thread may have found it without saying so).
            if state.developTool == .mask { showMasks() }
            metalView.needsDisplay = true
            loadComparison(for: id)

            // The loupe's full-resolution decoder isn't needed to show the photo; load it after.
            // Measured for HDR on the way, so switching it on is quick.
            let loupe = await Self.loadSource(location, preparingHDR: true)
            guard displayedPhotoID == id else { return }
            loupeSource = loupe?.source
            if let loupeSource { source.takeHDRData(from: loupeSource) }
            placeholder = nil
            metalView.needsDisplay = true
        }
    }

    /// The defaults key listing the Super Resolution results whose comparison has been shown once.
    static let comparisonShownKey = "superResolutionComparisonShown"

    /// What the Super Resolution section says about the photo, less what changes while it's shown.
    private func loadSuperResolutionStatus() {
        guard let id = displayedPhotoID, let photo = try? store.viewContext.existingObject(with: id) as? Photo, !photo.isVideo,
              let job = PhotoEditing(store: store).enhanceJobs([id]).first
        else {
            panel.superResolutionView.status = nil
            return
        }
        var status = SuperResolutionPanelStatus(name: job.url.lastPathComponent, width: job.width, height: job.height, problem: job.problem)
        if case .alreadyEnhanced = job.problem { status.isResult = true }
        panel.superResolutionView.status = status
        updateSuperResolutionStatus()
    }

    /// The parts of the section that change: the model's download, a running Enhance and the comparison.
    private func updateSuperResolutionStatus() {
        guard var status = panel.superResolutionView.status else { return }
        status.model = SuperResolutionModel.shared.state
        status.progress = state.mergeKind == .superResolution
            ? state.mergeStatus.map { Double($0.completed) / Double(max($0.total, 1)) } : nil
        status.isBusy = state.mergeStatus != nil
        status.hasOriginal = comparison != nil
        status.isComparing = state.beforeAfter == .original
        panel.superResolutionView.status = status
    }

    private func endComparison() {
        comparisonTask?.cancel()
        comparison = nil
        comparisonDivider = 0.5
        if state.beforeAfter == .original { state.beforeAfter = nil }
    }

    /// Opens the original of the Super Resolution result `id`, if it's one and the original is there. The first time a
    /// result is opened, the two are shown with the line between them.
    private func loadComparison(for id: NSManagedObjectID) {
        guard let photo = try? store.viewContext.existingObject(with: id) as? Photo, let sourceID = photo.enhancedSourceID else { return }
        let request = NSFetchRequest<Photo>(entityName: "Photo")
        request.predicate = NSPredicate(format: "id == %@", sourceID as CVarArg)
        request.fetchLimit = 1
        guard let original = try? store.viewContext.fetch(request).first else { return }
        let location = PhotoSourceLocation(original: original.fileURL)
        let adjustments = original.adjustments, uuid = photo.id.uuidString
        comparisonTask = Task { [weak self] in
            let loaded = await Self.loadSource(location)
            guard let self, !Task.isCancelled, displayedPhotoID == id, let original = loaded?.source else { return }
            comparison = (original, adjustments)
            updateSuperResolutionStatus()
            var shown = Defaults.store.stringArray(forKey: Self.comparisonShownKey) ?? []
            if !shown.contains(uuid), ![.crop, .mask, .remove, .retouch].contains(state.developTool) {
                shown.append(uuid)
                Defaults.store.set(shown, forKey: Self.comparisonShownKey)
                state.beforeAfter = .original
            }
            metalView.needsDisplay = true
        }
    }

    /// Carries a decoded source from the loading task to the main actor, which uses it exclusively.
    nonisolated private struct LoadedSource: @unchecked Sendable {
        let source: DevelopSource
    }

    /// From the original, or the Smart Preview (which keeps its EXIF) when the original is missing.
    @concurrent
    nonisolated private static func readShootingInfo(_ location: PhotoSourceLocation) async -> ShootingInfo {
        if !FileManager.default.isReadableFile(atPath: location.original.path(percentEncoded: false)),
           let smartPreview = location.smartPreview {
            return ShootingInfo.read(from: smartPreview)
        }
        return ShootingInfo.read(from: location.original)
    }

    /// The original, or its Smart Preview when the original can't be read. `preparingHDR` measures what HDR needs too.
    @concurrent
    nonisolated private static func loadSource(_ location: PhotoSourceLocation, preparingHDR: Bool = false) async -> LoadedSource? {
        let isReadable = FileManager.default.isReadableFile(atPath: location.original.path(percentEncoded: false))
        guard let source = (isReadable ? DevelopSource(url: location.original) : nil)
            ?? location.smartPreview.flatMap({ DevelopSource(smartPreview: $0) }) else { return nil }
        if preparingHDR { LargeStack.run { source.prepareHDR() } }
        return LoadedSource(source: source)
    }

    @concurrent
    nonisolated private static func fileIsMissing(_ url: URL) async -> Bool {
        !FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func show(message: String?, canLocate: Bool = false) {
        messageLabel.stringValue = message ?? ""
        messageLabel.isHidden = message == nil
        locateButton.isHidden = !canLocate
        metalView.needsDisplay = true
    }

    // MARK: - Zoom

    private func configureZoom() {
        zoomClickView.isActive = { [weak self] in
            guard let self, source != nil else { return false }
            // Crop, Masking and Spot Removal use clicks on the photo themselves.
            return [.adjust, .lighting, .history].contains(state.developTool)
        }
        zoomClickView.isZoomed = { [weak self] in self?.state.zoom.isZoomed ?? false }
        zoomClickView.onClick = { [weak self] point in
            guard let self else { return }
            var zoom = state.zoom
            // Side by side, a click on the before zooms to the same spot as one on the after.
            let imageRect: CGRect? = if case .sideBySide(let before, _)? = beforeAfterOverlay.arrangement, before.contains(point) {
                before
            } else {
                geometry?.imageRect
            }
            zoom.toggle(at: imageRect.map { imageRect in
                CGPoint(
                    x: ((point.x - imageRect.minX) / max(imageRect.width, 1)).clamped(to: 0...1),
                    y: ((point.y - imageRect.minY) / max(imageRect.height, 1)).clamped(to: 0...1)
                )
            })
            state.zoom = zoom
        }
        zoomClickView.onPan = { [weak self] delta in self?.pan(by: delta) }
        // Spot Removal takes clicks on the photo itself, but a zoomed photo still pans.
        retouchOverlay.isZoomed = { [weak self] in self?.state.zoom.isZoomed ?? false }
        retouchOverlay.onPan = { [weak self] delta in self?.pan(by: delta) }
        // So does the brush, with Space held, and Remove's.
        maskOverlay.onPan = { [weak self] delta in self?.pan(by: delta) }
        maskOverlay.isZoomed = { [weak self] in self?.state.zoom.isZoomed ?? false }
        maskOverlay.onScrubZoom = { [weak self] start, distance, isFinal in self?.scrubZoom(from: start, by: distance, isFinal: isFinal) }
        removeOverlay.onPan = { [weak self] delta in self?.pan(by: delta) }
    }

    /// ⌘⇧-dragging in Masking (Lightroom's scrubby zoom): right zooms in and left out, continuously, keeping the
    /// photo under where the drag began (`start`, view points) in place.
    private func scrubZoom(from start: CGPoint, by distance: CGFloat, isFinal: Bool) {
        guard let placed = lastPlacement, placed.rect.width > 0, placed.rect.height > 0, placed.imageSize.width > 0 else { return }
        if scrubStart == nil {
            let anchor = CGPoint(x: start.x * placed.backingScale, y: start.y * placed.backingScale)
            let photoPoint = CGPoint(x: ((anchor.x - placed.rect.minX) / placed.rect.width).clamped(to: 0...1),
                                     y: ((anchor.y - placed.rect.minY) / placed.rect.height).clamped(to: 0...1))
            scrubStart = (Double(placed.rect.width / placed.imageSize.width), photoPoint, anchor)
        }
        guard let begun = scrubStart else { return }
        if isFinal { scrubStart = nil }
        state.zoom = state.zoom.scrubbed(by: distance, from: begun.scale, photoPoint: begun.photoPoint, anchor: begun.anchor,
                                         imageSize: placed.imageSize, pane: placed.pane)
    }

    /// Pans the zoomed photo by a drag of this many points.
    private func pan(by delta: CGVector) {
        guard let drawn = zoomedDraw else { return }
        var viewport = drawn.viewport
        viewport.pan(
            by: CGVector(dx: delta.dx * drawn.backingScale, dy: delta.dy * drawn.backingScale),
            imageSize: drawn.imageSize, paneBounds: drawn.pane, backingScale: 1
        )
        state.zoom.center = viewport.center
    }

    /// The viewport (in drawable pixels) for Fill or a zoom ratio; `nil` when the photo just fits.
    private func zoomViewport(imageSize: CGSize, pane: CGRect) -> CompareViewport? {
        let zoom = state.zoom
        guard zoom.isZoomed || zoom.fit == .fill else { return nil }
        var viewport = CompareViewport(zoom: zoom.scale(imageSize: imageSize, paneSize: pane.size), center: zoom.center)
        viewport.clampCenter(imageSize: imageSize, paneBounds: pane, backingScale: 1)
        return viewport
    }

    /// Tells the Navigator which part of the photo shows (`region` in full-resolution pixels).
    private func publishZoomVisibleRect(_ region: CGRect?, of size: CGSize) {
        guard state.mode == .develop, size.width > 0, size.height > 0 else { return }
        state.zoomVisibleRect = region.map {
            CGRect(x: $0.minX / size.width, y: $0.minY / size.height, width: $0.width / size.width, height: $0.height / size.height)
        }
    }

    /// A rect in drawable pixels, in points.
    private func points(_ rect: CGRect, _ backingScale: CGFloat) -> CGRect {
        rect.isNull ? .zero : CGRect(x: rect.minX / backingScale, y: rect.minY / backingScale, width: rect.width / backingScale, height: rect.height / backingScale)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // The side panels slide (or the window resizes) a frame at a time: redraw each one at the
        // scale already rendered, then sharp once the size has settled.
        scaleHold.isResizing = true
        resizeSettle?.cancel()
        let settle = DispatchWorkItem { [weak self] in
            guard let self else { return }
            scaleHold.isResizing = false
            metalView.needsDisplay = true
        }
        resizeSettle = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resizeSettleDelay, execute: settle)
        view.needsDisplay = true
    }

    /// How long the canvas size must stay put before the preview renders at its new scale.
    static let resizeSettleDelay: TimeInterval = 0.15

    func draw(in view: MTKView) {
        let range = previewRange(shownAdjustments)
        setCanvasHDR(range == .high)
        guard let drawable = view.currentDrawable, let commandQueue, let ciContext else { return }
        if range == .high { histogramView.displayHeadroom = displayHeadroom }

        let bounds = CGRect(origin: .zero, size: view.drawableSize)
        let matte = CIColor(cgColor: previewContainer.resolvedMatte)
        var output = CIImage(color: matte).cropped(to: bounds)
        var newGeometry: PreviewGeometry?
        var newArrangement: BeforeAfterOverlayView.Arrangement?
        var previewImage: (image: CIImage, scale: CGFloat)?
        /// The settings the loupe magnifies: the before's in Before Only.
        var loupeAdjustments = shownAdjustments
        if source == nil, let placeholder, !placeholder.extent.isEmpty {
            // Fill the same rect the decoded photo will, so the swap is seamless.
            let extent = placeholder.extent
            let fit = min(bounds.width / extent.width, bounds.height / extent.height)
            let scaled = placeholder
                .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .transformed(by: CGAffineTransform(scaleX: fit, y: fit))
            output = scaled.transformed(by: CGAffineTransform(
                translationX: ((bounds.width - scaled.extent.width) / 2).rounded(),
                y: ((bounds.height - scaled.extent.height) / 2).rounded()
            )).composited(over: output)
        }
        // Until the photo decodes, there's no frame to place focus points on.
        if source == nil { focusOverlay.isHidden = true }
        if let source {
            // Render at display resolution: RAW decoding at a reduced scale keeps slider drags live.
            let cropping = state.developTool == .crop
            // Masks and spots are placed on the whole frame, but shown on the photo as cropped (RAW-202): their
            // overlays map through the crop and its straightening.
            let masking = [.mask, .remove, .retouch].contains(state.developTool)
            // Not over the whole frame in Crop, nor over two photos in Before/After.
            let showsFocusPoints = state.showsFocusPoints && !cropping && (masking || state.beforeAfter == nil)
            focusOverlay.isHidden = !showsFocusPoints
            // A preset under the pointer in the Presets panel is previewed.
            let shownAdjustments = self.shownAdjustments
            // How far HDR goes follows the photo and its edits.
            let hdrStops = source.hdrStops(for: shownAdjustments)
            if let hdrStops {
                panel.hdrStops = hdrStops
                maskPanel.hdrStops = hdrStops
            }
            // A cropped photo renders at the size it's shown; the crop tool shows the whole frame.
            let wantedScale = cropping
                ? source.scale(toFit: max(bounds.width, bounds.height))
                : source.scale(toFit: max(bounds.width, bounds.height), adjustments: shownAdjustments)
            // While the canvas changes size, the scale already rendered (RAW-254).
            let previewScale = scaleHold.scale(for: wantedScale, source: ObjectIdentifier(source))
            // View ▸ Before/After (not in the tools that show the photo their own way).
            let beforeAfter = cropping || masking ? nil : state.beforeAfter
            let beforeAdjustments = shownAdjustments.before
            // The photo at `scale` from `source`: as edited, before the edits, or split between them.
            func photo(from source: DevelopSource, scale: CGFloat, showing content: BeforeAfterContent) -> CIImage {
                if content == .original, let comparison = self.comparison {
                    // The original at twice the scale has as many pixels as the result at this one.
                    var settings = shownAdjustments
                    if !settings.whiteBalance.isActive { settings.whiteBalance = comparison.adjustments.whiteBalance }
                    settings.denoise = comparison.adjustments.denoise
                    settings.lens.enableProfileCorrections = comparison.adjustments.lens.enableProfileCorrections
                    let enlargement = source.nativeSize.width / max(comparison.source.nativeSize.width, 1)
                    return comparison.source.image(with: settings, scale: scale * enlargement,
                                                   geometry: cropping ? .straightenedOnly : .cropped, dynamicRange: range)
                }
                let after = source.image(with: shownAdjustments, scale: scale, geometry: cropping ? .straightenedOnly : .cropped,
                                         dynamicRange: range)
                guard content != .after else { return after }
                if content == .standard {
                    let stops = hdrStops ?? 0
                    return HDRRenderer.standardRendition(after, shownAdjustments.hdr, stops: min(shownAdjustments.hdr.limit ?? stops, stops))
                }
                return content.compose(before: source.image(with: beforeAdjustments, scale: scale, geometry: .cropped), after: after)
            }
            let comparison = beforeAfter == .original ? comparison : nil
            // SDR Rendition ▸ Compare HDR and SDR; a Before/After view shows in its place.
            let comparesRenditions = panel.comparesRenditions && range == .high && !cropping && !masking && beforeAfter == nil
            let content: BeforeAfterContent = switch beforeAfter {
            case .beforeOnly?: .before
            case .split?: .split
            default: .after
            }
            let afterImage = photo(from: source, scale: previewScale, showing: .after)
            let image = content == .after ? afterImage : photo(from: source, scale: previewScale, showing: content)
            if !cropping { previewImage = (beforeAfter?.isSideBySide == true ? afterImage : image, previewScale) }
            if content == .before { loupeAdjustments = beforeAdjustments }
            if !image.extent.isEmpty, !image.extent.isInfinite {
                // The histogram is always the edited photo's.
                requestHistogram(for: afterImage, adjustments: shownAdjustments, cropping: cropping, hdrStops: range == .high ? hdrStops : nil)
                // The sharpen-mask preview or clipping warnings, and the selected mask in red while masking.
                func decorate(_ image: CIImage, scale: CGFloat) -> CIImage {
                    if let clippingZone {
                        return HDRRenderer.clipping(image, shadows: clippingZone.isDark,
                                                    displayHeadroom: range == .high ? histogramView.displayHeadroom : nil)
                    }
                    var shown = showsSharpenMask
                        ? SharpenRenderer.maskPreview(for: image, masking: adjustments.sharpen.masking, scale: scale)
                        : ClippingOverlay.apply(to: range == .high && panel.visualizesHDR ? HDRRenderer.visualize(image) : image,
                                                shadows: clippingDisplay.shadows, highlights: clippingDisplay.highlights,
                                                headroom: range == .high ? histogramView.displayHeadroom : 0)
                    // Masks are placed on the whole frame: made over it, then straightened and cropped as the photo is.
                    let frameSize = source.frameSize(adjustments)
                    let frameExtent = CGRect(x: 0, y: 0, width: frameSize.width * scale, height: frameSize.height * scale)
                    let selectedMask = masking ? adjustments.masks.first(where: { $0.id == maskPanel.selectedID }) : nil
                    // What the selected mask needs found in the photo (as found so far), and the photo masks measure.
                    var sources = LocalAdjustmentRenderer.Sources()
                    if let selectedMask, showsMaskOverlay || showsMaskMap {
                        sources = source.subjectMattes.maskSources(for: source, adjustments: adjustments, needs: selectedMask.needs, waiting: false)
                        if selectedMask.needs.contains(.pixels) { sources.photo = source.maskedImage(with: adjustments, scale: scale) }
                    }
                    // Show Luminance Map / Show Depth Map: the map in place of the photo.
                    if showsMaskMap, let shape = selectedMask?.components.first?.shape, shape.isLevelRange {
                        let map: CIImage? = switch shape {
                        case .luminanceRange: sources.photo.flatMap(RangeMaskRenderer.luminanceMap)
                        case .depthRange(let depth): (depth.usesDeviceDepth ? sources.deviceDepth ?? sources.depth : sources.depth)
                        default: nil
                        }
                        if let map {
                            let extent = map.extent
                            let placed = map
                                .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                                .transformed(by: CGAffineTransform(scaleX: frameExtent.width / extent.width, y: frameExtent.height / extent.height))
                                .cropped(to: frameExtent)
                                // Levels as they read on screen (L* is already perceptual): 0.5 shows as middle gray.
                                .applyingFilter("CISRGBToneCurveToLinear")
                            shown = CropRenderer.apply(shownAdjustments.crop, to: placed, frame: frameExtent, rendering: .cropped)
                                .cropped(to: image.extent)
                        }
                    }
                    if let selected = selectedMask, showsMaskOverlay || showsMaskMap,
                       let frameMask = LocalAdjustmentRenderer.mask(for: selected, extent: frameExtent, sources: sources) {
                        let mask = CropRenderer.apply(shownAdjustments.crop, to: frameMask, frame: frameExtent, rendering: .cropped)
                        // The selected mask in red, half strength.
                        let half = mask.applyingFilter("CIColorMatrix", parameters: [
                            "inputRVector": CIVector(x: 0.5, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.5, y: 0, z: 0, w: 0),
                            "inputBVector": CIVector(x: 0.5, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                        ])
                        let red = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.1)).cropped(to: image.extent)
                        let blend = CIFilter.blendWithMask()
                        blend.inputImage = red
                        blend.backgroundImage = shown
                        blend.maskImage = half
                        shown = blend.outputImage?.cropped(to: image.extent) ?? shown
                    }
                    return shown
                }
                let backingScale = view.bounds.width > 0 ? bounds.width / view.bounds.width : 2
                // Full-resolution size of what's shown.
                let fullSize = CGSize(width: image.extent.width / previewScale, height: image.extent.height / previewScale)
                // Draws `preview` (the photo showing `content`) in `pane`, fitted or at the zoom, and returns where.
                func place(_ preview: CIImage, showing content: BeforeAfterContent, in pane: CGRect) -> CGRect {
                    if !cropping, let viewport = zoomViewport(imageSize: fullSize, pane: pane) {
                        // Fill or a zoom ratio (the crop tool always shows the whole frame).
                        let rect = viewport.imageRect(imageSize: fullSize, paneBounds: pane, backingScale: 1)
                        // Past the screen-sized preview's detail, render from the full-resolution decoder; Core
                        // Image only computes the part that ends up on screen.
                        var detail = (image: preview, scale: previewScale)
                        let detailScale = CGFloat(min(viewport.zoom, 1))
                        if detailScale > previewScale * 1.01 {
                            detail = (photo(from: loupeSource ?? source, scale: detailScale, showing: content), detailScale)
                        }
                        let extent = detail.image.extent
                        let placed = decorate(detail.image, scale: detail.scale)
                            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                            .transformed(by: CGAffineTransform(scaleX: rect.width / extent.width, y: rect.height / extent.height))
                            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
                            .cropped(to: pane)
                        output = placed.composited(over: output)
                        zoomedDraw = (viewport, fullSize, pane, backingScale)
                        lastPlacement = (fullSize, rect, pane, backingScale)
                        publishZoomVisibleRect(viewport.visibleImageRegion(imageSize: fullSize, paneBounds: pane, backingScale: 1), of: fullSize)
                        return rect
                    }
                    let shown = decorate(preview, scale: previewScale)
                    // Up to the size it would be at the scale asked for: a held, smaller render is enlarged
                    // to follow the canvas as it grows.
                    let fit = min(pane.width / preview.extent.width, pane.height / preview.extent.height, wantedScale / previewScale)
                    let scaled = shown
                        .transformed(by: CGAffineTransform(translationX: -preview.extent.minX, y: -preview.extent.minY))
                        .transformed(by: CGAffineTransform(scaleX: fit, y: fit))
                    let offset = CGAffineTransform(
                        translationX: pane.minX + ((pane.width - scaled.extent.width) / 2).rounded(),
                        y: pane.minY + ((pane.height - scaled.extent.height) / 2).rounded()
                    )
                    let placed = scaled.transformed(by: offset)
                    output = placed.composited(over: output)
                    zoomedDraw = nil
                    lastPlacement = (fullSize, placed.extent, pane, backingScale)
                    publishZoomVisibleRect(nil, of: fullSize)
                    return placed.extent
                }
                let rect: CGRect
                // Left/Right and Top/Bottom: the before in one pane and the after in the other, zoomed alike.
                // The after goes last, so panning and the Navigator follow it.
                if let panes = beforeAfter?.panes(in: bounds, gap: (8 * backingScale).rounded()) {
                    let before = place(photo(from: source, scale: previewScale, showing: .before), showing: .before, in: panes.before)
                    rect = place(afterImage, showing: .after, in: panes.after)
                    newArrangement = .sideBySide(
                        before: points(before.intersection(panes.before), backingScale), after: points(rect.intersection(panes.after), backingScale)
                    )
                    // The zoom animation moves one photo; side by side, both just change.
                    pendingZoomAnimation = false
                    zoomAnimation = nil
                } else if comparison != nil {
                    // Both placed alike, the original over the result left of the line.
                    let beneath = output
                    _ = place(photo(from: source, scale: previewScale, showing: .original), showing: .original, in: bounds)
                    let original = output
                    output = beneath
                    rect = place(afterImage, showing: .after, in: bounds)
                    let shown = rect.intersection(bounds)
                    let dividerX = (shown.minX + shown.width * comparisonDivider).rounded()
                    let left = CGRect(x: bounds.minX, y: bounds.minY, width: max(dividerX - bounds.minX, 0), height: bounds.height)
                    output = original.cropped(to: left).composited(over: output)
                    newArrangement = .original(photo: points(shown, backingScale), dividerX: dividerX / backingScale)
                    pendingZoomAnimation = false
                    zoomAnimation = nil
                } else if comparesRenditions {
                    // Both placed alike, HDR over the SDR rendition left of the line.
                    let beneath = output
                    _ = place(afterImage, showing: .after, in: bounds)
                    let high = output
                    output = beneath
                    rect = place(photo(from: source, scale: previewScale, showing: .standard), showing: .standard, in: bounds)
                    let shown = rect.intersection(bounds)
                    let dividerX = (shown.minX + shown.width * renditionDivider).rounded()
                    output = high.cropped(to: CGRect(x: bounds.minX, y: bounds.minY, width: max(dividerX - bounds.minX, 0), height: bounds.height))
                        .composited(over: output)
                    newArrangement = .renditions(photo: points(shown, backingScale), dividerX: dividerX / backingScale)
                    pendingZoomAnimation = false
                    zoomAnimation = nil
                } else {
                    rect = place(image, showing: content, in: bounds)
                    let visible = points(rect.intersection(bounds), backingScale)
                    switch beforeAfter {
                    case .split?:
                        let left = image.extent.width > 0 ? (image.extent.width / 2).rounded() / image.extent.width : 0.5
                        newArrangement = .split(photo: visible, dividerX: (rect.minX + rect.width * left) / backingScale)
                    case .beforeOnly?: newArrangement = .beforeOnly(photo: visible)
                    default: break
                    }
                }
                // Zooming in or out: move the preview from where it was to `rect` over a moment, drawing the
                // quick screen-sized render on the way, then the sharp one.
                if pendingZoomAnimation, let last = lastDrawnRect,
                   abs(last.width - rect.width) > 1 || abs(last.height - rect.height) > 1 {
                    zoomAnimation = (last, CACurrentMediaTime())
                    zoomAnimationsStarted += 1
                }
                pendingZoomAnimation = false
                if let animation = zoomAnimation {
                    let t = min((CACurrentMediaTime() - animation.start) / PhotoViewer.zoomAnimationDuration, 1)
                    if t < 1 {
                        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
                        let from = animation.from
                        let step = CGRect(
                            x: from.minX + (rect.minX - from.minX) * eased, y: from.minY + (rect.minY - from.minY) * eased,
                            width: from.width + (rect.width - from.width) * eased, height: from.height + (rect.height - from.height) * eased
                        )
                        let moving = decorate(image, scale: previewScale)
                            .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                            .transformed(by: CGAffineTransform(scaleX: step.width / image.extent.width, y: step.height / image.extent.height))
                            .transformed(by: CGAffineTransform(translationX: step.minX, y: step.minY))
                            .cropped(to: bounds)
                        output = moving.composited(over: CIImage(color: matte).cropped(to: bounds))
                        lastDrawnRect = step
                        // The next frame.
                        DispatchQueue.main.async { [weak self] in self?.metalView.needsDisplay = true }
                    } else {
                        zoomAnimation = nil
                        lastDrawnRect = rect
                    }
                } else {
                    lastDrawnRect = rect
                }
                // Side by side, the eyedroppers and loupe work on the after.
                lastPreviewScale = previewScale
                lastPreview = (beforeAfter?.isSideBySide == true ? afterImage : image, CGRect(
                    x: rect.minX / backingScale, y: rect.minY / backingScale,
                    width: rect.width / backingScale, height: rect.height / backingScale
                ))
                if cropping {
                    // The crop tool always fits (above), so this is the fitted scale.
                    let cropFit = rect.width / max(image.extent.width, 1)
                    // The photo's frame (its unrotated, uncropped bounds), where the crop is drawn.
                    let frameSize = CGSize(
                        width: source.frameSize(adjustments).width * previewScale,
                        height: source.frameSize(adjustments).height * previewScale
                    )
                    let frame = CGRect(
                        x: rect.midX - frameSize.width * cropFit / 2, y: rect.midY - frameSize.height * cropFit / 2,
                        width: frameSize.width * cropFit, height: frameSize.height * cropFit
                    )
                    cropOverlay.frameRect = CGRect(
                        x: frame.minX / backingScale, y: frame.minY / backingScale,
                        width: frame.width / backingScale, height: frame.height / backingScale
                    )
                    cropOverlay.imageSize = source.frameSize(adjustments)
                } else {
                    if masking || showsFocusPoints {
                        let shown = CGRect(
                            x: rect.minX / backingScale, y: rect.minY / backingScale,
                            width: rect.width / backingScale, height: rect.height / backingScale
                        )
                        let frame = PreviewFrame.cropped(shown: shown, crop: shownAdjustments.crop, frameSize: source.frameSize(adjustments))
                        if masking {
                            maskOverlay.previewFrame = frame
                            retouchOverlay.previewFrame = frame
                            removeOverlay.previewFrame = frame
                            lastFrameScale = previewScale
                        }
                        if showsFocusPoints {
                            focusOverlay.orientation = shownAdjustments.orientation
                            focusOverlay.previewFrame = frame
                        }
                    }
                    newGeometry = PreviewGeometry(
                        imageRect: CGRect(
                            x: rect.minX / backingScale, y: rect.minY / backingScale,
                            width: rect.width / backingScale, height: rect.height / backingScale
                        ),
                        // Full-resolution size of what's shown (after cropping).
                        imageSize: CGSize(width: image.extent.width / previewScale, height: image.extent.height / previewScale),
                        backingScale: backingScale
                    )
                }
            }
        }
        if newGeometry != geometry {
            geometry = newGeometry
            loupeOverlay.needsDisplay = true
        }
        beforeAfterOverlay.arrangement = newArrangement

        if let request = loupeOverlay.renderRequest, request.magnify, let geometry {
            // Full resolution once its decoder is ready; until then, magnify the preview.
            let photo: (image: CIImage, scale: CGFloat)? = if let loupeSource {
                (loupeSource.image(with: loupeAdjustments, scale: LoupeRenderer.renderScale(forZoom: request.zoom),
                                   dynamicRange: range),
                 LoupeRenderer.renderScale(forZoom: request.zoom))
            } else {
                previewImage
            }
            if let photo {
                output = LoupeRenderer.composite(
                    request, photo: photo.image, photoScale: photo.scale, over: output, geometry: geometry, matte: matte
                )
                if loupeSettings.showsColorValue {
                    loupeOverlay.colorValue = LoupeRenderer.colorValue(
                        at: request, photo: photo.image, photoScale: photo.scale, geometry: geometry, context: ciContext
                    )
                }
            }
        }

        // Core Image makes and commits its own command buffers (GH-182): rendered into one of ours, it sometimes left
        // whole tiles of a large RAW photo unwritten, mostly when it decodes at full size and scales down (scanner DNGs),
        // so the matte showed through in rectangles. They go on our queue, so an empty buffer after them is scheduled
        // once they are, and the frame waits only for that, as it did before (waiting for the render to finish made
        // zooming an edited photo sluggish).
        let destination = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: nil)
        destination.colorSpace = range == .high ? hdrColorSpace : colorSpace
        _ = try? ciContext.startTask(toRender: output, from: bounds, to: destination, at: .zero)
        if let scheduled = commandQueue.makeCommandBuffer() {
            scheduled.commit()
            scheduled.waitUntilScheduled()
        }
        drawable.present()
    }
}
