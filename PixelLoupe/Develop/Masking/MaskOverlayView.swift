import AppKit

/// The selected mask's shapes drawn over the Develop preview, with handles to drag: a linear
/// gradient's zero and full lines (and the band between), a radial gradient's edge, feather and
/// rotation handle. On a brush mask, dragging paints (⌥-dragging erases) and the pointer shows the brush; on a
/// Subject or Background mask, the brush refines it (adds, or with ⌥ takes away). On a Color, Luminance or Depth
/// Range mask the pointer is an eyedropper: a click samples the photo there, a drag the rectangle dragged out. While
/// the brush is active, swiping up or down with two fingers sizes it (with ⇧, softens it). Holding Space turns the
/// pointer into a hand that moves a zoomed photo around, whatever the mask. Holding ⌘⇧ turns the pointer into a magnifier, and dragging
/// right zooms in and left zooms out around where the drag began (Lightroom's scrubby zoom), whatever the mask.
final class MaskOverlayView: NSView {
    /// Where the photo's whole frame is, which the masks are placed on: past the photo shown when it's
    /// cropped, and turned when it's straightened.
    var previewFrame = PreviewFrame.zero { didSet { needsDisplay = true } }
    /// The photo's whole frame in view points, unrotated.
    var frameRect: CGRect {
        get { previewFrame.rect }
        set { previewFrame = PreviewFrame(rect: newValue) }
    }
    var adjustment: PhotoAdjustments.LocalAdjustment? { didSet { needsDisplay = true } }
    /// Called with the adjustment while a handle is dragged or a stroke painted (`isFinal` on mouse up).
    var onChange: ((_ adjustment: PhotoAdjustments.LocalAdjustment, _ isFinal: Bool, _ actionName: String) -> Void)?
    /// What the next brush stroke is painted with.
    var brush = MaskGeometry.BrushSettings() { didSet { needsDisplay = true } }
    /// The brush was sized or softened with a swipe.
    var onBrushChange: ((MaskGeometry.BrushSettings) -> Void)?
    /// A drag with Space held (or, zoomed, off the gradients' handles), in points, to move the zoomed photo.
    var onPan: ((CGVector) -> Void)?
    /// Whether the photo is zoomed: a drag off the handles moves it, and the pointer there is a hand.
    var isZoomed: () -> Bool = { false }
    /// Space is held: the pointer is a hand, and dragging pans instead of painting, sampling or moving a handle.
    var isHandHeld = false {
        didSet {
            guard isHandHeld != oldValue else { return }
            // Where the pointer is now: it may not have moved since Space went down.
            if let window { pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil) }
            if let pointer, bounds.contains(pointer), !isHidden { setPointerCursor(at: pointer) }
            needsDisplay = true
        }
    }
    /// Whether the hand has moved the photo since Space went down (a tap without a drag toggles the zoom).
    private(set) var didPanWithHand = false

    /// Space went down: the hand, until it's let go.
    func beginHand() {
        didPanWithHand = false
        isHandHeld = true
    }
    /// Whether Space is still down (it can be let go in another window, out of sight of the key handler).
    var isSpaceDown: () -> Bool = { CGEventSource.keyState(.combinedSessionState, key: 49) }
    /// A click on empty space (to pick another mask or clear the selection).
    var onClickEmpty: (() -> Void)?
    /// The range mask's eyedropper sampled the photo: the area (unit coordinates of the frame; a click's is a
    /// point, zero-sized), and whether ⇧ was held to add a sample rather than replace them.
    var onSample: ((_ area: CGRect, _ adding: Bool) -> Void)?
    /// A ⌘⇧ drag zooms: it began at `start` (view points) and has gone `distance` points to the right (negative:
    /// left); `start` is reported first with a distance of 0.
    var onScrubZoom: ((_ start: CGPoint, _ distance: CGFloat, _ isFinal: Bool) -> Void)?

    private enum Drag {
        case linear(component: Int, handle: MaskGeometry.LinearHandle, start: CGPoint, original: PhotoAdjustments.LinearGradient)
        case radial(component: Int, handle: MaskGeometry.RadialHandle, start: CGPoint, original: PhotoAdjustments.RadialGradient)
        case brush(component: Int)
        /// Refining a Subject or Background mask; `last` is the stroke's last point.
        case refine(last: PhotoAdjustments.UnitPoint, isErasing: Bool)
        /// Moving the photo with Space held; `last` is the pointer's last place in view points.
        case hand(last: CGPoint)
        /// Dragging out the eyedropper's rectangle, from `start` to `end` (frame pixels).
        case sample(start: CGPoint, end: CGPoint)
        /// Zooming with ⌘⇧ held, from `start` (view points).
        case scrubZoom(start: CGPoint)
    }

    private var drag: Drag?
    /// The pointer over the view (view points), for drawing the brush.
    private var pointer: CGPoint?
    private var flagsMonitor: Any?
    private static let hitTolerance: CGFloat = 10

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Mask handles"))
        setAccessibilityIdentifier("maskOverlay")
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Points in the frame (pixels of `frameRect`) from view points.
    private func framePoint(_ point: CGPoint) -> CGPoint { previewFrame.framePoint(point) }
    /// View points from points in the frame, before the straightening angle: the shapes are drawn turned by it.
    private func viewPoint(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + frameRect.minX, y: point.y + frameRect.minY) }

    /// The brush the selected mask paints into: its last brush shape (not on a Subject or Background mask,
    /// which the brush refines instead).
    private var brushComponent: Int? {
        guard let adjustment, !adjustment.usesSubject else { return nil }
        return adjustment.components.lastIndex(where: \.shape.isBrush)
    }

    /// Whether dragging paints: on a brush mask, or a Subject or Background mask the brush refines.
    private var paints: Bool { brushComponent != nil || adjustment?.usesSubject == true }

    /// Whether clicks sample the photo: on a Color, Luminance or Depth Range mask.
    var samples: Bool { adjustment?.components.first?.shape.samples == true }

    override func draw(_ dirtyRect: NSRect) {
        guard let adjustment, frameRect.width > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        // Handles past a crop still show over the matte, so they can be dragged back.
        NSGraphicsContext.current?.cgContext.concatenate(previewFrame.rotation)
        NSBezierPath(rect: frameRect).addClip()
        if adjustment.isEnabled {
            for component in adjustment.components {
                switch component.shape {
                case .linear(let gradient): drawLinear(gradient)
                case .radial(let ellipse): drawRadial(ellipse)
                default: break   // Shown by the red overlay (O).
                }
            }
        }
        if case .sample(let start, let end)? = drag {
            let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            stroke(NSBezierPath(rect: rect.offsetBy(dx: frameRect.minX, dy: frameRect.minY)), dashed: true)
        }
        NSGraphicsContext.restoreGraphicsState()
        if paints, !isHandHeld, !isScrubbing, let pointer, previewFrame.visible.contains(pointer) { drawBrush(at: pointer) }
    }

    private func stroke(_ path: NSBezierPath, dashed: Bool = false) {
        path.lineWidth = 3
        NSColor.black.withAlphaComponent(0.5).setStroke()
        path.stroke()
        path.lineWidth = 1.2
        if dashed { path.setLineDash([5, 4], count: 2, phase: 0) }
        NSColor.white.setStroke()
        path.stroke()
    }

    private func handleDot(at point: CGPoint) {
        let rect = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: rect).fill()
        NSColor.black.withAlphaComponent(0.6).setStroke()
        NSBezierPath(ovalIn: rect).stroke()
    }

    private func drawLinear(_ gradient: PhotoAdjustments.LinearGradient) {
        let lines = MaskGeometry.lines(of: gradient, frame: frameRect.size)
        for (index, line) in [lines.zero, lines.full].enumerated() {
            let path = NSBezierPath()
            path.move(to: viewPoint(line.0))
            path.line(to: viewPoint(line.1))
            stroke(path, dashed: index == 0)
        }
        // The middle of the band, with a handle where the gradient's axis crosses it.
        let mid = CGPoint(x: (gradient.zero.x + gradient.full.x) / 2 * frameRect.width, y: (gradient.zero.y + gradient.full.y) / 2 * frameRect.height)
        handleDot(at: viewPoint(mid))
    }

    private func drawRadial(_ ellipse: PhotoAdjustments.RadialGradient) {
        let center = MaskGeometry.position(of: .center, in: ellipse, frame: frameRect.size)
        let rx = ellipse.radiusX * frameRect.width, ry = ellipse.radiusY * frameRect.height
        func ellipsePath(_ scale: Double) -> NSBezierPath {
            let path = NSBezierPath(ovalIn: CGRect(x: -rx * scale, y: -ry * scale, width: 2 * rx * scale, height: 2 * ry * scale))
            var transform = AffineTransform(translationByX: frameRect.minX + center.x, byY: frameRect.minY + center.y)
            transform.rotate(byDegrees: ellipse.angle)
            path.transform(using: transform)
            return path
        }
        stroke(ellipsePath(1))
        stroke(ellipsePath(max(0.02, 1 - ellipse.feather)), dashed: true)
        for handle: MaskGeometry.RadialHandle in [.center, .right, .left, .top, .bottom, .rotate] {
            handleDot(at: viewPoint(MaskGeometry.position(of: handle, in: ellipse, frame: frameRect.size)))
        }
    }

    /// The brush's edge, a dashed circle where its feather starts, and a minus while ⌥ erases.
    private func drawBrush(at point: CGPoint) {
        let radius = max(MaskGeometry.brushRadius(brush.size, frame: frameRect.size), 2)
        func circle(_ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r)) }
        stroke(circle(radius))
        let core = radius * (1 - brush.feather)
        if brush.feather > 0, core > 1 { stroke(circle(core), dashed: true) }
        let mark = NSBezierPath()
        mark.move(to: CGPoint(x: point.x - 4, y: point.y))
        mark.line(to: CGPoint(x: point.x + 4, y: point.y))
        if !isErasing {
            mark.move(to: CGPoint(x: point.x, y: point.y - 4))
            mark.line(to: CGPoint(x: point.x, y: point.y + 4))
        }
        stroke(mark)
    }

    private var isErasing: Bool { NSEvent.modifierFlags.contains(.option) }

    /// ⌘⇧ held (and nothing else): the pointer zooms. Or a zoom drag under way.
    private var isScrubbing: Bool {
        if case .scrubZoom? = drag { return true }
        return Self.isScrubZoom(NSEvent.modifierFlags)
    }

    static func isScrubZoom(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .option, .control]) == [.command, .shift]
    }

    /// A magnifier with an arrow either side: drag left or right to zoom. SF Symbols, black on a white outline so it
    /// reads on any photo.
    static let scrubZoomCursor: NSCursor = {
        let size = NSSize(width: 34, height: 20)
        let image = NSImage(size: size, flipped: false) { rect in
            func draw(_ name: String, at center: CGPoint, pointSize: CGFloat, weight: NSFont.Weight) {
                for (color, extra) in [(NSColor.white, 3.0), (NSColor.black, 0.0)] {
                    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize + extra, weight: extra > 0 ? .black : weight)
                        .applying(.init(paletteColors: [color]))
                    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
                    else { continue }
                    let s = symbol.size
                    symbol.draw(in: CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height))
                }
            }
            draw("magnifyingglass", at: CGPoint(x: rect.midX, y: rect.midY), pointSize: 12, weight: .semibold)
            draw("arrowtriangle.left.fill", at: CGPoint(x: 4.5, y: rect.midY), pointSize: 6, weight: .regular)
            draw("arrowtriangle.right.fill", at: CGPoint(x: rect.maxX - 4.5, y: rect.midY), pointSize: 6, weight: .regular)
            return true
        }
        image.accessibilityDescription = String(localized: "Zoom")
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }()

    // MARK: - Pointer

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        guard window != nil else { return }
        // ⌥ switches the brush between painting and erasing; redraw its mark. ⌘⇧ switches the pointer to zooming.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, !self.isHidden, let pointer = self.pointer, self.bounds.contains(pointer) else { return }
                if self.paints { self.needsDisplay = true }
                if case .scrubZoom? = self.drag { return }
                if Self.isScrubZoom(event.modifierFlags) {
                    Self.scrubZoomCursor.set()
                } else {
                    self.setPointerCursor(at: pointer)
                }
            }
            return event
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isScrubbing {
            Self.scrubZoomCursor.set()
        } else if isHandHeld {
            NSCursor.openHand.set()
        } else if samples {
            NSCursor.eyedropper.set()
        } else if paints {
            (isHandHeld ? NSCursor.openHand : NSCursor.crosshair).set()
        } else if pansZoomed(at: convert(event.locationInWindow, from: nil)) {
            NSCursor.openHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        if paints { needsDisplay = true }
        if let pointer { setPointerCursor(at: pointer) }
    }

    /// The pointer for where it is and what's held: the magnifier with ⌘⇧, the brush's crosshair, the eyedropper, or
    /// a hand over a zoomed photo.
    private func setPointerCursor(at pointer: CGPoint) {
        if isScrubbing {
            Self.scrubZoomCursor.set()
        } else if isHandHeld {
            NSCursor.openHand.set()
        } else if paints {
            NSCursor.crosshair.set()
        } else {
            (samples && previewFrame.visible.contains(pointer) ? NSCursor.eyedropper
                : pansZoomed(at: pointer) ? NSCursor.openHand : NSCursor.arrow).set()
        }
    }

    /// Whether a drag at `viewPoint` would move the zoomed photo: zoomed, not painting or sampling, and off the
    /// gradients' handles.
    private func pansZoomed(at viewPoint: CGPoint) -> Bool {
        guard !paints, !samples, isZoomed() else { return false }
        guard let adjustment else { return true }
        let point = framePoint(viewPoint)
        for component in adjustment.components {
            switch component.shape {
            case .linear(let gradient):
                if MaskGeometry.linearHandle(at: point, gradient: gradient, frame: frameRect.size, tolerance: Self.hitTolerance) != nil { return false }
            case .radial(let ellipse):
                if MaskGeometry.radialHandle(at: point, ellipse: ellipse, frame: frameRect.size, tolerance: Self.hitTolerance) != nil { return false }
            default:
                break
            }
        }
        return true
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        needsDisplay = true
    }

    /// Two fingers up or down: a larger or smaller brush; with ⇧, softer or harder.
    override func scrollWheel(with event: NSEvent) {
        guard paints else { super.scrollWheel(with: event); return }
        let shift = event.modifierFlags.contains(.shift)
        var vertical = Double(event.scrollingDeltaY)
        // A mouse wheel turned with ⇧ scrolls sideways.
        if shift, vertical == 0 { vertical = Double(event.scrollingDeltaX) }
        // Lines from a wheel, points from a trackpad.
        if !event.hasPreciseScrollingDeltas { vertical *= 8 }
        // Fingers moving up, whichever way the system scrolls.
        let up = event.isDirectionInvertedFromDevice ? -vertical : vertical
        guard up != 0 else { return }
        brush.scroll(by: up, feather: shift)
        onBrushChange?(brush)
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        // ⌘⇧: zoom, whatever the mask and wherever on the photo.
        if Self.isScrubZoom(event.modifierFlags) {
            let start = convert(event.locationInWindow, from: nil)
            drag = .scrubZoom(start: start)
            needsDisplay = true
            onScrubZoom?(start, 0, false)
            return
        }
        if isHandHeld, !isSpaceDown() { isHandHeld = false }
        if isHandHeld {
            drag = .hand(last: convert(event.locationInWindow, from: nil))
            NSCursor.closedHand.set()
            return
        }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = framePoint(viewPoint)
        // Zoomed, a drag off the handles moves the photo.
        if pansZoomed(at: viewPoint) {
            drag = .hand(last: viewPoint)
            NSCursor.closedHand.set()
            return
        }
        guard var adjustment else { onClickEmpty?(); return }
        // The eyedropper samples the photo as shown, not the matte around a crop.
        if samples {
            guard previewFrame.visible.contains(viewPoint) else { onClickEmpty?(); return }
            drag = .sample(start: point, end: point)
            return
        }
        // Strokes start on the photo as shown, not in the matte around a crop.
        if paints, !previewFrame.visible.contains(viewPoint) { onClickEmpty?(); return }
        if adjustment.usesSubject {
            let erasing = event.modifierFlags.contains(.option)
            let start = MaskGeometry.unitPoint(point, frame: frameRect.size)
            adjustment.beginRefinement(brush.stroke(at: start, erasing: erasing))
            drag = .refine(last: start, isErasing: erasing)
            self.adjustment = adjustment
            onChange?(adjustment, false, erasing ? String(localized: "Erase") : String(localized: "Brush Stroke"))
            return
        }
        if let index = brushComponent, case .brush(var brush) = adjustment.components[index].shape {
            brush.strokes.append(self.brush.stroke(at: MaskGeometry.unitPoint(point, frame: frameRect.size), erasing: event.modifierFlags.contains(.option)))
            adjustment.components[index].shape = .brush(brush)
            drag = .brush(component: index)
            self.adjustment = adjustment
            onChange?(adjustment, false, strokeActionName(brush))
            return
        }
        // The last component is on top.
        for index in adjustment.components.indices.reversed() {
            switch adjustment.components[index].shape {
            case .linear(let gradient):
                if let handle = MaskGeometry.linearHandle(at: point, gradient: gradient, frame: frameRect.size, tolerance: Self.hitTolerance) {
                    drag = .linear(component: index, handle: handle, start: point, original: gradient)
                    return
                }
            case .radial(let ellipse):
                if let handle = MaskGeometry.radialHandle(at: point, ellipse: ellipse, frame: frameRect.size, tolerance: Self.hitTolerance) {
                    drag = .radial(component: index, handle: handle, start: point, original: ellipse)
                    return
                }
            default:
                break
            }
        }
        onClickEmpty?()
    }

    override func mouseDragged(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        update(with: event, isFinal: false)
    }
    override func mouseUp(with event: NSEvent) {
        if case .scrubZoom? = drag {
            update(with: event, isFinal: true)
            drag = nil
            needsDisplay = true
            setPointerCursor(at: convert(event.locationInWindow, from: nil))
            return
        }
        if case .sample(let start, _)? = drag {
            let end = framePoint(convert(event.locationInWindow, from: nil))
            drag = nil
            needsDisplay = true
            // A drag of a few pixels is a click.
            let isClick = hypot(end.x - start.x, end.y - start.y) < 3
            let width = max(frameRect.width, 1), height = max(frameRect.height, 1)
            let area = isClick
                ? CGRect(x: start.x / width, y: start.y / height, width: 0, height: 0)
                : CGRect(x: min(start.x, end.x) / width, y: min(start.y, end.y) / height,
                         width: abs(end.x - start.x) / width, height: abs(end.y - start.y) / height)
            onSample?(area, event.modifierFlags.contains(.shift))
            return
        }
        if case .hand = drag {
            update(with: event, isFinal: true)
            drag = nil
            setPointerCursor(at: convert(event.locationInWindow, from: nil))
            return
        }
        update(with: event, isFinal: true)
        drag = nil
    }

    private func update(with event: NSEvent, isFinal: Bool) {
        if case .scrubZoom(let start) = drag {
            onScrubZoom?(start, convert(event.locationInWindow, from: nil).x - start.x, isFinal)
            return
        }
        if case .hand(let last) = drag {
            let point = convert(event.locationInWindow, from: nil)
            if point != last { didPanWithHand = true }
            onPan?(CGVector(dx: point.x - last.x, dy: point.y - last.y))
            drag = .hand(last: point)
            return
        }
        guard var adjustment, let drag else { return }
        let point = framePoint(convert(event.locationInWindow, from: nil))
        switch drag {
        case .linear(let component, let handle, let start, let original):
            let moved = MaskGeometry.dragLinear(handle, gradient: original, by: CGPoint(x: point.x - start.x, y: point.y - start.y), frame: frameRect.size)
            adjustment.components[component].shape = .linear(moved)
        case .radial(let component, let handle, let start, let original):
            let moved = MaskGeometry.dragRadial(handle, ellipse: original, to: point, from: start, frame: frameRect.size)
            adjustment.components[component].shape = .radial(moved)
        case .brush(let component):
            guard case .brush(var brush) = adjustment.components[component].shape, var stroke = brush.strokes.popLast() else { return }
            let next = MaskGeometry.unitPoint(point, frame: frameRect.size)
            // A point every couple of pixels is plenty: the dabs are spaced along the line between them.
            if let last = stroke.points.last,
               hypot((next.x - last.x) * frameRect.width, (next.y - last.y) * frameRect.height) >= 2 {
                stroke.points.append(next)
            }
            brush.strokes.append(stroke)
            adjustment.components[component].shape = .brush(brush)
            self.adjustment = adjustment
            onChange?(adjustment, isFinal, strokeActionName(brush))
            return
        case .hand, .scrubZoom:
            return
        case .sample(let start, _):
            self.drag = .sample(start: start, end: point)
            needsDisplay = true
            return
        case .refine(let last, let isErasing):
            let next = MaskGeometry.unitPoint(point, frame: frameRect.size)
            if hypot((next.x - last.x) * frameRect.width, (next.y - last.y) * frameRect.height) >= 2 {
                adjustment.extendRefinement(to: next)
                self.drag = .refine(last: next, isErasing: isErasing)
            }
            self.adjustment = adjustment
            onChange?(adjustment, isFinal, isErasing ? String(localized: "Erase") : String(localized: "Brush Stroke"))
            return
        }
        self.adjustment = adjustment
        onChange?(adjustment, isFinal, String(localized: "Move Mask"))
    }

    private func strokeActionName(_ brush: PhotoAdjustments.BrushMask) -> String {
        brush.strokes.last?.isErasing == true ? String(localized: "Erase") : String(localized: "Brush Stroke")
    }
}
