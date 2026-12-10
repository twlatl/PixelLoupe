import AppKit

/// The vectorscope under the histogram: a hue ring with the primaries and secondaries marked, the
/// skin tone line, and the photo's colors plotted inside. The pop-up in the corner picks the color
/// space it plots in.
///
/// As in Lightroom Classic, hovering a color's dot enlarges it and names it, and hovering the skin
/// tone slice brightens it and labels it String(localized: "Skin").
final class VectorscopeView: NSView {
    var vectorscope: Vectorscope? {
        didSet {
            guard vectorscope != oldValue else { return }
            plotImage = vectorscope?.image()
            needsDisplay = true
            setAccessibilityValue(vectorscope == nil ? String(localized: "No photo") : nil)
        }
    }

    var colorSpace = VectorscopeColorSpace.sRGB {
        didSet {
            guard colorSpace != oldValue else { return }
            colorSpacePopUp.selectItem(at: VectorscopeColorSpace.allCases.firstIndex(of: colorSpace) ?? 0)
            needsDisplay = true
        }
    }

    /// The pop-up picked a color space.
    var onColorSpaceChange: (VectorscopeColorSpace) -> Void = { _ in }

    private let colorSpacePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var plotImage: CGImage?

    /// What's under the pointer.
    enum Hover: Equatable {
        /// One of ``VectorscopeColorSpace/targets``, by index.
        case target(Int)
        case skin
    }

    private(set) var hover: Hover? {
        didSet { if hover != oldValue { needsDisplay = true } }
    }

    private static let dotRadius: CGFloat = 4.5
    private static let hoveredDotRadius: CGFloat = 7

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(localized: "Vectorscope"))
        setAccessibilityIdentifier("vectorscope")
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        colorSpacePopUp.addItems(withTitles: VectorscopeColorSpace.allCases.map(\.title))
        colorSpacePopUp.controlSize = .small
        colorSpacePopUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        colorSpacePopUp.isBordered = false
        colorSpacePopUp.target = self
        colorSpacePopUp.action = #selector(colorSpaceChosen(_:))
        colorSpacePopUp.setAccessibilityLabel(String(localized: "Vectorscope color space"))
        colorSpacePopUp.setAccessibilityIdentifier("vectorscopeColorSpace")
        colorSpacePopUp.toolTip = String(localized: "The color space the vectorscope plots in")
        colorSpacePopUp.translatesAutoresizingMaskIntoConstraints = false
        addSubview(colorSpacePopUp)
        NSLayoutConstraint.activate([
            colorSpacePopUp.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            colorSpacePopUp.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
        // Lightroom's proportions: a little shorter than wide. Gives way when the sidebar is short, so
        // the tool panels below keep their room (down to a small scope).
        let height = heightAnchor.constraint(equalTo: widthAnchor, multiplier: 0.8)
        height.priority = Priority.proportions
        height.isActive = true
        let smallest = heightAnchor.constraint(greaterThanOrEqualToConstant: 120)
        smallest.priority = Priority.smallest
        smallest.isActive = true
        let largest = heightAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8)
        largest.isActive = true
    }

    /// How the scope's height gives way on a short screen, all below the window's own size
    /// (`windowSizeStayPut`, 500) so the sidebar never grows the window: the scope keeps a smallest
    /// size first, then the tool panel below keeps its room, then the scope keeps its proportions.
    enum Priority {
        static let smallest = NSLayoutConstraint.Priority(495)
        static let panelRoom = NSLayoutConstraint.Priority(490)
        static let proportions = NSLayoutConstraint.Priority(480)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func colorSpaceChosen(_ sender: NSPopUpButton) {
        let chosen = VectorscopeColorSpace.allCases[max(0, sender.indexOfSelectedItem)]
        guard chosen != colorSpace else { return }
        colorSpace = chosen
        onColorSpaceChange(chosen)
    }

    // MARK: - Geometry

    /// Where everything sits for the view's current size and color space.
    private struct Layout {
        let plotRect: CGRect
        let center: CGPoint
        let rim: CGFloat
        let targets: [(angle: Double, radius: Double)]
        let rimChroma: Double
        let skin: (line: Double, range: ClosedRange<Double>)

        func point(angle: Double, radius: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }

        func dot(_ index: Int) -> CGPoint { point(angle: targets[index].angle, radius: rim) }

        /// Where the person at the end of the skin tone line is drawn.
        var skinIcon: CGPoint { point(angle: skin.line, radius: rim + 13) }
    }

    private var layout: Layout {
        let side = min(bounds.width, bounds.height)
        let plotRect = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        return Layout(plotRect: plotRect, center: CGPoint(x: plotRect.midX, y: plotRect.midY), rim: side * Vectorscope.rimFraction / 2,
                      targets: colorSpace.targetPolar, rimChroma: colorSpace.rimChroma, skin: colorSpace.skinToneAngles)
    }

    /// The dot or the skin tone slice at `point` (view coordinates).
    func hover(at point: CGPoint) -> Hover? {
        let layout = layout
        guard layout.rim > 0 else { return nil }
        if let index = layout.targets.indices.min(by: { layout.dot($0).distance(to: point) < layout.dot($1).distance(to: point) }),
           layout.dot(index).distance(to: point) <= Self.hoveredDotRadius + 2 {
            return .target(index)
        }
        if layout.skinIcon.distance(to: point) <= 10 { return .skin }
        let distance = layout.center.distance(to: point)
        guard distance > 6, distance <= layout.rim + 2 else { return nil }
        var angle = atan2(point.y - layout.center.y, point.x - layout.center.x)
        // The slice's angles may run past π; bring the pointer's into the same turn.
        while angle < layout.skin.range.lowerBound { angle += 2 * .pi }
        return layout.skin.range.contains(angle) ? .skin : nil
    }

    // MARK: - Hovering

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        hover = hover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hover = hover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
    }

    // MARK: - Accessibility

    override func accessibilityChildren() -> [Any]? {
        let layout = layout
        var children: [Any] = [colorSpacePopUp]
        for (index, target) in VectorscopeColorSpace.targets.enumerated() {
            let dot = layout.dot(index)
            let r = Self.hoveredDotRadius
            children.append(NSAccessibilityElement.part(label: target.name, frame: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r), in: self))
        }
        let icon = layout.skinIcon
        children.append(NSAccessibilityElement.part(label: String(localized: "Skin tone line"), frame: CGRect(x: icon.x - 8, y: icon.y - 8, width: 16, height: 16), in: self))
        return children
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
        let layout = layout
        let center = layout.center, rim = layout.rim, skin = layout.skin

        // The disc inside the ring, a shade darker.
        context.setFillColor((dark ? NSColor(white: 0.10, alpha: 1) : NSColor(white: 0.80, alpha: 1)).cgColor)
        context.fillEllipse(in: CGRect(x: center.x - rim, y: center.y - rim, width: rim * 2, height: rim * 2))

        // The skin tone slice and line (brighter while hovered), with a person at its end.
        let skinHovered = hover == .skin
        context.saveGState()
        context.move(to: center)
        context.addArc(center: center, radius: rim, startAngle: skin.range.lowerBound, endAngle: skin.range.upperBound, clockwise: false)
        context.closePath()
        context.setFillColor(NSColor.labelColor.withAlphaComponent(skinHovered ? 0.2 : (dark ? 0.07 : 0.09)).cgColor)
        context.fillPath()
        context.move(to: center)
        context.addLine(to: layout.point(angle: skin.line, radius: rim))
        context.setStrokeColor(NSColor.labelColor.withAlphaComponent(skinHovered ? 1 : 0.6).cgColor)
        context.setLineWidth(skinHovered ? 1.5 : 1)
        context.strokePath()
        context.restoreGState()
        if let person = NSImage(systemSymbolName: "person.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular)
                .applying(.init(paletteColors: [skinHovered ? .labelColor : .secondaryLabelColor]))) {
            let size = person.size
            let icon = layout.skinIcon
            person.draw(in: CGRect(x: icon.x - size.width / 2, y: icon.y - size.height / 2, width: size.width, height: size.height))
        }

        // Dashed lines through the center to each dot.
        context.saveGState()
        context.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [3, 2.5])
        for index in layout.targets.indices {
            context.move(to: center)
            context.addLine(to: layout.dot(index))
        }
        context.strokePath()
        context.restoreGState()

        // The photo's colors.
        if let plotImage, vectorscope?.colorSpace == colorSpace {
            context.saveGState()
            context.interpolationQuality = .high
            context.draw(plotImage, in: layout.plotRect)
            context.restoreGState()
        }

        // A short solid tick across each line where the color at 75% saturation sits.
        context.saveGState()
        context.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.7).cgColor)
        context.setLineWidth(1.25)
        context.setLineCap(.round)
        for target in layout.targets {
            let tick = layout.point(angle: target.angle, radius: rim * CGFloat(VectorscopeColorSpace.tickSaturation * target.radius / layout.rimChroma))
            let across = target.angle + .pi / 2
            context.move(to: CGPoint(x: tick.x - 3.5 * cos(across), y: tick.y - 3.5 * sin(across)))
            context.addLine(to: CGPoint(x: tick.x + 3.5 * cos(across), y: tick.y + 3.5 * sin(across)))
        }
        context.strokePath()
        context.restoreGState()

        // The hue ring: each dot's color at its angle, blending between them.
        let colors = VectorscopeColorSpace.targets.map { target in
            NSColor(colorSpace: NSColorSpace(cgColorSpace: colorSpace.imageColorSpace) ?? .sRGB,
                    components: [target.rgb.0, target.rgb.1, target.rgb.2, 1].map { CGFloat($0) }, count: 4)
        }
        context.saveGState()
        context.setLineWidth(2)
        let steps = 180
        for step in 0..<steps {
            let start = Double(step) / Double(steps) * 2 * .pi, end = Double(step + 1) / Double(steps) * 2 * .pi
            context.setStrokeColor(ringColor(at: (start + end) / 2, targets: layout.targets, colors: colors).cgColor)
            context.addArc(center: center, radius: rim, startAngle: start, endAngle: end + 0.01, clockwise: false)
            context.strokePath()
        }
        context.restoreGState()

        // The dots on the ring; the hovered one larger.
        for (index, color) in colors.enumerated() {
            let dot = layout.dot(index)
            let r = hover == .target(index) ? Self.hoveredDotRadius : Self.dotRadius
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r))
        }

        // A small cross at the center (no color).
        context.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
        context.setLineWidth(1)
        context.move(to: CGPoint(x: center.x - 3, y: center.y))
        context.addLine(to: CGPoint(x: center.x + 3, y: center.y))
        context.move(to: CGPoint(x: center.x, y: center.y - 3))
        context.addLine(to: CGPoint(x: center.x, y: center.y + 3))
        context.strokePath()

        // The hovered item's name, beside it and away from the center.
        switch hover {
        case .target(let index)?:
            drawLabel(VectorscopeColorSpace.targets[index].name, beside: layout.dot(index),
                      outward: layout.targets[index].angle, clearance: Self.hoveredDotRadius + 3)
        case .skin?:
            drawLabel(String(localized: "Skin"), beside: layout.skinIcon, outward: skin.line, clearance: 9)
        case nil:
            break
        }
    }

    /// A small tooltip-style label next to `point`, pushed out along `outward` and kept in the view.
    private func drawLabel(_ text: String, beside point: CGPoint, outward angle: Double, clearance: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.windowBackgroundColor,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        let size = CGSize(width: textSize.width + 10, height: textSize.height + 4)
        // Far enough along the outward direction that the box clears the dot, whichever side it's on.
        let direction = CGVector(dx: cos(angle), dy: sin(angle))
        let reach = clearance + abs(direction.dx) * size.width / 2 + abs(direction.dy) * size.height / 2
        var frame = CGRect(x: point.x + direction.dx * reach - size.width / 2, y: point.y + direction.dy * reach - size.height / 2,
                           width: size.width, height: size.height)
        frame.origin.x = frame.origin.x.clamped(to: 2...max(2, bounds.width - size.width - 2))
        frame.origin.y = frame.origin.y.clamped(to: 2...max(2, bounds.height - size.height - 2))
        NSColor.labelColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3).fill()
        string.draw(at: CGPoint(x: frame.minX + 5, y: frame.minY + 2))
    }

    /// The ring's color at `angle`: between the two dots either side of it.
    private func ringColor(at angle: Double, targets: [(angle: Double, radius: Double)], colors: [NSColor]) -> NSColor {
        func normalized(_ a: Double) -> Double { let r = a.truncatingRemainder(dividingBy: 2 * .pi); return r < 0 ? r + 2 * .pi : r }
        let sorted = zip(targets.map { normalized($0.angle) }, colors).sorted { $0.0 < $1.0 }
        let a = normalized(angle)
        for (index, (start, startColor)) in sorted.enumerated() {
            let (next, nextColor) = sorted[(index + 1) % sorted.count]
            let end = next > start ? next : next + 2 * .pi
            let position = a >= start ? a : a + 2 * .pi
            if position >= start, position <= end {
                let fraction = CGFloat((position - start) / max(end - start, 0.0001))
                return startColor.usingColorSpace(.sRGB)?.blended(withFraction: fraction, of: nextColor.usingColorSpace(.sRGB) ?? nextColor) ?? startColor
            }
        }
        return sorted.first?.1 ?? .gray
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}

private extension NSAccessibilityElement {
    /// A labelled, non-interactive part of a custom view.
    static func part(label: String, frame: CGRect, in view: NSView) -> NSAccessibilityElement {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.image)
        element.setAccessibilityLabel(label)
        element.setAccessibilityParent(view)
        element.setAccessibilityFrameInParentSpace(frame)
        return element
    }
}
