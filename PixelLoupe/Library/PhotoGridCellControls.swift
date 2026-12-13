import AppKit

/// What a grid cell's clickable items ask for (View Options, RAW-344).
enum PhotoGridCellAction: Equatable {
    case toggleFlag
    case setRating(Int)
    case setColorLabel(ColorLabel)
    case rotate(PhotoAdjustments.OrientationChange)
    case showBadge(PhotoGridBadge)
}

/// Carries out a cell's clickable items. A cell without one (the filmstrip's) has none.
protocol PhotoGridCellActions: AnyObject {
    func photoCell(_ cell: PhotoGridCellView, perform action: PhotoGridCellAction)
}

/// Lightroom's thumbnail badges: what's been done to a photo. Clicking one goes there.
enum PhotoGridBadge: CaseIterable, Equatable {
    case keywords, collection, location, cropped, developed

    var symbol: String {
        switch self {
        case .keywords: "tag.fill"
        case .collection: "rectangle.stack.fill"
        case .location: "mappin"
        case .cropped: "crop"
        case .developed: "slider.horizontal.3"
        }
    }

    var title: String {
        switch self {
        case .keywords: String(localized: "Has keywords")
        case .collection: String(localized: "In a collection")
        case .location: String(localized: "Has a location")
        case .cropped: String(localized: "Cropped")
        case .developed: String(localized: "Has Develop edits")
        }
    }

    /// The badges `photo` earns, from the catalog alone.
    static func badges(for photo: Photo) -> [PhotoGridBadge] {
        allCases.filter { badge in
            switch badge {
            case .keywords: !photo.tags.isEmpty
            case .collection: !photo.collections.isEmpty
            case .location: photo.hasGPS
            case .cropped: photo.isCropped
            case .developed:
                photo.adjustmentsData != nil && {
                    // Cropping has its own badge, and turning a photo isn't developing it.
                    var adjustments = photo.adjustments
                    adjustments.crop = PhotoAdjustments.Crop()
                    adjustments.orientation = PhotoAdjustments().orientation
                    return adjustments != PhotoAdjustments()
                }()
            }
        }
    }
}

/// A small borderless button in a cell. Outside the Library grid it lets clicks through to the cell.
final class CellButton: NSButton {
    var isClickable = false
    var onClick: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        refusesFirstResponder = true
        target = self
        action = #selector(clicked)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Sets the symbol, its color, and what the button is called.
    func show(_ symbol: String, color: NSColor, label: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        contentTintColor = color
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isClickable ? super.hitTest(point) : nil
    }

    @objc private func clicked() {
        onClick?()
    }
}

/// A cell's stars. Where it's clickable, clicking the third star asks for three.
final class CellRatingLabel: NSTextField {
    var isClickable = false
    var onClickStar: ((Int) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        isClickable && !stringValue.isEmpty ? super.hitTest(point) : nil
    }

    /// Not passed to `super`, so the click neither selects nor drags the cell.
    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        // The text field insets its text by two points.
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: 10)]
        let characters = stringValue.map(String.init)
        let star = (1...max(1, characters.count)).first {
            x <= 2 + (characters.prefix($0).joined() as NSString).size(withAttributes: attributes).width
        }
        // The spaces between the empty places aren't places of their own.
        onClickStar?(characters.prefix(star ?? characters.count).filter { $0 != " " }.count)
    }
}
