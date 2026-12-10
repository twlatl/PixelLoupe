import AppKit

/// The range bar of a Luminance or Depth Range mask (RAW-318), as in Lightroom: a bar shading the scale from 0 to
/// 100, a box over the part selected in full with a handle at each end, and a triangle under the bar at each end of
/// the falloff. Dragging a box handle sets the full range, a triangle the falloff, and the box's middle moves the
/// whole range. Outside the range the bar is checkered (nothing selected), fading in over the falloff.
final class MaskRangeBar: NSControl {
    var range = PhotoAdjustments.RangeSelection.all {
        didSet { if range != oldValue { needsDisplay = true; updateAccessibilityValue() } }
    }
    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }
    /// While dragging (`isFinal` false), and once when let go.
    var onChange: ((_ range: PhotoAdjustments.RangeSelection, _ isFinal: Bool) -> Void)?

    /// The bar's shading from 0 to 1: dark to light.
    var colors: (low: NSColor, high: NSColor) = (.black, .white) { didSet { needsDisplay = true } }

    enum Part: Equatable { case lower, lowerFull, upperFull, upper, middle }

    private var drag: (part: Part, startX: CGFloat, original: PhotoAdjustments.RangeSelection)?
    private static let barHeight: CGFloat = 16
    private static let triangle: CGFloat = 6
    /// Room at either end for the box's handles.
    private static let inset: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        updateAccessibilityValue()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.barHeight + Self.triangle + 4) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The bar, without the triangles below it.
    var barRect: CGRect { CGRect(x: Self.inset, y: 1, width: max(bounds.width - Self.inset * 2, 1), height: Self.barHeight) }

    /// Where `value` (0…1) is across the bar.
    func x(of value: Double) -> CGFloat { barRect.minX + CGFloat(value.clamped(to: 0...1)) * barRect.width }

    private func value(at x: CGFloat) -> Double { Double((x - barRect.minX) / barRect.width).clamped(to: 0...1) }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // Dimmed until there's a range to edit.
        if !isEnabled { NSGraphicsContext.current?.cgContext.setAlpha(0.5) }
        let bar = barRect
        let range = range.normalized
        let outline = NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3)

        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        // Nothing selected: a checkerboard, as for transparency.
        NSColor.controlBackgroundColor.setFill()
        bar.fill()
        NSColor.separatorColor.setFill()
        let square: CGFloat = 4
        var row = 0
        var y = bar.minY
        while y < bar.maxY {
            var x = bar.minX + (row % 2 == 0 ? 0 : square)
            while x < bar.maxX {
                CGRect(x: x, y: y, width: square, height: square).fill()
                x += square * 2
            }
            y += square
            row += 1
        }
        // The scale's shading over it, faded by how much of each level is selected.
        let steps = max(Int(bar.width / 2), 2)
        for step in 0..<steps {
            let t = (Double(step) + 0.5) / Double(steps)
            let weight = range.weight(t)
            guard weight > 0 else { continue }
            let color = colors.low.blended(withFraction: t, of: colors.high) ?? colors.high
            color.withAlphaComponent(weight).setFill()
            CGRect(x: bar.minX + CGFloat(step) * bar.width / CGFloat(steps), y: bar.minY, width: bar.width / CGFloat(steps) + 0.5,
                   height: bar.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        outline.lineWidth = 1
        outline.stroke()

        // The full range's box, with a handle at each end and a dot to drag it by in the middle.
        let box = CGRect(x: x(of: range.lowerFull), y: bar.minY - 1, width: max(x(of: range.upperFull) - x(of: range.lowerFull), 1),
                         height: bar.height + 2)
        let boxPath = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        boxPath.lineWidth = 2
        NSColor.labelColor.setStroke()
        boxPath.stroke()
        for edge in [box.minX, box.maxX] {
            let handle = NSBezierPath(roundedRect: CGRect(x: edge - 2.5, y: bar.midY - 5, width: 5, height: 10), xRadius: 1, yRadius: 1)
            NSColor.controlColor.setFill()
            handle.fill()
            NSColor.labelColor.setStroke()
            handle.lineWidth = 1
            handle.stroke()
        }
        if box.width > 12 {
            let dot = NSBezierPath(ovalIn: CGRect(x: box.midX - 3, y: bar.midY - 3, width: 6, height: 6))
            NSColor.labelColor.setStroke()
            dot.lineWidth = 1.2
            dot.stroke()
        }

        // The falloff's triangles under the bar.
        for value in [range.lower, range.upper] {
            let x = x(of: value), top = bar.maxY + 1
            let path = NSBezierPath()
            path.move(to: CGPoint(x: x, y: top))
            path.line(to: CGPoint(x: x + Self.triangle, y: top + Self.triangle))
            path.line(to: CGPoint(x: x - Self.triangle, y: top + Self.triangle))
            path.close()
            NSColor.secondaryLabelColor.setFill()
            path.fill()
        }
    }

    // MARK: Dragging

    /// What a press at `point` grabs: a triangle below the bar, a box handle, or the box's middle.
    func part(at point: CGPoint) -> Part? {
        let range = range.normalized
        let tolerance: CGFloat = 6
        if point.y > barRect.maxY {
            let lower = abs(point.x - x(of: range.lower)), upper = abs(point.x - x(of: range.upper))
            guard min(lower, upper) <= tolerance + 2 else { return nil }
            // Both at one place: the one that can move that way.
            if lower == upper { return point.x < x(of: range.lower) ? .lower : .upper }
            return lower < upper ? .lower : .upper
        }
        let lowerFull = abs(point.x - x(of: range.lowerFull)), upperFull = abs(point.x - x(of: range.upperFull))
        if min(lowerFull, upperFull) <= tolerance {
            if lowerFull == upperFull { return point.x < x(of: range.lowerFull) ? .lowerFull : .upperFull }
            return lowerFull < upperFull ? .lowerFull : .upperFull
        }
        if point.x > x(of: range.lowerFull), point.x < x(of: range.upperFull) { return .middle }
        return nil
    }

    /// `original` with `part` dragged by `delta` (0…1 of the scale).
    static func drag(_ part: Part, of original: PhotoAdjustments.RangeSelection, by delta: Double) -> PhotoAdjustments.RangeSelection {
        var range = original.normalized
        func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }
        switch part {
        case .lower:
            range.lower = rounded((range.lower + delta).clamped(to: 0...range.lowerFull))
        case .upper:
            range.upper = rounded((range.upper + delta).clamped(to: range.upperFull...1))
        case .lowerFull:
            // The triangle stays put unless the box's end is dragged past it.
            range.lowerFull = rounded((range.lowerFull + delta).clamped(to: 0...range.upperFull))
            range.lower = min(range.lower, range.lowerFull)
        case .upperFull:
            range.upperFull = rounded((range.upperFull + delta).clamped(to: range.lowerFull...1))
            range.upper = max(range.upper, range.upperFull)
        case .middle:
            // The whole range moves together, as far as the scale's ends allow.
            let shift = delta.clamped(to: -range.lower...(1 - range.upper))
            range = .init(lower: rounded(range.lower + shift), lowerFull: rounded(range.lowerFull + shift),
                          upperFull: rounded(range.upperFull + shift), upper: rounded(range.upper + shift))
        }
        return range.normalized
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let part = part(at: point) else { return }
        drag = (part, point.x, range)
    }

    override func mouseDragged(with event: NSEvent) { update(with: event, isFinal: false) }

    override func mouseUp(with event: NSEvent) {
        update(with: event, isFinal: true)
        drag = nil
    }

    private func update(with event: NSEvent, isFinal: Bool) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        let moved = Self.drag(drag.part, of: drag.original, by: Double((point.x - drag.startX) / barRect.width))
        guard moved != range || isFinal else { return }
        range = moved
        onChange?(moved, isFinal)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    // MARK: Labels

    /// The left label: where the falloff starts / where the full range starts, 0…100 (Lightroom's "0/0").
    var lowerLabel: String { String(format: "%.0f/%.0f", range.normalized.lower * 100, range.normalized.lowerFull * 100) }
    /// The right label: where the full range ends / where the falloff ends ("100/100").
    var upperLabel: String { String(format: "%.0f/%.0f", range.normalized.upperFull * 100, range.normalized.upper * 100) }

    private func updateAccessibilityValue() {
        setAccessibilityValueDescription(String(localized: "\(lowerLabel) to \(upperLabel)"))
        setAccessibilityValue(String(localized: "\(lowerLabel) to \(upperLabel)"))
    }
}
