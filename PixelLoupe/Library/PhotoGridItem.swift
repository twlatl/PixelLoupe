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
    }

    /// `publishError`: why the last Publish couldn't publish the photo, when the grid shows a publish service.
    /// `options` and `index` (the photo's place in the view, from 1) are the Library grid's; the filmstrip
    /// leaves them out, which is the look without any View Options.
    func configure(with photo: Photo, thumbnails: ThumbnailStore, isMissing: Bool = false, reloadThumbnail: Bool = false,
                   publishError: String? = nil, options: GridViewOptions = GridViewOptions(), index: Int? = nil) {
        cellView.apply(options)
        cellView.setIndex(index)
        showLabels(of: photo, options: options)
        cellView.update(rating: Int(photo.rating), flag: photo.photoFlag, fileType: photo.fileType)
        cellView.setMissing(isMissing)
        cellView.setPublishError(publishError)
        cellView.setColorLabel(photo.label)
        cellView.photoObjectID = photo.objectID
        cellView.setInfoBadge(Self.infoBadge(for: photo))
        cellView.setStack(Self.stackInfo(for: photo))
        cellView.setCopy(name: photo.isVirtualCopy ? (photo.copyName ?? String(localized: "Copy")) : nil, fileName: photo.fileName)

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

    /// Fills in the top and bottom labels, reading the file afterwards for what the catalog doesn't hold.
    private func showLabels(of photo: Photo, options: GridViewOptions) {
        labelTask?.cancel()
        labelTask = nil
        let top = options.showsExtras && options.showsTopLabel ? options.topLabel : nil
        let bottom = options.showsExtras && options.showsBottomLabel ? options.bottomLabel : nil
        guard top != nil || bottom != nil else { return cellView.setLabels(top: nil, bottom: nil) }
        let url = photo.fileURL
        let file = PhotoFileFieldsCache.shared.cached(for: url)
        cellView.setLabels(top: top?.text(for: photo, file: file), bottom: bottom?.text(for: photo, file: file))
        guard file == nil, [top, bottom].contains(where: { $0?.needsFile(for: photo) == true }) else { return }
        let objectID = photo.objectID
        labelTask = Task { [weak self, weak photo] in
            guard let file = await PhotoFileFieldsCache.shared.load(url), let self, let photo, !Task.isCancelled,
                  cellView.photoObjectID == objectID else { return }
            cellView.setLabels(top: top?.text(for: photo, file: file), bottom: bottom?.text(for: photo, file: file))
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
    private let ratingLabel = NSTextField(labelWithString: "")
    private let flagView = NSImageView()
    private let missingBadge = NSImageView()
    /// Shown when the last Publish failed for the photo, with why as its tooltip.
    let publishErrorBadge = NSImageView()
    private let copyBadge = NSImageView()
    /// A stack's size on its top photo; clicking it sends `toggleStackFromBadge(_:)` up the responder chain.
    let stackBadge = NSButton()
    private let infoBadge = NSButton()
    private var infoValue: InfoBadge?
    private var stackInfo: StackInfo?
    private let copyLabel = NSTextField(labelWithString: "")
    /// View Options' index number: large and faint in the top left corner, behind the picture.
    private let indexLayer = CAShapeLayer()
    private var indexText = ""
    private let topLabel = NSTextField(labelWithString: "")
    private let bottomLabel = NSTextField(labelWithString: "")
    private var options = GridViewOptions()
    /// Constraints that move with the header and bottom label, with their constants when neither shows.
    private var belowHeader: [(constraint: NSLayoutConstraint, base: CGFloat)] = []
    private var aboveBottomLabel: [(constraint: NSLayoutConstraint, base: CGFloat)] = []
    private var placeholderCenter: NSLayoutConstraint?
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

        flagView.imageScaling = .scaleProportionallyDown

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
        let infoBottom = infoBadge.bottomAnchor.constraint(equalTo: ratingLabel.topAnchor, constant: -4)
        let stackBottom = stackBadge.bottomAnchor.constraint(equalTo: ratingLabel.topAnchor, constant: -4)
        aboveBottomLabel = [(infoBottom, -4), (stackBottom, -4)]
        NSLayoutConstraint.activate([
            topLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            topLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            topLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            bottomLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            bottomLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            bottomLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -19),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderCenter,
            ratingLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            ratingLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            ratingLabel.trailingAnchor.constraint(lessThanOrEqualTo: flagView.leadingAnchor, constant: -4),
            flagView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            flagView.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
            flagView.widthAnchor.constraint(equalToConstant: 12),
            flagView.heightAnchor.constraint(equalToConstant: 12),
            missingTop,
            missingBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            infoBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            infoBottom,
            infoBadge.heightAnchor.constraint(equalToConstant: 14),
            stackBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stackBottom,
            stackBadge.heightAnchor.constraint(equalToConstant: 16),
            copyTop,
            copyBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            copyBadge.widthAnchor.constraint(equalToConstant: 14),
            copyBadge.heightAnchor.constraint(equalToConstant: 14),
            copyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            copyLabel.centerYAnchor.constraint(equalTo: ratingLabel.centerYAnchor),
            copyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: ratingLabel.trailingAnchor, constant: 4),
            copyLabel.trailingAnchor.constraint(lessThanOrEqualTo: flagView.leadingAnchor, constant: -4),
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

    private static let indexFont = NSFont.systemFont(ofSize: 62, weight: .black)

    /// The digits touch the cell's top and left edges.
    private func layoutIndexNumber() {
        let size = indexLayer.path?.boundingBoxOfPath.size ?? .zero
        indexLayer.frame = CGRect(x: 0, y: bounds.height - size.height, width: size.width, height: size.height)
    }

    /// The outline of the digits in `text` with its lower left at the origin, so it can sit exactly in a corner.
    /// Each digit is set by its own shape, half a point from the one before, rather than by the font's
    /// spacing: they're all but touching, whichever digits they are.
    private static func outline(of text: String) -> CGPath {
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
        indexLayer.fillColor = NSColor(white: dark ? 1 : 0, alpha: 0.15).cgColor
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        indexLayer.contentsScale = window?.backingScaleFactor ?? indexLayer.contentsScale
    }

    /// Shows and hides what View Options chooses, and makes room for it.
    func apply(_ options: GridViewOptions) {
        guard options != self.options else { return }
        self.options = options
        ratingLabel.isHidden = !options.showsExtras
        flagView.isHidden = !options.showsExtras || !options.showsFlags
        copyLabel.isHidden = copyName == nil || !options.showsExtras
        indexLayer.isHidden = !options.showsExtras || !options.showsIndexNumber
        for (constraint, base) in belowHeader { constraint.constant = base + options.headerHeight }
        for (constraint, base) in aboveBottomLabel { constraint.constant = base - options.bottomLabelHeight }
        placeholderCenter?.constant = (options.headerHeight - options.footerHeight) / 2
        updateToolTip()
        updateAccessibilityValue()
        updateAppearance()
        needsLayout = true
    }

    func setIndex(_ index: Int?) {
        let text = index.map(String.init) ?? ""
        guard text != indexText else { return }
        indexText = text
        indexLayer.path = Self.outline(of: text)
        indexLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layoutIndexNumber()
        updateAccessibilityValue()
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

    private func updateToolTip() {
        toolTip = options.showsTooltips ? fileNameToolTip : nil
    }

    private func updateAccessibilityValue() {
        let labels = [topLabel, bottomLabel].filter { !$0.isHidden && !$0.stringValue.isEmpty }.map(\.stringValue)
        let extras = (indexLayer.isHidden || indexText.isEmpty ? [] : [indexText]) + labels
        setAccessibilityValue((extras + [
            ratingDescription, flagDescription, colorLabel == .none ? nil : String(localized: "\(colorLabel.title) label"), copyName.map { String(localized: "Virtual copy \($0)") }, infoValue.map { $0.symbol != nil ? String(localized: "Video, \($0.text)") : $0.text }, stackInfo.map { $0.isTop ? String(localized: "Top of a stack of \($0.count)") : String(localized: "In a stack") },
        ].compactMap { $0 }).joined(separator: ", "))
    }

    struct InfoBadge: Equatable {
        var text: String
        var symbol: String?
    }

    func setInfoBadge(_ badge: InfoBadge?) {
        guard badge != infoValue else { return }
        infoValue = badge
        infoBadge.isHidden = badge == nil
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
        stackBadge.isHidden = info?.isTop != true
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
        ratingLabel.stringValue = rating > 0 ? String(repeating: "★", count: rating) : ""
        placeholder.stringValue = fileType
        isRejected = flag == .rejected
        ratingDescription = rating > 0 ? String(localized: "\(rating) stars") : String(localized: "Unrated")
        flagDescription = flag == .unflagged ? nil : flag.title
        updateAccessibilityValue()
        switch flag {
        case .picked:
            flagView.image = NSImage(systemSymbolName: "flag.fill", accessibilityDescription: "Picked")
            flagView.contentTintColor = .labelColor
        case .rejected:
            flagView.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Rejected")
            flagView.contentTintColor = .systemRed
        case .unflagged:
            flagView.image = nil
        }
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
