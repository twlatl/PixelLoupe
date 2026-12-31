import AppKit
import CoreData
import QuartzCore

/// A grid cell. Drawing is done entirely with Core Animation layers (composited by the GPU via
/// Metal) so scrolling and resizing never redraw thumbnails on the CPU.
final class PhotoGridItem: NSCollectionViewItem {
    /// The pill at the bottom right: a video's length, or "CR3 + JPG" for a raw file with its JPEG.
    static func infoBadge(for photo: Photo) -> PhotoGridCellView.InfoBadge? {
        if photo.isVideo {
            return .init(text: photo.duration > 0 ? VideoSupport.durationText(photo.duration) : String(localized: "Video"), symbol: "video.fill")
        }
        let sidecars = photo.imageSidecars
        guard !sidecars.isEmpty else { return nil }
        return .init(text: ([photo.fileType.uppercased()] + sidecars).joined(separator: " + "), symbol: nil)
    }

    /// What the cell shows about a photo's stack: its size, and whether the stack is collapsed.
    static func stackInfo(for photo: Photo) -> PhotoGridCellView.StackInfo? {
        guard let stack = photo.stack else { return nil }
        return .init(count: stack.photos.count, isCollapsed: stack.isCollapsed, isTop: photo.stackPosition == 1)
    }

    /// The filmstrip's image info tooltip, under the file name, as Lightroom's: the exposure and ISO, then the
    /// focal length and lens.
    static func imageInfo(for photo: Photo) -> String {
        let exposure = PhotoLabelField.exposureAndISO.text(for: photo, file: nil)
        let focalLength = PhotoLabelField.focalLength.text(for: photo, file: nil)
        let lens = PhotoLabelField.lens.text(for: photo, file: nil)
        let lensLine = focalLength.isEmpty || lens.isEmpty ? focalLength + lens : "\(focalLength) (\(lens))"
        return [exposure, lensLine].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static let identifier = NSUserInterfaceItemIdentifier("PhotoGridItem")
    nonisolated static let footerHeight: CGFloat = 20

    var cellView: PhotoGridCellView { view as! PhotoGridCellView }
    private var representedPhotoID: UUID?
    private var loadTask: Task<Void, Never>?
    private var labelTask: Task<Void, Never>?

    override func loadView() {
        view = PhotoGridCellView()
    }

    override var isSelected: Bool {
        didSet { cellView.isSelected = isSelected }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { cellView.isHighlighted = highlightState == .forSelection }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        labelTask?.cancel()
        labelTask = nil
        representedPhotoID = nil
        cellView.setImage(nil, animated: false)
        cellView.endHover()
    }

    /// `publishError`: why the last Publish couldn't publish the photo, when the grid shows a publish service.
    /// `options` and `index` (the photo's place in the view, from 1) are the Library grid's; the filmstrip
    /// leaves them out, which is the look without any View Options.
    func configure(with photo: Photo, thumbnails: ThumbnailStore, isMissing: Bool = false, reloadThumbnail: Bool = false,
                   publishError: String? = nil, options: GridViewOptions = GridViewOptions(), index: Int? = nil) {
        cellView.apply(options)
        cellView.setIndex(index)
        showLabels(of: photo, options: options)
        cellView.setBadges(options.showsExtras && options.showsBadges ? PhotoGridBadge.badges(for: photo) : [])
        cellView.isVideo = photo.isVideo
        cellView.update(rating: Int(photo.rating), flag: photo.photoFlag, fileType: photo.fileType)
        cellView.setMissing(isMissing)
        cellView.setPublishError(publishError)
        cellView.setColorLabel(photo.label)
        cellView.photoObjectID = photo.objectID
        cellView.setInfoBadge(Self.infoBadge(for: photo))
        cellView.setStack(Self.stackInfo(for: photo))
        cellView.setCopy(name: photo.isVirtualCopy ? (photo.copyName ?? String(localized: "Copy")) : nil, fileName: photo.fileName)
        cellView.setToolTipDetails(options.isFilmstrip && options.showsTooltips ? Self.imageInfo(for: photo) : nil)

        let id = photo.id
        guard id != representedPhotoID || reloadThumbnail else { return }
        representedPhotoID = id
        loadTask?.cancel()

        if let cached = thumbnails.cachedImage(for: id) {
            cellView.setImage(cached, animated: false)
            return
        }
        if !reloadThumbnail { cellView.setImage(nil, animated: false) }
        loadTask = Task { [weak self] in
            let image = await thumbnails.image(for: id)
            guard let self, !Task.isCancelled, representedPhotoID == id else { return }
            cellView.setImage(image, animated: true)
        }
    }

    /// Fills in the cell's labels (the compact cell's top and bottom, or the expanded cell's header), reading
    /// the file afterwards for what the catalog doesn't hold.
    private func showLabels(of photo: Photo, options: GridViewOptions) {
        labelTask?.cancel()
        labelTask = nil
        let compact = options.showsExtras && options.style == .compact
        let top = compact && options.showsTopLabel ? options.topLabel : nil
        let bottom = compact && options.showsBottomLabel ? options.bottomLabel : nil
        let header = options.isExpanded && options.showsHeaderLabels ? options.headerLabels : []
        func show(_ file: PhotoFileFields?, of photo: Photo, in cell: PhotoGridCellView) {
            cell.setLabels(top: top?.text(for: photo, file: file), bottom: bottom?.text(for: photo, file: file))
            cell.setHeaderLabels(header.map { $0.text(for: photo, file: file) })
        }
        let fields = [top, bottom].compactMap { $0 } + header
        guard !fields.isEmpty else {
            show(nil, of: photo, in: cellView)
            return
        }
        let url = photo.fileURL
        let file = PhotoFileFieldsCache.shared.cached(for: url)
        show(file, of: photo, in: cellView)
        guard file == nil, fields.contains(where: { $0.needsFile(for: photo) }) else { return }
        let objectID = photo.objectID
        labelTask = Task { [weak self, weak photo] in
            guard let file = await PhotoFileFieldsCache.shared.load(url), let self, let photo, !Task.isCancelled,
                  cellView.photoObjectID == objectID else { return }
            show(file, of: photo, in: cellView)
        }
    }
}

final class PhotoGridCellView: NSView {
    /// The photo shown, for the stack badge's click.
    var photoObjectID: NSManagedObjectID?

    /// The cell `view` is in (or is).
    static func enclosing(_ view: NSView?) -> PhotoGridCellView? {
        guard let view else { return nil }
        return sequence(first: view, next: \.superview).lazy.compactMap { $0 as? PhotoGridCellView }.first
    }

    var isSelected = false { didSet { updateAppearance() } }
    var isHighlighted = false { didSet { updateAppearance() } }

    private let imageLayer = CALayer()
    private let placeholder = NSTextField(labelWithString: "")
    private let ratingLabel = CellRatingLabel(labelWithString: "")
    private let flagView = CellButton()
    private let missingBadge = NSImageView()
    /// Shown when the last Publish failed for the photo, with why as its tooltip.
    let publishErrorBadge = NSImageView()
    private let copyBadge = NSImageView()
    /// A stack's size on its top photo; clicking it sends `toggleStackFromBadge(_:)` up the responder chain.
    let stackBadge = NSButton()
    private let infoBadge = PaddedBadge()
    private var infoValue: InfoBadge?
    private var stackInfo: StackInfo?
    private let copyLabel = NSTextField(labelWithString: "")
    /// View Options' index number: large and faint in the top left corner, behind the picture.
    private let indexLayer = CAShapeLayer()
    private var indexText = ""
    /// The number's digits as drawn at full size, before fitting them to the cell.
    private var indexOutline: CGPath?
    private let topLabel = NSTextField(labelWithString: "")
    private let bottomLabel = NSTextField(labelWithString: "")
    private var options = GridViewOptions()
    /// Constraints that move with the header and bottom label, with their constants when neither shows.
    private var belowHeader: [(constraint: NSLayoutConstraint, base: CGFloat)] = []
    /// Where the footer's right-hand items end: the cell's edge, or the filmstrip's flag.
    private let footerEnd = NSLayoutGuide()
    /// The grid's flag sits in the top left corner; the filmstrip's at the footer's right.
    private var cornerFlag: [NSLayoutConstraint] = []
    private var footerFlag: [NSLayoutConstraint] = []
    /// What the corner flag makes room for.
    private var besideCornerFlag: [(constraint: NSLayoutConstraint, base: CGFloat)] = []
    private var infoBadgeHeight: NSLayoutConstraint?
    private var aboveBottomLabel: [(constraint: NSLayoutConstraint, base: CGFloat)] = []
    private var placeholderCenter: NSLayoutConstraint?

    // What View Options adds to a cell, made only once it's asked for.
    private var headerLabels: [NSTextField] = []
    private var badgeButtons: [CellButton] = []
    private var badges: [PhotoGridBadge] = []
    private var rotateLeftButton: CellButton?
    private var rotateRightButton: CellButton?
    private var colorSwatch: CellButton?
    private var badgeStack: NSStackView?
    private var badgeBottom: NSLayoutConstraint?
    /// The grid's badges end where the flag begins, or the color swatch when that shows.
    private var badgeTrailing: NSLayoutConstraint?
    private var ratingBottom: NSLayoutConstraint?
    private var flagSize: [NSLayoutConstraint] = []
    private var swatchSize: [NSLayoutConstraint] = []
    /// Each header label's place in its half of the row, and across the whole row when it's alone there.
    private var headerHalves: [[NSLayoutConstraint]] = []
    private var headerWholes: [[NSLayoutConstraint]] = []
    private var ratingLeading: NSLayoutConstraint?
    private var flagTrailing: NSLayoutConstraint?
    private var rating = 0
    private var flag = PhotoFlag.unflagged
    private var isHovering = false
    private var hoverArea: NSTrackingArea?

    var isVideo = false { didSet { if isVideo != oldValue { updateControls() } } }

    /// Who carries out the cell's clickable items. Only the Library grid sets one.
    weak var actions: (any PhotoGridCellActions)? {
        didSet {
            trackHover()
            updateControls()
        }
    }
    private var isRejected = false
    private var isMissing = false
    private var colorLabel = ColorLabel.none
    private var ratingDescription = String(localized: "Unrated")
    private var flagDescription: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerRadius = 4
        layer?.borderWidth = 2
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("photoCell")

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)

        indexLayer.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        indexLayer.isHidden = true
        layer?.insertSublayer(indexLayer, below: imageLayer)

        placeholder.font = .systemFont(ofSize: 11, weight: .medium)
        placeholder.textColor = .tertiaryLabelColor
        placeholder.alignment = .center

        ratingLabel.font = .systemFont(ofSize: 10)
        ratingLabel.textColor = .secondaryLabelColor
        ratingLabel.lineBreakMode = .byClipping

        flagView.onClick = { [weak self] in self?.send(.toggleFlag) }
        // In the grid's corner the flag can lie over a picture.
        let flagShadow = NSShadow()
        flagShadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
        flagShadow.shadowBlurRadius = 2
        flagView.wantsLayer = true
        flagView.shadow = flagShadow
        ratingLabel.onClickStar = { [weak self] star in
            // As in Lightroom, clicking the rating a photo already has takes it away.
            guard let self else { return }
            send(.setRating(star == rating ? 0 : star))
        }

        // Shown when the photo's file can't be found (offline drive or moved folder).
        missingBadge.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Missing")
        missingBadge.contentTintColor = .systemYellow
        missingBadge.imageScaling = .scaleProportionallyDown
        missingBadge.toolTip = String(localized: "The file can’t be found")
        missingBadge.isHidden = true
        missingBadge.setAccessibilityElement(false)

        publishErrorBadge.image = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "Couldn’t publish")
        publishErrorBadge.contentTintColor = .systemRed
        publishErrorBadge.imageScaling = .scaleProportionallyDown
        publishErrorBadge.isHidden = true

        // Virtual copies show a badge and their name.
        copyBadge.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: "Virtual copy")
        copyBadge.contentTintColor = .secondaryLabelColor
        copyBadge.imageScaling = .scaleProportionallyDown
        copyBadge.isHidden = true
        copyBadge.setAccessibilityElement(false)
        copyLabel.font = .systemFont(ofSize: 9)
        copyLabel.textColor = .secondaryLabelColor
        copyLabel.lineBreakMode = .byTruncatingTail
        // In a narrow cell (the filmstrip's) the name moves off center, then truncates, before the stars are
        // clipped. A hidden label still takes part in layout, so this goes for photos without a name too.
        copyLabel.setContentCompressionResistancePriority(.init(490), for: .horizontal)
        copyLabel.isHidden = true

        // A stack's size at the bottom left of its top photo; clicking it collapses or expands the stack.
        stackBadge.bezelStyle = .inline
        stackBadge.isBordered = false
        stackBadge.wantsLayer = true
        stackBadge.layer?.cornerRadius = 8
        stackBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        stackBadge.font = .systemFont(ofSize: 10, weight: .semibold)
        stackBadge.contentTintColor = .white
        stackBadge.imagePosition = .imageLeading
        stackBadge.target = nil
        stackBadge.action = #selector(PixelLoupeActions.toggleStackFromBadge(_:))
        stackBadge.isHidden = true

        // A video's length, or a raw+JPEG pair's types, bottom right of the picture.
        infoBadge.isBordered = false
        infoBadge.isEnabled = false
        infoBadge.wantsLayer = true
        infoBadge.layer?.cornerRadius = 7
        infoBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        infoBadge.font = .systemFont(ofSize: 9, weight: .semibold)
        infoBadge.contentTintColor = .white
        infoBadge.imagePosition = .imageLeading
        // Icon and length centered together, so the padding is even.
        infoBadge.imageHugsTitle = true
        infoBadge.isHidden = true
        infoBadge.setAccessibilityElement(false)

        // View Options' labels.
        for label in [topLabel, bottomLabel] {
            label.font = .systemFont(ofSize: 10)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        topLabel.alignment = .center
        bottomLabel.alignment = .center
        for view in [topLabel, bottomLabel] { view.isHidden = true }

        addLayoutGuide(footerEnd)
        for view in [placeholder, ratingLabel, flagView, missingBadge, publishErrorBadge, copyBadge, copyLabel, stackBadge, infoBadge,
                     topLabel, bottomLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let placeholderCenter = placeholder.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -PhotoGridItem.footerHeight / 2)
        self.placeholderCenter = placeholderCenter
        let missingTop = missingBadge.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        let errorTop = publishErrorBadge.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        let copyTop = copyBadge.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        belowHeader = [(missingTop, 8), (errorTop, 8), (copyTop, 8)]
        let ratingLeading = ratingLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6)
        self.ratingLeading = ratingLeading
        let flagTrailing = footerEnd.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        self.flagTrailing = flagTrailing
        let ratingBottom = ratingLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        self.ratingBottom = ratingBottom
        flagSize = [flagView.widthAnchor.constraint(equalToConstant: 12), flagView.heightAnchor.constraint(equalToConstant: 12)]
        let infoBottom = infoBadge.bottomAnchor.constraint(equalTo: ratingLabel.topAnchor, constant: -4)
        let stackBottom = stackBadge.bottomAnchor.constraint(equalTo: ratingLabel.topAnchor, constant: -4)
        aboveBottomLabel = [(infoBottom, -4), (stackBottom, -4)]
        let infoBadgeHeight = infoBadge.heightAnchor.constraint(equalToConstant: 20)
        infoBadgeHeight.isActive = true
        self.infoBadgeHeight = infoBadgeHeight
        cornerFlag = [
            flagView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            flagView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            footerEnd.widthAnchor.constraint(equalToConstant: 0),
        ]
        footerFlag = [
            flagView.trailingAnchor.constraint(equalTo: footerEnd.trailingAnchor),
            flagView.centerYAnchor.constraint(equalTo: footerEnd.centerYAnchor),
            footerEnd.widthAnchor.constraint(equalTo: flagView.widthAnchor),
        ]
        NSLayoutConstraint.activate(cornerFlag)
        // The top label is centered, so it gives up the flag's width at both ends.
        let copyLeading = copyBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28)
        let topLabelLeading = topLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28)
        let topLabelTrailing = topLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28)
        besideCornerFlag = [(copyLeading, 8), (topLabelLeading, 6), (topLabelTrailing, -6)]
        let copyCenter = copyLabel.centerXAnchor.constraint(equalTo: centerXAnchor)
        copyCenter.priority = .defaultLow
        NSLayoutConstraint.activate([
            topLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            topLabelLeading,
            topLabelTrailing,
            bottomLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            bottomLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            bottomLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -19),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderCenter,
            ratingLeading,
            ratingBottom,
            ratingLabel.trailingAnchor.constraint(lessThanOrEqualTo: footerEnd.leadingAnchor, constant: -4),
            flagTrailing,
            footerEnd.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
            footerEnd.heightAnchor.constraint(equalToConstant: 0),
            flagSize[0],
            flagSize[1],
            missingTop,
            missingBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            infoBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            infoBottom,
            stackBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stackBottom,
            stackBadge.heightAnchor.constraint(equalToConstant: 16),
            copyTop,
            copyLeading,
            copyBadge.widthAnchor.constraint(equalToConstant: 14),
            copyBadge.heightAnchor.constraint(equalToConstant: 14),
            copyCenter,
            copyLabel.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
            copyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: ratingLabel.trailingAnchor, constant: 4),
            copyLabel.trailingAnchor.constraint(lessThanOrEqualTo: footerEnd.leadingAnchor, constant: -4),
            missingBadge.widthAnchor.constraint(equalToConstant: 16),
            errorTop,
            publishErrorBadge.trailingAnchor.constraint(equalTo: missingBadge.leadingAnchor, constant: -4),
            publishErrorBadge.widthAnchor.constraint(equalToConstant: 16),
            publishErrorBadge.heightAnchor.constraint(equalToConstant: 16),
            missingBadge.heightAnchor.constraint(equalToConstant: 16),
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        updateAppearance()
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 6
        imageLayer.frame = CGRect(
            x: inset,
            y: options.footerHeight,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - options.footerHeight - options.headerHeight - inset)
        )
        layoutIndexNumber()
    }

    /// The expanded cell's index number is twice the compact cell's.
    private var indexFont: NSFont {
        options.isFilmstrip ? .systemFont(ofSize: 10, weight: .bold) : .systemFont(ofSize: options.isExpanded ? 124 : 62, weight: .black)
    }

    /// The digits touch the cell's top and left edges.
    private func layoutIndexNumber() {
        guard let indexOutline else { return }
        // A long number in a small cell shrinks to fit rather than run into the next one.
        var size = indexOutline.boundingBoxOfPath.size
        let scale = size.width > bounds.width && bounds.width > 0 ? bounds.width / size.width : 1
        var fit = CGAffineTransform(scaleX: scale, y: scale)
        indexLayer.path = indexOutline.copy(using: &fit)
        size = CGSize(width: size.width * scale, height: size.height * scale)
        let inset: CGFloat = options.isFilmstrip ? 5 : 0
        indexLayer.frame = CGRect(x: inset, y: bounds.height - size.height - inset, width: size.width, height: size.height)
    }

    /// The outline of the digits in `text` with its lower left at the origin, so it can sit exactly in a corner.
    /// Each digit is set by its own shape, half a point from the one before, rather than by the font's
    /// spacing: they're all but touching, whichever digits they are.
    private static func outline(of text: String, font indexFont: NSFont) -> CGPath {
        let font = indexFont as CTFont
        let characters = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        let path = CGMutablePath()
        var x: CGFloat = 0
        for glyph in glyphs {
            guard let digit = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
            let ink = digit.boundingBoxOfPath
            path.addPath(digit, transform: CGAffineTransform(translationX: x - ink.minX, y: 0))
            x += ink.width + 0.5
        }
        let ink = path.boundingBoxOfPath
        guard !ink.isNull else { return path }
        var toOrigin = CGAffineTransform(translationX: 0, y: -ink.minY)
        return path.copy(using: &toOrigin) ?? path
    }

    /// The number in the cell's appearance: white or black at 15%.
    private func colorIndexNumber() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // The small number lies over the picture, so it carries its own contrast; the large one sits behind it.
        indexLayer.fillColor = options.isFilmstrip ? NSColor.white.cgColor : NSColor(white: dark ? 1 : 0, alpha: 0.15).cgColor
        indexLayer.zPosition = options.isFilmstrip ? 1 : 0
        indexLayer.shadowOpacity = options.isFilmstrip ? 0.9 : 0
        indexLayer.shadowRadius = 1.5
        indexLayer.shadowOffset = .zero
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        indexLayer.contentsScale = window?.backingScaleFactor ?? indexLayer.contentsScale
    }

    /// Shows and hides what View Options chooses, and makes room for it.
    func apply(_ options: GridViewOptions) {
        guard options != self.options else { return }
        self.options = options
        copyLabel.isHidden = copyName == nil || !options.showsExtras || options.isExpanded
        indexLayer.isHidden = !options.showsIndex
        for button in badgeButtons where options.isFilmstrip { button.layer?.cornerRadius = 0 }
        stackBadge.layer?.cornerRadius = options.isFilmstrip ? 0 : 8
        infoBadge.layer?.cornerRadius = options.isFilmstrip ? 0 : 10
        infoBadge.padding = options.isFilmstrip ? 8 : 14
        infoBadgeHeight?.constant = options.isFilmstrip ? 16 : 20
        NSLayoutConstraint.deactivate(options.isFilmstrip ? cornerFlag : footerFlag)
        NSLayoutConstraint.activate(options.isFilmstrip ? footerFlag : cornerFlag)
        // The filmstrip's cells have no top label or header, and their copy badge keeps the corner.
        for (constraint, base) in besideCornerFlag { constraint.constant = options.isFilmstrip ? base : base < 0 ? -28 : 28 }
        stackBadge.isHidden = stackInfo?.isTop != true || !options.showsStackCounts
        // Its size goes with the style.
        drawIndexNumber()
        for (constraint, base) in belowHeader { constraint.constant = base + options.headerHeight }
        for (constraint, base) in aboveBottomLabel { constraint.constant = base - options.bottomLabelHeight }
        placeholderCenter?.constant = (options.headerHeight - options.footerHeight) / 2
        updateControls()
        updateToolTip()
        updateAccessibilityValue()
        updateAppearance()
        needsLayout = true
    }

    private func drawIndexNumber() {
        indexOutline = Self.outline(of: indexText, font: indexFont)
        indexLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layoutIndexNumber()
    }

    func setIndex(_ index: Int?) {
        let text = index.map(String.init) ?? ""
        guard text != indexText else { return }
        indexText = text
        drawIndexNumber()
        updateAccessibilityValue()
    }

    /// The expanded cell's header: left and right, then the second line's. Empty without one. Each label is
    /// centered in its half of the row, or in the row when the other half has nothing to say.
    func setHeaderLabels(_ texts: [String]) {
        if headerLabels.isEmpty {
            guard !texts.isEmpty else { return }
            makeHeaderLabels()
        }
        for (index, label) in headerLabels.enumerated() {
            label.stringValue = index < texts.count ? texts[index] : ""
            label.isHidden = label.stringValue.isEmpty
        }
        for index in headerLabels.indices {
            let alone = headerLabels[index ^ 1].isHidden
            NSLayoutConstraint.deactivate(alone ? headerHalves[index] : headerWholes[index])
            NSLayoutConstraint.activate(alone ? headerWholes[index] : headerHalves[index])
        }
        updateAccessibilityValue()
    }

    private func makeHeaderLabels() {
        for index in 0..<GridViewOptions.defaultHeaderLabels.count {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.alignment = .center
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            headerLabels.append(label)
            label.topAnchor.constraint(equalTo: topAnchor, constant: index < 2 ? 5 : 23).isActive = true
            let isLeft = index % 2 == 0
            headerHalves.append([
                isLeft ? label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: index == 0 ? 28 : 6)
                    : label.leadingAnchor.constraint(equalTo: centerXAnchor, constant: 2),
                isLeft ? label.trailingAnchor.constraint(equalTo: centerXAnchor, constant: -2)
                    : label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            ])
            headerWholes.append([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: index < 2 ? 28 : 6),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            ])
        }
    }

    func setBadges(_ new: [PhotoGridBadge]) {
        guard new != badges else { return }
        badges = new
        if badgeStack == nil { makeBadgeStack() }
        while badgeButtons.count < new.count {
            let button = options.isFilmstrip ? overlayButton(size: 16) : footerButton(size: 16)
            badgeButtons.append(button)
            badgeStack?.addArrangedSubview(button)
        }
        for (index, button) in badgeButtons.enumerated() {
            button.isHidden = index >= new.count
            guard index < new.count else { continue }
            let badge = new[index]
            button.show(badge.symbol, color: options.isFilmstrip ? .white : .labelColor, label: badge.title)
            button.onClick = { [weak self] in self?.send(.showBadge(badge)) }
        }
        updateControls()
        updateAccessibilityValue()
    }

    /// The filmstrip's badges lie over the picture's bottom right; the grid's share the flag's row.
    private func makeBadgeStack() {
        let stack = NSStackView()
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        if options.isFilmstrip {
            let bottom = stack.bottomAnchor.constraint(equalTo: ratingLabel.topAnchor, constant: -4)
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).isActive = true
            bottom.isActive = true
            badgeBottom = bottom
        } else {
            // A narrow cell clips badges rather than draw them over the stars.
            stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                stack.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: ratingLabel.trailingAnchor, constant: 2),
                copyLabel.trailingAnchor.constraint(lessThanOrEqualTo: stack.leadingAnchor, constant: -4),
            ])
        }
        badgeStack = stack
    }

    private func placeBadgeStack() {
        guard !options.isFilmstrip, let badgeStack else { return }
        let swatch = colorSwatch.flatMap { $0.isHidden ? nil : $0 }
        let next = swatch?.leadingAnchor ?? footerEnd.leadingAnchor
        guard badgeTrailing?.secondItem !== (swatch ?? footerEnd) else { return }
        badgeTrailing?.isActive = false
        badgeTrailing = badgeStack.trailingAnchor.constraint(equalTo: next, constant: swatch == nil ? 0 : -4)
        badgeTrailing?.isActive = true
    }

    /// A button with no backing, for the footer.
    private func footerButton(size: CGFloat) -> CellButton {
        let button = CellButton()
        button.symbolConfiguration = .init(pointSize: size * 0.8, weight: .regular)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        return button
    }

    /// A button on a dark disc, to read over a picture.
    private func overlayButton(size: CGFloat) -> CellButton {
        let button = CellButton()
        button.wantsLayer = true
        button.layer?.cornerRadius = options.isFilmstrip ? 0 : size / 2
        button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        button.symbolConfiguration = .init(pointSize: size * 0.5, weight: .semibold)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        return button
    }

    /// The rotate buttons sit at the footer's ends, in compact and expanded cells alike.
    private func makeRotateButtons() {
        let left = CellButton(), right = CellButton()
        left.onClick = { [weak self] in self?.send(.rotate(.rotateLeft)) }
        right.onClick = { [weak self] in self?.send(.rotate(.rotateRight)) }
        for button in [left, right] {
            button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 20),
                button.heightAnchor.constraint(equalToConstant: 20),
                button.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
        rotateLeftButton = left
        rotateRightButton = right
    }

    private func makeColorSwatch() {
        let swatch = CellButton()
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 2
        swatch.translatesAutoresizingMaskIntoConstraints = false
        swatch.onClick = { [weak self] in self?.chooseColorLabel() }
        addSubview(swatch)
        swatchSize = [swatch.widthAnchor.constraint(equalToConstant: 13), swatch.heightAnchor.constraint(equalToConstant: 13)]
        NSLayoutConstraint.activate(swatchSize + [
            swatch.trailingAnchor.constraint(equalTo: footerEnd.leadingAnchor),
            ratingLabel.trailingAnchor.constraint(lessThanOrEqualTo: swatch.leadingAnchor, constant: -4),
            swatch.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
        ])
        colorSwatch = swatch
    }

    private func chooseColorLabel() {
        guard let colorSwatch else { return }
        let menu = NSMenu()
        for label in ColorLabel.allCases {
            let item = NSMenuItem(title: label.title, action: #selector(colorLabelChosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(label.rawValue)
            item.state = label == colorLabel ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: colorSwatch.bounds.maxY), in: colorSwatch)
    }

    @objc private func colorLabelChosen(_ item: NSMenuItem) {
        send(.setColorLabel(ColorLabel(rawValue: Int16(item.tag)) ?? .none))
    }

    private func send(_ action: PhotoGridCellAction) {
        actions?.photoCell(self, perform: action)
    }

    /// Shows the stars, flag, color label and rotate buttons as the options, the photo and the pointer have
    /// it. A rating or flag the photo has always shows; the empty places to click for one show under the
    /// pointer, and in expanded cells all the time unless View Options says otherwise.
    private func updateControls() {
        let clickable = actions != nil && options.showsExtras && options.clicksMarks
        let invites = clickable && (isHovering || (options.isExpanded && !options.showsClickableOnHoverOnly))

        // The expanded footer is set larger.
        let textSize: CGFloat = options.isExpanded ? 13 : 10
        if ratingLabel.font?.pointSize != textSize {
            ratingLabel.font = .systemFont(ofSize: textSize)
        }
        // The grid's footer sits higher than the filmstrip's, to keep its larger icons off the selection border.
        ratingBottom?.constant = options.isExpanded ? -6 : options.isFilmstrip ? -3 : -5
        // The grid's flag matches its badges; the filmstrip's cells have less room.
        let flagSide: CGFloat = options.isFilmstrip ? 12 : options.isExpanded ? 18 : 16
        if flagSize.first?.constant != flagSide {
            for constraint in flagSize { constraint.constant = flagSide }
            flagView.symbolConfiguration = options.isFilmstrip ? nil : .init(pointSize: flagSide * 0.8, weight: .semibold)
        }

        ratingLabel.isHidden = !options.showsRating
        ratingLabel.stringValue = String(repeating: "★", count: rating) + (invites ? String(repeating: " ·", count: 5 - rating) : "")
        ratingLabel.isClickable = clickable
        ratingLabel.setAccessibilityLabel(String(localized: "Rating"))

        let flagLabel = flag == .unflagged ? String(localized: "Flag") : flag.title
        switch flag {
        case .picked: flagView.show("flag.fill", color: .labelColor, label: flagLabel)
        case .rejected: flagView.show("flag.slash", color: .systemRed, label: flagLabel)
        case .unflagged: flagView.show("flag", color: .tertiaryLabelColor, label: flagLabel)
        }
        flagView.isHidden = !options.showsExtras || !options.showsFlags || (flag == .unflagged && !invites)
        flagView.isClickable = clickable

        if options.showsColorSwatch, colorSwatch == nil { makeColorSwatch() }
        if let colorSwatch {
            colorSwatch.isHidden = !options.showsColorSwatch || (colorLabel == .none && !invites)
            colorSwatch.isClickable = clickable
            colorSwatch.layer?.backgroundColor = colorLabel == .none ? nil : colorLabel.color.cgColor
            colorSwatch.layer?.borderWidth = colorLabel == .none ? 1 : 0
            colorSwatch.layer?.borderColor = NSColor.gray.withAlphaComponent(0.6).cgColor
            let title = String(localized: "Color Label")
            colorSwatch.toolTip = title
            colorSwatch.setAccessibilityLabel(colorLabel == .none ? title : "\(title): \(colorLabel.title)")
        }

        let rotates = clickable && options.showsRotation && !isVideo
        if rotates, rotateLeftButton == nil { makeRotateButtons() }
        for (button, symbol, label) in [(rotateLeftButton, "rotate.left", String(localized: "Rotate Left")),
                                        (rotateRightButton, "rotate.right", String(localized: "Rotate Right"))] {
            guard let button else { continue }
            button.isHidden = !rotates || (options.showsClickableOnHoverOnly && !isHovering)
            button.isClickable = rotates
            button.show(symbol, color: .secondaryLabelColor, label: label)
        }

        // Room for the footer's rotate buttons, whether or not the pointer has brought them out.
        let ends: CGFloat = options.showsRotation && !isVideo ? 22 : 0
        ratingLeading?.constant = 6 + ends
        flagTrailing?.constant = -6 - ends
        badgeBottom?.constant = -4 - options.bottomLabelHeight - (infoBadge.isHidden ? 0 : 20)
        badgeStack?.isHidden = badges.isEmpty
        placeBadgeStack()
        for button in badgeButtons { button.isClickable = actions != nil && options.showsExtras && options.clicksBadges }
    }

    // MARK: - Hover

    private func trackHover() {
        if actions != nil, hoverArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Scrolling moves cells under a pointer that doesn't move.
        guard actions != nil, let window else { return }
        setHovering(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    func endHover() { setHovering(false) }

    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        updateControls()
    }

    /// The top and bottom labels' text; nil hides a label.
    func setLabels(top: String?, bottom: String?) {
        topLabel.stringValue = top ?? ""
        topLabel.isHidden = top == nil
        bottomLabel.stringValue = bottom ?? ""
        bottomLabel.isHidden = bottom == nil
        updateAccessibilityValue()
    }

    func setImage(_ image: CGImage?, animated: Bool) {
        if animated {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            imageLayer.add(fade, forKey: "contents")
        }
        imageLayer.contents = image
        placeholder.isHidden = image != nil
    }

    /// Marks a photo the last Publish couldn't publish, with why as the badge's tooltip.
    func setPublishError(_ message: String?) {
        publishErrorBadge.isHidden = message == nil
        publishErrorBadge.toolTip = message.map { String(localized: "Couldn’t publish: \($0)") }
        publishErrorBadge.setAccessibilityLabel(publishErrorBadge.toolTip)
    }

    /// Tints the cell in the photo's color label, as Lightroom does.
    func setColorLabel(_ label: ColorLabel) {
        guard label != colorLabel else { return }
        colorLabel = label
        updateControls()
        updateAccessibilityValue()
        updateAppearance()
    }

    /// Marks a virtual copy: a badge, its name in the footer, and a tooltip.
    func setCopy(name: String?, fileName: String) {
        copyBadge.isHidden = name == nil
        copyLabel.isHidden = name == nil || !options.showsExtras
        copyLabel.stringValue = name ?? ""
        fileNameToolTip = name.map { String(localized: "\(fileName) — \($0) (virtual copy)") } ?? fileName
        updateToolTip()
        copyName = name
        setAccessibilityLabel(name.map { String(localized: "\(fileName), \($0)") } ?? fileName)
    }

    private var copyName: String?
    private var fileNameToolTip: String?

    private var toolTipDetails: String?

    /// More lines for the tooltip, under the file name.
    func setToolTipDetails(_ details: String?) {
        toolTipDetails = details
        updateToolTip()
    }

    private func updateToolTip() {
        toolTip = options.showsTooltips ? [fileNameToolTip, toolTipDetails].compactMap { $0 }.joined(separator: "\n") : nil
    }

    private func updateAccessibilityValue() {
        let labels = (headerLabels + [topLabel, bottomLabel]).filter { !$0.isHidden && !$0.stringValue.isEmpty }.map(\.stringValue)
        let extras = (indexLayer.isHidden || indexText.isEmpty ? [] : [indexText]) + labels
        setAccessibilityValue((extras + [
            ratingDescription, flagDescription, colorLabel == .none ? nil : String(localized: "\(colorLabel.title) label"), copyName.map { String(localized: "Virtual copy \($0)") }, infoValue.map { $0.symbol != nil ? String(localized: "Video, \($0.text)") : $0.text }, stackInfo.map { $0.isTop ? String(localized: "Top of a stack of \($0.count)") : String(localized: "In a stack") },
        ].compactMap { $0 } + badges.map(\.title)).joined(separator: ", "))
    }

    struct InfoBadge: Equatable {
        var text: String
        var symbol: String?
    }

    func setInfoBadge(_ badge: InfoBadge?) {
        guard badge != infoValue else { return }
        infoValue = badge
        infoBadge.isHidden = badge == nil
        defer { updateControls() }
        guard let badge else { return }
        infoBadge.title = badge.symbol == nil ? badge.text : " " + badge.text
        infoBadge.image = badge.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        infoBadge.toolTip = badge.symbol == nil ? String(localized: "A RAW file and its JPEG, as one photo") : String(localized: "Video")
        updateAccessibilityValue()
    }

    struct StackInfo: Equatable {
        var count: Int
        var isCollapsed: Bool
        var isTop: Bool
    }

    /// Shows a stack's count on its top photo, and tints the members of an open stack.
    func setStack(_ info: StackInfo?) {
        guard info != stackInfo else { return }
        stackInfo = info
        stackBadge.isHidden = info?.isTop != true || !options.showsStackCounts
        defer { updateControls() }
        if let info, info.isTop {
            stackBadge.title = " \(info.count)"
            stackBadge.image = NSImage(systemSymbolName: info.isCollapsed ? "square.stack.3d.up.fill" : "square.stack.3d.up", accessibilityDescription: nil)
            stackBadge.toolTip = info.isCollapsed ? String(localized: "Stack of \(info.count) photos. Click to expand") : String(localized: "Stack of \(info.count) photos. Click to collapse")
            stackBadge.setAccessibilityLabel(info.isCollapsed ? String(localized: "Expand stack of \(info.count) photos") : String(localized: "Collapse stack of \(info.count) photos"))
        }
        updateAccessibilityValue()
        updateAppearance()
    }

    func setMissing(_ missing: Bool) {
        guard missing != isMissing else { return }
        isMissing = missing
        missingBadge.isHidden = !missing
        let suffix = " " + String(localized: "(missing)")
        setAccessibilityLabel((accessibilityLabel() ?? "").replacingOccurrences(of: suffix, with: "") + (missing ? suffix : ""))
    }

    func update(rating: Int, flag: PhotoFlag, fileType: String) {
        self.rating = rating
        self.flag = flag
        placeholder.stringValue = fileType
        isRejected = flag == .rejected
        ratingDescription = rating > 0 ? String(localized: "\(rating) stars") : String(localized: "Unrated")
        flagDescription = flag == .unflagged ? nil : flag.title
        updateAccessibilityValue()
        updateControls()
        updateAppearance()
    }

    private func updateAppearance() {
        colorIndexNumber()
        let selected = isSelected || isHighlighted
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            var background = selected ? GridColors.selectedCell(for: appearance) : GridColors.cell(for: appearance)
            if colorLabel != .none, options.showsExtras, options.tintsWithLabelColors {
                // The label color over the cell color, stronger when selected.
                let fraction = options.labelTint.fraction + (selected ? GridViewOptions.Tint.selectedBoost : 0)
                background = background.blended(withFraction: fraction, of: colorLabel.color) ?? background
            }
            // The members of an open stack are tinted, as in Lightroom.
            if let info = stackInfo, !info.isCollapsed, info.count > 1 {
                background = background.blended(withFraction: 0.18, of: Accent.color) ?? background
            }
            layer?.backgroundColor = background.cgColor
            layer?.borderColor = selected ? Accent.color.cgColor : NSColor.clear.cgColor
        }
        imageLayer.opacity = isRejected ? 0.35 : 1
    }
}

/// A video's or raw+JPEG pair's badge, with room around its contents.
private final class PaddedBadge: NSButton {
    var padding: CGFloat = 14 {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += padding
        return size
    }
}
