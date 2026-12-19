import AppKit
import CoreImage

/// Lightroom's Before/After views of the Develop preview (View ▸ Before/After): the photo as it
/// was before any edits next to it as edited, or in its place.
enum BeforeAfterView: Int, CaseIterable {
    /// Before on the left, after on the right (Y).
    case leftRight
    /// Before above, after below (⌥Y).
    case topBottom
    /// The photo before any edits in place of the edited one (\).
    case beforeOnly
    /// One photo, before left of a line down the middle and after right of it (⇧Y).
    case split
    /// A Super Resolution result against its original enlarged the ordinary way, with a line to drag (RAW-317).
    case original

    var title: String {
        switch self {
        case .leftRight: String(localized: "Left/Right")
        case .topBottom: String(localized: "Top/Bottom")
        case .beforeOnly: String(localized: "Before Only")
        case .split: String(localized: "Split Screen")
        case .original: String(localized: "Original/Super Resolution")
        }
    }

    /// Whether the before and after are two photos, each in its own pane.
    var isSideBySide: Bool { self == .leftRight || self == .topBottom }

    /// The before and after panes of a side-by-side view in `bounds` (origin bottom-left), `gap`
    /// apart; `nil` for the views that show one photo.
    func panes(in bounds: CGRect, gap: CGFloat) -> (before: CGRect, after: CGRect)? {
        switch self {
        case .leftRight:
            let width = ((bounds.width - gap) / 2).rounded(.down)
            return (
                CGRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height),
                CGRect(x: bounds.maxX - width, y: bounds.minY, width: width, height: bounds.height)
            )
        case .topBottom:
            let height = ((bounds.height - gap) / 2).rounded(.down)
            return (
                CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height),
                CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
            )
        case .beforeOnly, .split, .original:
            return nil
        }
    }
}

/// What a Develop preview shows of the photo.
enum BeforeAfterContent {
    case after
    case before
    /// Before left of the middle, after right of it.
    case split
    /// The original of a Super Resolution result, placed like it and shown left of the draggable line.
    case original
    /// The SDR rendition of a photo edited in HDR, placed like it and shown right of the draggable line.
    case standard

    /// `before` and `after` (the same photo rendered alike) combined as this content. `before` is
    /// stretched to `after`'s extent if it differs, so the halves of a split always line up.
    func compose(before: CIImage, after: CIImage) -> CIImage {
        guard self != .after, self != .original, self != .standard else { return after }
        var before = before
        let extent = after.extent
        if before.extent != extent, !before.extent.isEmpty, !extent.isEmpty, !extent.isInfinite {
            before = before
                .transformed(by: CGAffineTransform(translationX: -before.extent.minX, y: -before.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: extent.width / before.extent.width, y: extent.height / before.extent.height))
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        }
        guard self == .split else { return before }
        let left = CGRect(x: extent.minX, y: extent.minY, width: (extent.width / 2).rounded(), height: extent.height)
        return before.cropped(to: left).composited(over: after)
    }
}

extension PhotoAdjustments {
    /// The settings the Before views show: none of the edits, but framed as now (orientation, crop
    /// and straightening, and the Transform sliders), so before and after line up.
    var before: PhotoAdjustments {
        var before = PhotoAdjustments()
        before.orientation = orientation
        before.crop = crop
        before.transform = transform
        return before
    }
}

/// Labels the Before/After views over the Develop preview ("Before", "After" in Liquid Glass) and
/// draws Split Screen's dividing line. It never takes clicks.
final class BeforeAfterOverlayView: NSView {
    /// Where the photos are shown (points, only their visible parts).
    enum Arrangement: Equatable {
        case sideBySide(before: CGRect, after: CGRect)
        /// `photo` is the visible part of the photo; the line is at `dividerX`.
        case split(photo: CGRect, dividerX: CGFloat)
        case beforeOnly(photo: CGRect)
        /// The original left of a line that can be dragged, the Super Resolution result right of it.
        case original(photo: CGRect, dividerX: CGFloat)
        /// A photo edited in HDR left of a line that can be dragged, its SDR rendition right of it (RAW-350).
        case renditions(photo: CGRect, dividerX: CGFloat)

        /// The photo and the line, where the line can be dragged.
        var draggable: (photo: CGRect, dividerX: CGFloat)? {
            switch self {
            case .original(let photo, let dividerX), .renditions(let photo, let dividerX): (photo, dividerX)
            default: nil
            }
        }
    }

    var arrangement: Arrangement? {
        didSet {
            guard arrangement != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Where the draggable line was dragged to, as a fraction of the photo's visible width.
    var onDrag: ((CGFloat) -> Void)?

    private let beforeLabel = BeforeAfterLabel(title: String(localized: "Before"))
    private let afterLabel = BeforeAfterLabel(title: String(localized: "After"))
    private let originalLabel = BeforeAfterLabel(title: String(localized: "Original"))
    private let enhancedLabel = BeforeAfterLabel(title: String(localized: "Super Resolution"))
    // The same in every language.
    private let hdrLabel = BeforeAfterLabel(title: "HDR")
    private let sdrLabel = BeforeAfterLabel(title: "SDR")
    private var labels: [BeforeAfterLabel] { [beforeLabel, afterLabel, originalLabel, enhancedLabel, hdrLabel, sdrLabel] }
    /// How far from the draggable line a click still takes hold of it.
    private static let grabWidth: CGFloat = 8
    private static let inset: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        for label in labels {
            label.isHidden = true
            addSubview(label)
        }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Only the draggable line takes clicks; everything else goes to the photo beneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let grabRect, grabRect.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    private var grabRect: CGRect? {
        guard let (photo, dividerX) = arrangement?.draggable else { return nil }
        return CGRect(x: dividerX - Self.grabWidth, y: photo.minY, width: Self.grabWidth * 2, height: photo.height)
    }

    override func resetCursorRects() {
        if let grabRect { addCursorRect(grabRect, cursor: .columnResize) }
    }

    override func mouseDown(with event: NSEvent) { drag(event) }
    override func mouseDragged(with event: NSEvent) { drag(event) }

    private func drag(_ event: NSEvent) {
        guard let (photo, _) = arrangement?.draggable, photo.width > 0 else { return }
        onDrag?((convert(event.locationInWindow, from: nil).x - photo.minX) / photo.width)
    }

    // VoiceOver moves the line in tenths.
    override func accessibilityPerformIncrement() -> Bool { nudge(0.1) }
    override func accessibilityPerformDecrement() -> Bool { nudge(-0.1) }

    private func nudge(_ step: CGFloat) -> Bool {
        guard let (photo, dividerX) = arrangement?.draggable, photo.width > 0 else { return false }
        onDrag?((dividerX - photo.minX) / photo.width + step)
        return true
    }

    /// The labels shown (for tests).
    var shownLabels: [String] {
        labels.filter { !$0.isHidden }.map(\.title)
    }

    override func layout() {
        super.layout()
        // Those the arrangement has are placed, and shown, below.
        for label in labels { label.isHidden = true }
        setAccessibilityElement(arrangement?.draggable != nil)
        if let (photo, dividerX) = arrangement?.draggable {
            setAccessibilityRole(.slider)
            setAccessibilityValue(photo.width > 0 ? Int(((dividerX - photo.minX) / photo.width * 100).rounded()) : 0)
            if case .renditions = arrangement {
                setAccessibilityLabel(String(localized: "HDR and SDR divider"))
            } else {
                setAccessibilityLabel(String(localized: "Original and Super Resolution divider"))
            }
        }
        window?.invalidateCursorRects(for: self)
        switch arrangement {
        case .sideBySide(let before, let after)?:
            place(beforeLabel, topLeftOf: before)
            place(afterLabel, topLeftOf: after)
        case .split(let photo, let dividerX)?:
            place(beforeLabel, topLeftOf: CGRect(x: photo.minX, y: photo.minY, width: max(dividerX - photo.minX, 0), height: photo.height))
            place(afterLabel, topRightOf: CGRect(x: dividerX, y: photo.minY, width: max(photo.maxX - dividerX, 0), height: photo.height))
        case .beforeOnly(let photo)?:
            place(beforeLabel, topLeftOf: photo)
        case .original(let photo, let dividerX)?:
            place(originalLabel, topLeftOf: CGRect(x: photo.minX, y: photo.minY, width: max(dividerX - photo.minX, 0), height: photo.height))
            place(enhancedLabel, topRightOf: CGRect(x: dividerX, y: photo.minY, width: max(photo.maxX - dividerX, 0), height: photo.height))
        case .renditions(let photo, let dividerX)?:
            place(hdrLabel, topLeftOf: CGRect(x: photo.minX, y: photo.minY, width: max(dividerX - photo.minX, 0), height: photo.height))
            place(sdrLabel, topRightOf: CGRect(x: dividerX, y: photo.minY, width: max(photo.maxX - dividerX, 0), height: photo.height))
        case nil:
            break
        }
    }

    private func place(_ label: BeforeAfterLabel, topLeftOf rect: CGRect) {
        let size = label.fittingSize
        place(label, CGRect(x: rect.minX + Self.inset, y: rect.maxY - Self.inset - size.height, width: size.width, height: size.height), in: rect)
    }

    private func place(_ label: BeforeAfterLabel, topRightOf rect: CGRect) {
        let size = label.fittingSize
        place(label, CGRect(x: rect.maxX - Self.inset - size.width, y: rect.maxY - Self.inset - size.height, width: size.width, height: size.height), in: rect)
    }

    /// Shows the label at `frame` if it fits in `rect` (it doesn't when that part of the photo is off screen).
    private func place(_ label: BeforeAfterLabel, _ frame: CGRect, in rect: CGRect) {
        label.frame = frame.integral
        label.isHidden = !rect.contains(frame)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shown: (CGRect, CGFloat)? = switch arrangement {
        case .split(let photo, let dividerX)?: (photo, dividerX)
        default: arrangement?.draggable
        }
        guard let (photo, dividerX) = shown, photo.minX <= dividerX, dividerX <= photo.maxX else { return }
        // White with a dark edge, so the line shows on any photo in either appearance.
        let line = CGRect(x: dividerX - 1, y: photo.minY, width: 2, height: photo.height)
        NSColor.black.withAlphaComponent(0.35).setFill()
        line.insetBy(dx: -1, dy: 0).fill()
        NSColor.white.setFill()
        line.fill()
        // A grip on the line that can be dragged.
        if arrangement?.draggable != nil {
            let grip = CGRect(x: dividerX - 5, y: photo.midY - 18, width: 10, height: 36)
            let path = NSBezierPath(roundedRect: grip, xRadius: 5, yRadius: 5)
            path.fill()
            NSColor.black.withAlphaComponent(0.35).setStroke()
            path.stroke()
        }
    }
}

/// A "Before" or "After" label, in Liquid Glass since it floats over the photo.
private final class BeforeAfterLabel: NSView {
    let title: String
    private let glass = NSGlassEffectView()

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        // Padded in a container: the glass sizes its content view to fit.
        let content = NSView()
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4),
        ])
        glass.contentView = content
        glass.cornerRadius = 11
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
