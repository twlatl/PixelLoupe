import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import ImageIO
import Testing
@testable import PixelLoupe

@Suite("Local adjustments: linear and radial masks")
struct LocalMasksTests {
    private typealias Local = PhotoAdjustments.LocalAdjustment
    private typealias Component = PhotoAdjustments.MaskComponent

    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
    private let extent = CGRect(x: 0, y: 0, width: 200, height: 100)

    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> [Float] {
        var data = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &data, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return data
    }

    private func gray(_ level: Double = 0.4) -> CIImage {
        CIImage(color: CIColor(red: level, green: level, blue: level)).cropped(to: extent)
    }

    private func linear(from zero: (Double, Double), to full: (Double, Double), mode: Component.Mode = .add, inverted: Bool = false) -> Component {
        .init(shape: .linear(.init(zero: .init(x: zero.0, y: zero.1), full: .init(x: full.0, y: full.1))), mode: mode, isInverted: inverted)
    }

    private func radial(center: (Double, Double) = (0.5, 0.5), radius: (Double, Double) = (0.25, 0.4), angle: Double = 0, feather: Double = 0.5,
                        mode: Component.Mode = .add, inverted: Bool = false) -> Component {
        .init(shape: .radial(.init(center: .init(x: center.0, y: center.1), radiusX: radius.0, radiusY: radius.1, angle: angle, feather: feather)),
              mode: mode, isInverted: inverted)
    }

    private func local(_ components: [Component], exposure: Double = 1, amount: Double = 1) -> Local {
        var local = Local()
        local.components = components
        local.settings.exposure = exposure
        local.amount = amount
        return local
    }

    private func maskValue(_ mask: Local, _ x: Int, _ y: Int) -> Float {
        pixel(LocalAdjustmentRenderer.mask(for: mask, extent: extent)!, x, y)[0]
    }

    // MARK: Model

    @Test("Masks are inactive until they have a shape and a slider; decoding is tolerant")
    func model() throws {
        #expect(!Local().isActive)
        #expect(!local([linear(from: (0, 1), to: (0, 0))], exposure: 0).isActive)
        #expect(local([linear(from: (0, 1), to: (0, 0))]).isActive)
        var off = local([linear(from: (0, 1), to: (0, 0))])
        off.isEnabled = false
        #expect(!off.isActive)
        var adjustments = PhotoAdjustments()
        adjustments.masks = [local([linear(from: (0.5, 1), to: (0.5, 0.2)), radial(mode: .subtract, inverted: true)], exposure: -0.7)]
        let data = try #require(adjustments.encoded)
        #expect(PhotoAdjustments(data: data) == adjustments)
        let old = try JSONDecoder().decode(PhotoAdjustments.self, from: Data(#"{"light":{"exposure":0.2}}"#.utf8))
        #expect(old.masks.isEmpty)
        let partial = try JSONDecoder().decode(Local.self, from: Data(#"{"name":"Sky"}"#.utf8))
        #expect(partial.name == "Sky" && partial.amount == 1 && partial.components.isEmpty)
    }

    // MARK: Mask rendering

    @Test("A linear gradient is nothing at its start, full at its end, and ramps between")
    func linearMask() {
        // Zero at the bottom (y = 0), full at the top (y = 1) of the frame.
        let mask = local([linear(from: (0.5, 0), to: (0.5, 1))])
        #expect(maskValue(mask, 100, 1) < 0.05)
        #expect(abs(maskValue(mask, 100, 50) - 0.5) < 0.03)
        #expect(maskValue(mask, 100, 98) > 0.95)
        // Beyond the ends it holds.
        let short = local([linear(from: (0.5, 0.4), to: (0.5, 0.6))])
        #expect(maskValue(short, 100, 5) < 0.01 && maskValue(short, 100, 95) > 0.99)
        // A degenerate gradient makes no mask.
        #expect(LocalAdjustmentRenderer.mask(for: local([linear(from: (0.5, 0.5), to: (0.5, 0.5))]), extent: extent) == nil)
    }

    @Test("A radial gradient is full inside, fades over its feather and is nothing outside")
    func radialMask() {
        // Center (100, 50), radii 50 × 40 px; a feather of 0.5 starts fading at half the radius.
        let mask = local([radial(feather: 0.5)])
        #expect(maskValue(mask, 100, 50) > 0.99)
        #expect(maskValue(mask, 100 + 20, 50) > 0.99, "inside the core")
        let edge = maskValue(mask, 100 + 38, 50)
        #expect(edge > 0.1 && edge < 0.9, "in the fade: \(edge)")
        #expect(maskValue(mask, 100 + 60, 50) < 0.01 && maskValue(mask, 100, 50 + 45) < 0.01, "outside")
        // The ellipse is taller than wide: 25 px up is still well inside, 45 px across is in the fade.
        #expect(maskValue(mask, 100, 50 + 25) > 0.5 && maskValue(mask, 100 + 45, 50) < 0.5)
        // Feather 0 is a hard edge.
        let hard = local([radial(feather: 0)])
        #expect(maskValue(hard, 100 + 45, 50) > 0.99 && maskValue(hard, 100 + 55, 50) < 0.01)
    }

    @Test("Turning an ellipse moves its long side")
    func radialAngle() {
        let long = local([radial(radius: (0.4, 0.1), angle: 90, feather: 0)])
        // 80 × 10 px of radius turned a quarter: now tall instead of wide.
        #expect(maskValue(long, 100, 50 + 60) < 0.01 || maskValue(long, 100, 50 + 35) > 0.99)
        #expect(maskValue(long, 100 + 60, 50) < 0.01)
    }

    @Test("Components add, subtract and intersect; invert flips; amount scales")
    func combining() {
        let left = linear(from: (0.52, 0.5), to: (0.48, 0.5), mode: .add)        // full on the left half
        let bottom = linear(from: (0.5, 0.52), to: (0.5, 0.48), mode: .add)      // full on the bottom half
        let sum = local([left, bottom])
        #expect(maskValue(sum, 20, 20) > 0.99 && maskValue(sum, 180, 20) > 0.99 && maskValue(sum, 20, 80) > 0.99)
        #expect(maskValue(sum, 180, 80) < 0.01, "neither")
        var both = bottom
        both.mode = .intersect
        let intersection = local([left, both])
        #expect(maskValue(intersection, 20, 20) > 0.99 && maskValue(intersection, 180, 20) < 0.01 && maskValue(intersection, 20, 80) < 0.01)
        var without = bottom
        without.mode = .subtract
        let difference = local([left, without])
        #expect(maskValue(difference, 20, 80) > 0.99 && maskValue(difference, 20, 20) < 0.01)
        // Inverted: the right half.
        var flipped = left
        flipped.isInverted = true
        #expect(maskValue(local([flipped]), 180, 50) > 0.99 && maskValue(local([flipped]), 20, 50) < 0.01)
        // Amount.
        #expect(abs(maskValue(local([left], amount: 0.4), 20, 50) - 0.4) < 0.01)
    }

    // MARK: Applying

    @Test("A mask brightens only where it is")
    func appliesWhereMasked() {
        let bright = LocalAdjustmentRenderer.apply([local([linear(from: (0.5, 0.1), to: (0.5, 0.9), inverted: false)], exposure: 1)], to: gray(0.25))
        let bottom = pixel(bright, 100, 3)[0], top = pixel(bright, 100, 96)[0]
        #expect(abs(bottom - 0.25) < 0.01, "untouched where the mask is nothing")
        #expect(top > 0.45, "a stop brighter where it is full: \(top)")
        // Darker with negative exposure, and the amount tones it down.
        let dark = LocalAdjustmentRenderer.apply([local([linear(from: (0.5, 0.1), to: (0.5, 0.9))], exposure: -1)], to: gray(0.5))
        #expect(pixel(dark, 100, 96)[0] < 0.35)
        let half = LocalAdjustmentRenderer.apply([local([linear(from: (0.5, 0.1), to: (0.5, 0.9))], exposure: 1, amount: 0.5)], to: gray(0.25))
        #expect(pixel(half, 100, 96)[0] < top && pixel(half, 100, 96)[0] > 0.25)
        // No masks: the image comes back.
        let image = gray()
        #expect(LocalAdjustmentRenderer.apply([], to: image) == image)
        var disabled = local([linear(from: (0.5, 0), to: (0.5, 1))])
        disabled.isEnabled = false
        #expect(LocalAdjustmentRenderer.apply([disabled], to: image) == image)
    }

    @Test("Each local slider changes the image the way its global one does")
    func localSliders() {
        let base = CIImage(color: CIColor(red: 0.6, green: 0.45, blue: 0.3)).cropped(to: extent)
        func change(_ configure: (inout PhotoAdjustments.LocalSettings) -> Void) -> [Float] {
            var settings = PhotoAdjustments.LocalSettings()
            configure(&settings)
            return pixel(LocalAdjustmentRenderer.adjust(base, with: settings), 100, 50)
        }
        let plain = pixel(base, 100, 50)
        #expect(change { $0.exposure = 1 }[0] > plain[0])
        #expect(change { $0.saturation = -1 }.prefix(3).max()! - change { $0.saturation = -1 }.prefix(3).min()! < 0.02)
        #expect(change { $0.temperature = 1 }[0] > plain[0] && change { $0.temperature = 1 }[2] < plain[2], "warmer")
        #expect(change { $0.tint = 1 }[1] < plain[1], "magenta lowers green")
        #expect(change { $0.contrast = 1 }[0] > plain[0], "above the middle gets lighter")
        #expect(change { $0.shadows = 1 }.count == 4)
        #expect(change { $0.whites = 1 }[0] >= plain[0])
    }

    @Test("Masks apply in the full pipeline, before the crop moves the frame")
    func pipeline() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "a.jpg")
        try Fixtures.writeJPEG(to: url, width: 200, height: 150)
        let source = try #require(DevelopSource(url: url))
        var plain = PhotoAdjustments()
        plain.crop.rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var masked = plain
        masked.masks = [local([linear(from: (0.5, 0.5), to: (0.5, 1))], exposure: -3)]
        let a = source.image(with: plain, scale: 1), b = source.image(with: masked, scale: 1)
        #expect(a.extent == b.extent)
        // The mask's far end (the top of the frame) is cropped away, so the top of the crop is only
        // partly darkened and the bottom of the crop (at the mask's start) is untouched.
        #expect(pixel(b, Int(b.extent.midX), 2)[0] == pixel(a, Int(a.extent.midX), 2)[0])
        #expect(pixel(b, Int(b.extent.midX), Int(b.extent.height) - 3)[0] < pixel(a, Int(a.extent.midX), Int(a.extent.height) - 3)[0])
    }

    // MARK: Lightroom

    private func map(_ text: String) throws -> (PhotoAdjustments, [LightroomDevelopMapper.Difference]) {
        var adjustments = PhotoAdjustments()
        let differences = LightroomDevelopMapper.apply(
            .init(settings: try #require(try LuaTableParser.parse(text).table), processVersion: "11.0", whiteBalance: nil, isRaw: true),
            to: &adjustments)
        return (adjustments, differences)
    }

    @Test("A legacy graduated filter imports with its y axis flipped")
    func importsGradient() throws {
        let (adjustments, differences) = try map("""
            { GradientBasedCorrections = { { CorrectionActive = true, CorrectionAmount = 0.8, CorrectionName = "Sky",
              CorrectionMasks = { { What = "Mask/Gradient", ZeroX = 0.5, ZeroY = 0.6, FullX = 0.5, FullY = 0.1 }, },
              LocalExposure2012 = -0.9, LocalContrast2012 = 25, LocalTemperature = -30, LocalSaturation = 10 }, }, }
            """)
        #expect(differences.isEmpty)
        let mask = try #require(adjustments.masks.first)
        #expect(mask.name == "Sky" && mask.amount == 0.8 && mask.isEnabled)
        #expect(mask.components == [.init(shape: .linear(.init(zero: .init(x: 0.5, y: 0.4), full: .init(x: 0.5, y: 0.9))))])
        #expect(mask.settings.exposure == -0.9 && mask.settings.contrast == 0.25 && mask.settings.temperature == -0.3 && mask.settings.saturation == 0.1)
    }

    @Test("A radial filter imports as an ellipse; the older one acts outside unless flipped")
    func importsRadial() throws {
        let legacy = try map("""
            { CircularGradientBasedCorrections = { { CorrectionAmount = 1, CorrectionMasks = { { What = "Mask/CircularGradient",
              Top = 0.2, Left = 0.3, Bottom = 0.6, Right = 0.7, Angle = 30, Feather = 80, Flipped = false }, }, LocalShadows2012 = 40 }, }, }
            """).0.masks[0]
        guard case .radial(let ellipse) = legacy.components[0].shape else { Issue.record("not radial"); return }
        #expect(abs(ellipse.center.x - 0.5) < 1e-9 && abs(ellipse.center.y - 0.6) < 1e-9)
        #expect(abs(ellipse.radiusX - 0.2) < 1e-9 && abs(ellipse.radiusY - 0.2) < 1e-9 && ellipse.angle == -30 && abs(ellipse.feather - 0.8) < 1e-9)
        #expect(legacy.components[0].isInverted, "not flipped: the effect is outside")
        let flipped = try map("""
            { CircularGradientBasedCorrections = { { CorrectionMasks = { { What = "Mask/CircularGradient",
              Top = 0.2, Left = 0.3, Bottom = 0.6, Right = 0.7, Flipped = true }, }, LocalShadows2012 = 40 }, }, }
            """).0.masks[0]
        #expect(!flipped.components[0].isInverted)
        // In the newer masking, the effect is inside unless the mask is inverted.
        let modern = try map("""
            { MaskGroupBasedCorrections = { { CorrectionMasks = { { What = "Mask/CircularGradient", MaskInverted = true,
              Top = 0.2, Left = 0.3, Bottom = 0.6, Right = 0.7 }, }, LocalShadows2012 = 40 }, }, }
            """).0.masks[0]
        #expect(modern.components[0].isInverted)
    }

    @Test("Several masks in a correction combine by blend mode")
    func importsBlendModes() throws {
        let mask = try map("""
            { MaskGroupBasedCorrections = { { CorrectionMasks = {
                { What = "Mask/Gradient", ZeroX = 0.5, ZeroY = 1, FullX = 0.5, FullY = 0, MaskBlendMode = 0 },
                { What = "Mask/CircularGradient", Top = 0.4, Left = 0.4, Bottom = 0.6, Right = 0.6, MaskBlendMode = 1 },
                { What = "Mask/Gradient", ZeroX = 0, ZeroY = 0.5, FullX = 1, FullY = 0.5, MaskBlendMode = 2, MaskInverted = true }, },
              LocalExposure2012 = 0.5 }, }, }
            """).0.masks[0]
        #expect(mask.components.map(\.mode) == [.add, .subtract, .intersect])
        #expect(mask.components[2].isInverted)
    }

    @Test("Brush, AI and range masks are reported, and a correction with one is not half-imported")
    func unsupportedMasks() throws {
        let brush = try map(#"{ PaintBasedCorrections = { { CorrectionMasks = { { What = "Mask/Paint" }, }, LocalExposure2012 = 1 }, }, }"#)
        #expect(brush.0.masks.isEmpty && brush.1 == [LightroomDevelopMapper.brushMasks])
        let mixed = try map("""
            { MaskGroupBasedCorrections = {
                { CorrectionMasks = { { What = "Mask/Gradient", ZeroX = 0.5, ZeroY = 1, FullX = 0.5, FullY = 0 }, { What = "Mask/Image", MaskSubCategoryID = 50004 }, }, LocalExposure2012 = 1 },
                { CorrectionMasks = { { What = "Mask/Gradient", ZeroX = 0.5, ZeroY = 1, FullX = 0.5, FullY = 0 }, }, LocalExposure2012 = 0.5 },
                { CorrectionMasks = { { What = "Mask/RangeMask" }, }, LocalExposure2012 = 0.5 }, }, }
            """)
        #expect(mixed.0.masks.count == 1 && mixed.0.masks[0].settings.exposure == 0.5)
        #expect(Set(mixed.1.map(\.key)) == ["masks-ai", "masks-range"])
        // Local settings PixelLoupe lacks are noted, and a correction with only those is skipped.
        let sharpen = try map("""
            { GradientBasedCorrections = { { CorrectionMasks = { { What = "Mask/Gradient", ZeroX = 0.5, ZeroY = 1, FullX = 0.5, FullY = 0 }, },
              LocalSharpness = 40 }, }, }
            """)
        #expect(sharpen.0.masks.isEmpty && sharpen.1 == [LightroomDevelopMapper.localSettings])
    }
}

@Suite("Mask handles and shortcuts")
struct MaskHandleTests {
    private let frame = CGSize(width: 400, height: 200)

    @Test("The linear gradient's lines are grabbed at their ends and the band moves as a whole")
    func linearHandles() {
        let gradient = PhotoAdjustments.LinearGradient(zero: .init(x: 0.5, y: 0.3), full: .init(x: 0.5, y: 0.8))
        // Pixels: zero line at y = 60, full line at y = 160.
        #expect(MaskGeometry.linearHandle(at: CGPoint(x: 50, y: 62), gradient: gradient, frame: frame, tolerance: 10) == .zero)
        #expect(MaskGeometry.linearHandle(at: CGPoint(x: 350, y: 158), gradient: gradient, frame: frame, tolerance: 10) == .full)
        #expect(MaskGeometry.linearHandle(at: CGPoint(x: 200, y: 110), gradient: gradient, frame: frame, tolerance: 10) == .move)
        #expect(MaskGeometry.linearHandle(at: CGPoint(x: 200, y: 10), gradient: gradient, frame: frame, tolerance: 10) == nil)
        // Dragging a line changes one end; the band moves both.
        let fuller = MaskGeometry.dragLinear(.full, gradient: gradient, by: CGPoint(x: 0, y: -20), frame: frame)
        #expect(fuller.zero == gradient.zero && abs(fuller.full.y - 0.7) < 1e-9)
        let moved = MaskGeometry.dragLinear(.move, gradient: gradient, by: CGPoint(x: 40, y: 20), frame: frame)
        #expect(abs(moved.zero.x - 0.6) < 1e-9 && abs(moved.zero.y - 0.4) < 1e-9 && abs(moved.full.y - 0.9) < 1e-9)
        // The drawn lines are perpendicular to the gradient and span the frame.
        let lines = MaskGeometry.lines(of: gradient, frame: frame)
        #expect(abs(lines.zero.0.y - 60) < 1e-6 && abs(lines.zero.1.y - 60) < 1e-6 && abs(lines.zero.0.x - lines.zero.1.x) > frame.width)
    }

    @Test("The ellipse's handles resize, move and turn it")
    func radialHandles() {
        let ellipse = PhotoAdjustments.RadialGradient(center: .init(x: 0.5, y: 0.5), radiusX: 0.25, radiusY: 0.25, angle: 0, feather: 0.5)
        // Pixels: center (200, 100), radii 100 × 50.
        #expect(MaskGeometry.position(of: .right, in: ellipse, frame: frame) == CGPoint(x: 300, y: 100))
        #expect(MaskGeometry.position(of: .top, in: ellipse, frame: frame) == CGPoint(x: 200, y: 150))
        #expect(MaskGeometry.radialHandle(at: CGPoint(x: 302, y: 98), ellipse: ellipse, frame: frame, tolerance: 10) == .right)
        #expect(MaskGeometry.radialHandle(at: CGPoint(x: 230, y: 110), ellipse: ellipse, frame: frame, tolerance: 10) == .center, "inside moves it")
        #expect(MaskGeometry.radialHandle(at: CGPoint(x: 20, y: 20), ellipse: ellipse, frame: frame, tolerance: 10) == nil)
        let wider = MaskGeometry.dragRadial(.right, ellipse: ellipse, to: CGPoint(x: 340, y: 100), from: CGPoint(x: 300, y: 100), frame: frame)
        #expect(abs(wider.radiusX - 0.35) < 1e-9 && wider.radiusY == ellipse.radiusY)
        let taller = MaskGeometry.dragRadial(.bottom, ellipse: ellipse, to: CGPoint(x: 200, y: 20), from: .zero, frame: frame)
        #expect(abs(taller.radiusY - 0.4) < 1e-9)
        let moved = MaskGeometry.dragRadial(.center, ellipse: ellipse, to: CGPoint(x: 240, y: 120), from: CGPoint(x: 200, y: 100), frame: frame)
        #expect(abs(moved.center.x - 0.6) < 1e-9 && abs(moved.center.y - 0.6) < 1e-9)
        let turned = MaskGeometry.dragRadial(.rotate, ellipse: ellipse, to: CGPoint(x: 200, y: 200), from: .zero, frame: frame)
        #expect(abs(turned.angle - 90) < 1e-9)
        // A turned ellipse has its handles turned with it.
        var tilted = ellipse
        tilted.angle = 90
        let right = MaskGeometry.position(of: .right, in: tilted, frame: frame)
        #expect(abs(right.x - 200) < 1e-6 && abs(right.y - 200) < 1e-6)
    }

    @MainActor
    @Test("The overlay drags a linear gradient's line and reports each step")
    func overlayDrag() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220), styleMask: [.borderless], backing: .buffered, defer: false)
        let overlay = MaskOverlayView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        window.contentView?.addSubview(overlay)
        overlay.frameRect = CGRect(x: 10, y: 10, width: 400, height: 200)
        var mask = PhotoAdjustments.LocalAdjustment()
        mask.components = [.init(shape: .linear(.init(zero: .init(x: 0.5, y: 0.3), full: .init(x: 0.5, y: 0.8))))]
        mask.settings.exposure = 1
        overlay.adjustment = mask
        var steps: [(PhotoAdjustments.LocalAdjustment, Bool)] = []
        overlay.onChange = { adjustment, isFinal, action in
            steps.append((adjustment, isFinal))
            #expect(action == "Move Mask")
        }
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // The full line is at frame y = 160, which is view y = 170.
        overlay.mouseDown(with: event(.leftMouseDown, 150, 170))
        overlay.mouseDragged(with: event(.leftMouseDragged, 150, 150))
        overlay.mouseUp(with: event(.leftMouseUp, 150, 150))
        guard case .linear(let moved)? = steps.last?.0.components.first?.shape else { Issue.record("no change"); return }
        #expect(abs(moved.full.y - 0.7) < 1e-6 && moved.zero == PhotoAdjustments.UnitPoint(x: 0.5, y: 0.3))
        #expect(steps.last?.1 == true && steps.first?.1 == false)
    }

    private func radialMask(_ name: String, center: (Double, Double) = (0.5, 0.5), radius: (Double, Double) = (0.25, 0.4)) -> PhotoAdjustments.LocalAdjustment {
        var mask = PhotoAdjustments.LocalAdjustment()
        mask.name = name
        mask.components = [.init(shape: .radial(.init(center: .init(x: center.0, y: center.1), radiusX: radius.0, radiusY: radius.1, angle: 0, feather: 0.5)))]
        mask.settings.exposure = -0.5
        return mask
    }

    @MainActor
    private func subview<View: NSView>(_ identifier: String, of type: View.Type, in view: NSView) -> View? {
        if let view = view as? View, view.accessibilityIdentifier() == identifier { return view }
        return view.subviews.lazy.compactMap { self.subview(identifier, of: type, in: $0) }.first
    }

    @MainActor
    @Test("A slider edit after moving a mask on the preview keeps the move (RAW-136)")
    func sliderKeepsMovedMask() throws {
        let panel = MaskPanelViewController()
        let mask = radialMask("Radial Gradient 1")
        panel.display(masks: [mask])
        var moved = mask
        moved.components = radialMask("", center: (0.2, 0.7), radius: (0.1, 0.15)).components
        panel.update(masks: [moved])

        var sent: [PhotoAdjustments.LocalAdjustment] = []
        panel.onChange = { masks, _, _ in sent = masks }
        let exposure = try #require(subview("slider.Mask.Light.Exposure", of: SliderRow.self, in: panel.view))
        exposure.onChange?(2, true)
        #expect(sent.first?.components == moved.components)
        #expect(sent.first?.settings.exposure == 2)
    }

    @MainActor
    @Test("Each mask's row has a button that deletes it and leaves the selection alone")
    func rowDeleteButton() throws {
        let panel = MaskPanelViewController()
        let first = radialMask("Radial Gradient 1"), second = radialMask("Radial Gradient 2", center: (0.3, 0.3))
        panel.display(masks: [first, second], selecting: first.id)

        var sent: [PhotoAdjustments.LocalAdjustment]?
        panel.onChange = { masks, isFinal, action in
            sent = masks
            #expect(isFinal && action == "Delete Mask")
        }
        let table = try #require(subview("maskList", of: NSTableView.self, in: panel.view))
        let row = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let delete = try #require(subview("deleteMask.1", of: NSButton.self, in: row))
        #expect(delete.accessibilityLabel() == "Delete Radial Gradient 2")
        delete.performClick(nil)
        #expect(sent?.map(\.id) == [first.id])
        #expect(panel.selectedID == first.id)
    }

    @MainActor
    @Test("Each row has an eye, the mask's thumbnail, its name and delete, in that order; the eye shows or hides it")
    func rowEyeAndThumbnail() throws {
        let panel = MaskPanelViewController()
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel.view
        let first = radialMask("Radial Gradient 1")
        var second = radialMask("Radial Gradient 2", center: (0.3, 0.3))
        second.isEnabled = false
        panel.display(masks: [first, second], selecting: first.id)
        window.layoutIfNeeded()

        let table = try #require(subview("maskList", of: NSTableView.self, in: panel.view))
        #expect(table.rowHeight >= MaskPanelViewController.thumbnailSize.height + 8)
        #expect(try #require(table.enclosingScrollView).frame.height >= table.rowHeight * 4, "room for four masks")
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let eye = try #require(subview("maskVisibility.0", of: NSButton.self, in: row))
        let thumbnail = try #require(subview("maskThumbnail.0", of: NSImageView.self, in: row))
        let name = try #require(subview("maskName.0", of: NSTextField.self, in: row))
        let delete = try #require(subview("deleteMask.0", of: NSButton.self, in: row))
        row.layoutSubtreeIfNeeded()
        let order = [eye, thumbnail, name, delete].map { $0.convert($0.bounds, to: row).midX }
        #expect(order == order.sorted(), "\(order)")
        #expect(name.stringValue == "Radial Gradient 1" && eye.accessibilityLabel() == "Hide Radial Gradient 1")
        #expect(thumbnail.frame.size == MaskPanelViewController.thumbnailSize)
        #expect(thumbnail.layer?.borderColor == NSColor.white.cgColor, "the selected mask's thumbnail is outlined")

        // The hidden mask's eye is slashed and it's dimmed.
        let hiddenRow = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let hiddenEye = try #require(subview("maskVisibility.1", of: NSButton.self, in: hiddenRow))
        #expect(hiddenEye.accessibilityLabel() == "Show Radial Gradient 2")
        #expect(try #require(subview("maskThumbnail.1", of: NSImageView.self, in: hiddenRow)).alphaValue < 1)

        var sent: [PhotoAdjustments.LocalAdjustment]?
        var action: String?
        panel.onChange = { masks, isFinal, name in if isFinal { sent = masks; action = name } }
        eye.performClick(nil)
        #expect(sent?.map(\.isEnabled) == [false, false] && action == "Hide Mask")
        let toggled = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        #expect(try #require(subview("maskVisibility.0", of: NSButton.self, in: toggled)).accessibilityLabel() == "Show Radial Gradient 1")

        // Thumbnails Develop draws go into their rows.
        let image = NSImage(size: NSSize(width: 52, height: 36))
        panel.thumbnails = [second.id: image]
        #expect(try #require(subview("maskThumbnail.1", of: NSImageView.self, in: hiddenRow)).image === image)
        panel.select(second.id)
        let selectedRow = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        #expect(try #require(subview("maskThumbnail.1", of: NSImageView.self, in: selectedRow)).image === image, "kept when the rows are rebuilt")
    }

    @MainActor
    @Test("The row's delete button shows at the right edge of the mask list")
    func rowDeleteButtonIsVisible() throws {
        let panel = MaskPanelViewController()
        // The panel is first laid out wider than it ends up, as when the Develop sidebar settles on its width.
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel.view
        panel.display(masks: [radialMask("Radial Gradient 1")])
        window.layoutIfNeeded()
        window.setContentSize(NSSize(width: 340, height: 700))
        window.layoutIfNeeded()

        let table = try #require(subview("maskList", of: NSTableView.self, in: panel.view))
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false))
        let delete = try #require(subview("deleteMask.0", of: NSButton.self, in: row))
        let list = try #require(table.enclosingScrollView)
        let frame = delete.convert(delete.bounds, to: list)
        #expect(!frame.isEmpty)
        #expect(list.bounds.contains(frame), "button \(frame) list \(list.bounds) table \(table.frame) column \(table.tableColumns[0].width)")
        #expect(frame.maxX > list.bounds.maxX - 30)
        #expect(subview("deleteMask", of: NSButton.self, in: panel.view) == nil)
    }

    @MainActor
    @Test("The selected mask's header names its type and has an Invert switch at the right, above Amount (RAW-190)")
    func headerInvertSwitch() throws {
        let panel = MaskPanelViewController()
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel.view
        var mask = radialMask("Radial Gradient 1")
        mask.components.append(.init(shape: .linear(MaskGeometry.defaultLinear()), mode: .subtract))
        panel.display(masks: [mask])
        window.layoutIfNeeded()

        let kind = try #require(subview("maskKind", of: NSTextField.self, in: panel.view))
        #expect(kind.stringValue == "Radial Gradient")
        let invert = try #require(subview("maskInvert", of: NSSwitch.self, in: panel.view))
        #expect(invert.state == .off)
        #expect(invert.accessibilityLabel() == "Invert")

        // On the header's right, level with the type, and above the sliders.
        let amount = try #require(subview("slider.Mask.Amount", of: SliderRow.self, in: panel.view))
        let switchFrame = invert.convert(invert.bounds, to: panel.view), kindFrame = kind.convert(kind.bounds, to: panel.view)
        let amountFrame = amount.convert(amount.bounds, to: panel.view)
        #expect(switchFrame.minX > kindFrame.maxX)
        #expect(abs(switchFrame.midY - kindFrame.midY) < 6)
        #expect(abs(switchFrame.maxX - amountFrame.maxX) < 2, "switch \(switchFrame) amount \(amountFrame)")
        #expect(panel.view.isFlipped ? switchFrame.maxY <= amountFrame.minY : switchFrame.minY >= amountFrame.maxY)

        var sent: [PhotoAdjustments.LocalAdjustment]?
        panel.onChange = { masks, isFinal, action in
            sent = masks
            #expect(isFinal && action == "Invert Mask")
        }
        invert.performClick(nil)
        #expect(sent?.first?.components.map(\.isInverted) == [true, true], "every shape flips")

        // Showing an inverted mask turns the switch on.
        panel.display(masks: try #require(sent))
        #expect(invert.state == .on)
    }

    @MainActor
    @Test("Masks are added from a pop-up of mask tools that shows the selected mask's kind and fits the panel (RAW-318)")
    func kindPicker() throws {
        let panel = MaskPanelViewController()
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 366, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel.view
        var added: [MaskPanelViewController.MaskKind] = []
        panel.onAdd = { added.append($0) }
        panel.display(masks: [])
        window.layoutIfNeeded()

        let picker = try #require(subview("addMask", of: NSPopUpButton.self, in: panel.view))
        #expect(!picker.pullsDown && picker.accessibilityLabel() == "Mask Tool")
        // Shapes, then what's found in the photo, then ranges, with a line between the groups.
        let titles = picker.itemArray.map { $0.isSeparatorItem ? "—" : $0.title }
        #expect(titles == ["New Mask", "Linear Gradient", "Radial Gradient", "Brush", "—", "Subject", "Sky", "Background", "—",
                           "Color Range", "Luminance Range", "Depth Range"])
        #expect(picker.itemArray.first?.isHidden == true && picker.titleOfSelectedItem == "New Mask", "nothing chosen without a mask")
        #expect(picker.item(withTitle: "Linear Gradient")?.toolTip == "Add a Linear Gradient (M)")
        #expect(picker.itemArray.filter { !$0.isSeparatorItem && !$0.isHidden }.allSatisfy { $0.image != nil }, "each tool has its symbol")
        #expect(picker.frame.maxX <= panel.view.bounds.maxX)

        for title in ["Radial Gradient", "Sky", "Color Range", "Luminance Range", "Depth Range"] {
            picker.selectItem(withTitle: title)
            picker.sendAction(picker.action, to: picker.target)
        }
        #expect(added == [.radial, .sky, .colorRange, .luminanceRange, .depthRange])
        #expect(picker.titleOfSelectedItem == "New Mask", "back to the selected mask's kind when nothing was added")

        // The selected mask's kind is shown.
        var brush = PhotoAdjustments.LocalAdjustment()
        brush.components = [.init(shape: .brush(.init()))]
        let radial = radialMask("Radial Gradient 1")
        var depth = PhotoAdjustments.LocalAdjustment()
        depth.components = [.init(shape: .depthRange(.init()))]
        panel.display(masks: [radial, brush, depth], selecting: brush.id)
        #expect(picker.titleOfSelectedItem == "Brush")
        panel.select(radial.id)
        #expect(picker.titleOfSelectedItem == "Radial Gradient")
        panel.select(depth.id)
        #expect(picker.titleOfSelectedItem == "Depth Range")

        // Segmented controls keep the system's own selection.
        let plain = NSSegmentedControl(labels: ["A", "B"], trackingMode: .selectOne, target: nil, action: nil)
        Accent.apply(in: plain, monochrome: false)
        #expect(plain.selectedSegmentBezelColor == nil)
    }

    @Test("M, ⇧M, O and ⇧W are masking shortcuts; plain W stays the white balance selector")
    func shortcuts() throws {
        func command(_ character: String, shift: Bool = false) -> KeyCommand? {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: 0, context: nil,
                characters: shift ? character.uppercased() : character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)
            return event.flatMap(KeyCommand.init(event:))
        }
        #expect(command("m") == .linearMask && command("m", shift: true) == .radialMask)
        #expect(command("o") == .maskOverlay && command("w", shift: true) == .maskingTool && command("w") == .whiteBalanceTool)
        #expect(command("s", shift: true) == .moveToTopOfStack && command("x", shift: true) == nil)
    }
}

@Suite("Sky, Color, Luminance and Depth masks (RAW-318)")
struct RangeMasksTests {
    private typealias Local = PhotoAdjustments.LocalAdjustment
    private typealias Range = PhotoAdjustments.RangeSelection

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let extent = CGRect(x: 0, y: 0, width: 200, height: 100)

    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> [Float] {
        var data = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &data, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return data
    }

    /// The photo's pixels as the eyedropper reads them: linear sRGB, RGBA.
    private func linearPixels(_ image: CIImage, _ rect: CGRect) -> [Float] {
        var data = [Float](repeating: 0, count: Int(rect.width * rect.height) * 4)
        context.render(image, toBitmap: &data, rowBytes: Int(rect.width) * 16, bounds: rect, format: .RGBAf, colorSpace: RangeMaskRenderer.linearSRGB)
        return data
    }

    /// Two colors (sRGB): `left` over the left half of the frame and `right` over the right.
    private func halves(_ left: (Double, Double, Double), _ right: (Double, Double, Double)) -> CIImage {
        let half = CGRect(x: 0, y: 0, width: extent.width / 2, height: extent.height)
        let a = CIImage(color: CIColor(red: left.0, green: left.1, blue: left.2)).cropped(to: half)
        let b = CIImage(color: CIColor(red: right.0, green: right.1, blue: right.2)).cropped(to: half.offsetBy(dx: half.width, dy: 0))
        return b.composited(over: a)
    }

    private func mask(_ shape: PhotoAdjustments.MaskShape) -> Local {
        var mask = Local()
        mask.components = [.init(shape: shape)]
        mask.settings.exposure = 1
        return mask
    }

    private func value(_ mask: Local, _ x: Int, _ y: Int = 50, sources: LocalAdjustmentRenderer.Sources) -> Float {
        pixel(LocalAdjustmentRenderer.mask(for: mask, extent: extent, sources: sources)!, x, y)[0]
    }

    // MARK: Model

    @Test("The new masks are saved and read back, and a shape from a later version doesn't lose the photo's masks")
    func saved() throws {
        var adjustments = PhotoAdjustments()
        adjustments.masks = [
            mask(.sky(.init(feather: 0.4, edge: -0.2))),
            mask(.colorRange(.init(samples: [.init(lightness: 50, a: 40, b: 50, spread: 3)], refine: 0.7))),
            mask(.luminanceRange(.init(range: .init(lower: 0.2, lowerFull: 0.3, upperFull: 0.6, upper: 0.8)))),
            mask(.depthRange(.init(range: .init(lower: 0, lowerFull: 0.1, upperFull: 0.4, upper: 0.5), usesDeviceDepth: false))),
        ]
        let data = try #require(adjustments.encoded)
        #expect(PhotoAdjustments(data: data) == adjustments)

        // A mask with a shape this version doesn't know keeps the shapes it does; the other masks are all there.
        var json = try #require(String(data: data, encoding: .utf8))
        json = json.replacingOccurrences(of: #""components":[{"isInverted":false,"mode":"add","shape":{"sky""#,
                                         with: #""components":[{"isInverted":false,"mode":"add","shape":{"hologram":{"_0":{}}}},{"isInverted":false,"mode":"add","shape":{"sky""#)
        #expect(json.contains("hologram"))
        let decoded = PhotoAdjustments(data: Data(json.utf8))
        #expect(decoded == adjustments)

        // What each needs.
        #expect(adjustments.masks.map(\.needs) == [.sky, .pixels, .pixels, .depth])
        var device = PhotoAdjustments.DepthRange()
        device.usesDeviceDepth = true
        #expect(PhotoAdjustments.MaskShape.depthRange(device).needs == [.depth, .deviceDepth])
        #expect(adjustments.masks.map { $0.components[0].shape.title } == ["Sky", "Color Range", "Luminance Range", "Depth Range"])
    }

    @Test("A range is full between its inner ends and falls off smoothly to its outer ones")
    func rangeWeights() {
        #expect(Range.all.weight(0) == 1 && Range.all.weight(0.5) == 1 && Range.all.weight(1) == 1)
        // Nothing is selected until the eyedropper samples the photo.
        #expect(PhotoAdjustments.LuminanceRange().range == nil && PhotoAdjustments.DepthRange().range == nil)

        let range = Range(lower: 0.2, lowerFull: 0.4, upperFull: 0.6, upper: 0.7)
        #expect(range.weight(0.1) == 0 && range.weight(0.5) == 1 && range.weight(0.8) == 0)
        #expect(abs(range.weight(0.3) - 0.5) < 1e-9 && range.weight(0.65) > 0 && range.weight(0.65) < 1)
        // Out of order, it's put in order.
        #expect(Range(lower: 0.5, lowerFull: 0.3, upperFull: 0.2, upper: 0.1).normalized == Range(lower: 0.3, lowerFull: 0.3, upperFull: 0.3, upper: 0.3))

        // A click sets a narrow range around its value; a drag the middle of its values, falling off either side.
        func close(_ a: Range?, _ b: Range) -> Bool {
            guard let a else { return false }
            return [a.lower - b.lower, a.lowerFull - b.lowerFull, a.upperFull - b.upperFull, a.upper - b.upper].allSatisfy { abs($0) < 0.011 }
        }
        #expect(close(Range.sampled(low: 0.4, high: 0.4), Range(lower: 0.2, lowerFull: 0.35, upperFull: 0.45, upper: 0.6)))
        let dragged = RangeMaskRenderer.range(sampling: (0...100).map { Double($0) / 200 + 0.25 })
        #expect(close(dragged, Range(lower: 0.13, lowerFull: 0.28, upperFull: 0.72, upper: 0.87)), "\(String(describing: dragged))")
        #expect(RangeMaskRenderer.range(sampling: []) == nil)
        #expect(Range.sampled(low: 0.98, high: 1).upper == 1)
    }

    // MARK: Rendering

    @Test("Luminance Range selects by the photo's luminance, as the sliders' own weights say")
    func luminanceRange() throws {
        let photo = halves((0.15, 0.15, 0.15), (0.85, 0.85, 0.85))
        let sources = LocalAdjustmentRenderer.Sources(photo: photo)
        // Until sampled: nothing (and inverted, everything).
        var unsampled = mask(.luminanceRange(.init()))
        #expect(value(unsampled, 20, sources: sources) == 0 && value(unsampled, 180, sources: sources) == 0)
        unsampled.setInverted(true)
        #expect(value(unsampled, 180, sources: sources) == 1)
        // The kernel agrees with the model's weight for a level in a range's falloff.
        let level = RangeMaskRenderer.luminanceLevels(fromLinearRGBA: linearPixels(photo, CGRect(x: 180, y: 50, width: 1, height: 1)))[0]
        #expect(abs(level - 0.88) < 0.02, "L* of 85% gray: \(level)")
        let falloff = Range(lower: 0.7, lowerFull: 0.95, upperFull: 1, upper: 1)
        let weight = value(mask(.luminanceRange(.init(range: falloff))), 180, sources: sources)
        #expect(weight > 0.1 && weight < 0.9 && abs(Double(weight) - falloff.weight(level)) < 0.02, "\(weight)")

        // Sampling the dark half selects it and not the light one.
        let levels = RangeMaskRenderer.luminanceLevels(fromLinearRGBA: linearPixels(photo, CGRect(x: 10, y: 10, width: 20, height: 20)))
        let range: Range = try #require(RangeMaskRenderer.range(sampling: levels))
        let sampled = mask(.luminanceRange(.init(range: range)))
        #expect(value(sampled, 20, sources: sources) > 0.99 && value(sampled, 180, sources: sources) < 0.01)

        // The map Show Luminance Map shows.
        let map = try #require(RangeMaskRenderer.luminanceMap(photo))
        #expect(abs(Double(pixel(map, 180, 50)[0]) - level) < 0.01)
        // Without the photo (it's always given in the pipeline), nothing.
        #expect(LocalAdjustmentRenderer.mask(for: sampled, extent: extent) == nil)
    }

    @Test("Color Range selects colors near the samples; Refine widens it; nothing until sampled")
    func colorRange() throws {
        let photo = halves((0.9, 0.3, 0.1), (0.1, 0.3, 0.9))
        let sources = LocalAdjustmentRenderer.Sources(photo: photo)
        #expect(value(mask(.colorRange(.init())), 20, sources: sources) == 0, "nothing sampled selects nothing")

        let sample = try #require(RangeMaskRenderer.colorSample(fromLinearRGBA: linearPixels(photo, CGRect(x: 40, y: 40, width: 4, height: 4))))
        #expect(sample.spread == 0 && sample.a > 30 && sample.b > 30, "an orange: \(sample)")
        let orange = mask(.colorRange(.init(samples: [sample])))
        #expect(value(orange, 20, sources: sources) > 0.99 && value(orange, 180, sources: sources) < 0.01)

        // A second sample (⇧) adds its color.
        let blue = try #require(RangeMaskRenderer.colorSample(fromLinearRGBA: linearPixels(photo, CGRect(x: 160, y: 40, width: 4, height: 4))))
        let both = mask(.colorRange(.init(samples: [sample, blue])))
        #expect(value(both, 20, sources: sources) > 0.99 && value(both, 180, sources: sources) > 0.99)

        // A nearby color: in with a wide Refine, out with a narrow one.
        let nearby = halves((0.9, 0.45, 0.1), (0.9, 0.45, 0.1))
        let near = LocalAdjustmentRenderer.Sources(photo: nearby)
        let narrow = value(mask(.colorRange(.init(samples: [sample], refine: 0))), 20, sources: near)
        let wide = value(mask(.colorRange(.init(samples: [sample], refine: 1))), 20, sources: near)
        #expect(narrow < 0.2 && wide > 0.9, "narrow \(narrow) wide \(wide)")

        // A drag over two colors spreads to take both in.
        let mixed = linearPixels(photo, CGRect(x: 80, y: 40, width: 40, height: 4))
        let spread = try #require(RangeMaskRenderer.colorSample(fromLinearRGBA: mixed))
        #expect(spread.spread > 20)

        // The swatch's color is the sample's.
        let rgb = RangeMaskRenderer.sRGB(lightness: sample.lightness, a: sample.a, b: sample.b)
        #expect(abs(rgb.red - 0.9) < 0.02 && abs(rgb.green - 0.3) < 0.02 && abs(rgb.blue - 0.1) < 0.02, "\(rgb)")
    }

    @Test("Depth Range selects from the depth map: the file's own when it's used and there, otherwise the estimate")
    func depthRange() throws {
        // Depth from near (black) on the left to far (white) on the right.
        let gradient = CIFilter.linearGradient()
        gradient.point0 = CGPoint(x: 0, y: 0)
        gradient.point1 = CGPoint(x: extent.width, y: 0)
        gradient.color0 = CIColor(red: 0, green: 0, blue: 0)
        gradient.color1 = CIColor(red: 1, green: 1, blue: 1)
        let estimated = try #require(gradient.outputImage?.cropped(to: extent))
        // The device's map, half the size, the other way round.
        let device = estimated.transformed(by: CGAffineTransform(scaleX: -0.5, y: 0.5).translatedBy(x: -extent.width, y: 0))
        let middle = PhotoAdjustments.DepthRange(range: .sampled(low: 0.5, high: 0.5), usesDeviceDepth: false)
        let sources = LocalAdjustmentRenderer.Sources(depth: estimated, deviceDepth: device)
        #expect(value(mask(.depthRange(.init())), 100, sources: sources) == 0, "nothing until sampled")
        #expect(value(mask(.depthRange(middle)), 100, sources: sources) > 0.99)
        #expect(value(mask(.depthRange(middle)), 10, sources: sources) < 0.01 && value(mask(.depthRange(middle)), 190, sources: sources) < 0.01)

        var near = PhotoAdjustments.DepthRange(range: .sampled(low: 0.05, high: 0.05), usesDeviceDepth: false)
        #expect(value(mask(.depthRange(near)), 10, sources: sources) > 0.99 && value(mask(.depthRange(near)), 190, sources: sources) < 0.01)
        near.usesDeviceDepth = true
        #expect(value(mask(.depthRange(near)), 190, sources: sources) > 0.99, "the device's map, which is the other way round")
        let estimateOnly = LocalAdjustmentRenderer.Sources(depth: estimated)
        #expect(value(mask(.depthRange(near)), 10, sources: estimateOnly) > 0.99, "no device map: the estimate")
        // Inverted, everything else.
        var inverted = mask(.depthRange(middle))
        inverted.setInverted(true)
        #expect(value(inverted, 100, sources: sources) < 0.01 && value(inverted, 10, sources: sources) > 0.99)
    }

    @Test("Sky selects the sky matte, refined by Feather and Edge")
    func skyShape() {
        // Sky over the top half.
        let sky = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 25, width: 100, height: 25))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 50)))
        let sources = LocalAdjustmentRenderer.Sources(sky: sky)
        let hard = mask(.sky(.init(feather: 0, edge: 0)))
        #expect(value(hard, 100, 90, sources: sources) > 0.99 && value(hard, 100, 10, sources: sources) < 0.01)
        #expect(LocalAdjustmentRenderer.mask(for: hard, extent: extent) == nil, "nothing until found")
        // Edge grows it downward past the horizon.
        let grown = mask(.sky(.init(feather: 0, edge: 1)))
        #expect(value(grown, 100, 47, sources: sources) > 0.99 && value(hard, 100, 47, sources: sources) < 0.01)
    }

    // MARK: Finding the sky and depth

    /// A small photo for the finders: smooth blue sky over the top `skyRows` rows (lighter toward the horizon),
    /// busy green-brown land below.
    private func landscape(width: Int = 60, height: Int = 40, skyRows: Int) -> SkyFinder.Pixels {
        var lab = [Float]()
        for y in 0..<height {
            for x in 0..<width {
                if y < skyRows {
                    lab += [55 + 15 * Float(y) / Float(max(skyRows, 1)), -4, -32]
                } else {
                    lab += land(x, y)
                }
            }
        }
        return .init(width: width, height: height, lab: lab)
    }

    /// Busy brown land: lightness varying from pixel to pixel.
    private func land(_ x: Int, _ y: Int) -> [Float] { [Float(24 + ((x * 7 + y * 13) % 5) * 9), 4, 22] }

    @Test("The sky is the smooth color reaching down from the top, not the busy land below it")
    func findsSky() {
        let pixels = landscape(skyRows: 18)
        let sky = SkyFinder.skyMask(pixels)
        let rows = (0..<pixels.height).map { y in (0..<pixels.width).filter { sky[y * pixels.width + $0] }.count }
        #expect(rows[0..<14].allSatisfy { $0 >= pixels.width - 2 }, "the sky rows: \(rows)")
        #expect(rows[20...].allSatisfy { $0 == 0 }, "the land: \(rows)")

        // No smooth top: no sky.
        let busy = landscape(skyRows: 0)
        #expect(!SkyFinder.skyMask(busy).contains(true))

        // The subject is never sky, even where it looks like it (a white dome against the clouds).
        var subject = [Bool](repeating: false, count: pixels.width * pixels.height)
        for y in 5..<12 { for x in 20..<30 { subject[y * pixels.width + x] = true } }
        let around = SkyFinder.skyMask(pixels, excluding: subject)
        #expect(!around[8 * pixels.width + 25] && around[8 * pixels.width + 5])
    }

    @Test("Sky seen past things that break it up, and clear blue lower down, count; bright neutral clouds join it")
    func findsSkyBeyondGaps() {
        // Open sky over the top 30 rows with a white cloud in it, a busy line across rows 30–31 (wires, a string of
        // flags), paler blue below it to row 44, then land.
        let width = 120, height = 80
        var lab = [Float]()
        for y in 0..<height {
            for x in 0..<width {
                if y < 30 {
                    let isCloud = (4..<14).contains(y) && (50..<80).contains(x)
                    lab += isCloud ? [96, -1, -2] : [58, -2, -40]
                } else if y < 32 {
                    lab += [x % 3 == 0 ? 20 : 60, 10, 10]
                } else if y < 44 {
                    lab += [76, -6, -26]
                } else {
                    lab += land(x, y)
                }
            }
        }
        let sky = SkyFinder.skyMask(.init(width: width, height: height, lab: lab))
        #expect(sky[5 * width + 20], "open sky")
        #expect(sky[9 * width + 65], "the cloud in it")
        #expect(sky[36 * width + 20] && sky[40 * width + 100], "the paler sky past the line")
        #expect(!sky[60 * width + 20], "not the land")
    }

    @Test("The sky model, once downloaded, decides whether there's sky; without it the sky is found without it")
    func skyModel() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "RAW-318-sky-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        // Nowhere to download from and nothing installed: unavailable, and no sky from it.
        let none = SkyModel(downloadURL: nil, checksum: nil, directory: directory)
        #expect(none.state == .unavailable && none.identifier == "none")
        let image = try #require(CIContext().createCGImage(CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48)),
                                                           from: CGRect(x: 0, y: 0, width: 64, height: 48)))
        #expect(none.sky(in: image) == nil)
        let configured = SkyModel(downloadURL: URL(string: "https://example.com/Sky.zip"), checksum: "AB", directory: directory)
        #expect(configured.state == .notDownloaded && configured.file.checksum == "ab")
        #expect(SkyModel.defaultSkyClass == 187)

        // The model seeing hardly any sky means none, whatever the colors say.
        let blank = SubjectMatteStore.Matte(width: 448, height: 448, bytes: Data(count: 448 * 448))
        #expect(SkyFinder.find(in: image, subject: nil, model: blank)?.hasSubject == false)
        // Seeing it everywhere, the blue frame is sky.
        let everywhere = SubjectMatteStore.Matte(width: 448, height: 448, bytes: Data(repeating: 255, count: 448 * 448))
        let sky = try #require(SkyFinder.find(in: image, subject: nil, model: everywhere))
        #expect(sky.hasSubject && sky.width == 64 && sky.bytes[24 * 64 + 32] > 200)
    }

    @Test("Estimated depth: the sky is farthest, the ground recedes to the horizon, a subject is as far as its foot")
    func estimatesDepth() {
        let width = 40, height = 60
        var sky = [Float](repeating: 0, count: width * height)
        for y in 0..<15 { for x in 0..<width { sky[y * width + x] = 1 } }
        var subject = [Bool](repeating: false, count: width * height)
        for y in 10..<50 { for x in 15..<25 { subject[y * width + x] = true } }
        let depth = DepthMap.estimate(width: width, height: height, sky: sky, subjects: [subject])
        func at(_ x: Int, _ y: Int) -> Float { depth[y * width + x] }
        #expect(at(5, 5) > 0.999, "the sky")
        // The ground, nearer toward the bottom.
        let ground = (16..<height).map { at(5, $0) }
        #expect(zip(ground, ground.dropFirst()).allSatisfy { $0 >= $1 } && ground.last == 0 && ground.first! > 0.8, "\(ground)")
        // The subject: one depth, where it stands, even where the sky is behind it.
        #expect(at(20, 12) == at(20, 49) && at(20, 30) == at(5, 49))
    }

    @Test("The file's own depth map is found, read and placed on the frame, near dark and far light")
    func deviceDepth() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "RAW-318-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A 120 × 80 photo with a disparity map: near (large) on the left, far on the right.
        let photo = try #require(context.createCGImage(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 120, height: 80)),
                                                       from: CGRect(x: 0, y: 0, width: 120, height: 80)))
        let withDepth = directory.appending(path: "depth.heic"), without = directory.appending(path: "plain.heic")
        for (url, hasDepth) in [(withDepth, true), (without, false)] {
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.heic" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, photo, nil)
            if hasDepth {
                let w = 30, h = 20
                var values = [Float](repeating: 0, count: w * h)
                for y in 0..<h { for x in 0..<w { values[y * w + x] = 2 - 1.5 * Float(x) / Float(w - 1) } }
                let description: [CFString: Any] = [kCGImagePropertyWidth: w, kCGImagePropertyHeight: h, kCGImagePropertyBytesPerRow: w * 4,
                                                    kCGImagePropertyPixelFormat: kCVPixelFormatType_DisparityFloat32]
                let info: [CFString: Any] = [kCGImageAuxiliaryDataInfoData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                                             kCGImageAuxiliaryDataInfoDataDescription: description]
                CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeDisparity, info as CFDictionary)
            }
            #expect(CGImageDestinationFinalize(destination))
        }
        #expect(DepthMap.hasDeviceDepth(withDepth) && !DepthMap.hasDeviceDepth(without))
        #expect(DepthMap.deviceDepth(url: without, geometry: PhotoAdjustments(), size: CGSize(width: 60, height: 40)) == nil)

        let matte = try #require(DepthMap.deviceDepth(url: withDepth, geometry: PhotoAdjustments(), size: CGSize(width: 60, height: 40)))
        #expect(matte.width == 60 && matte.height == 40)
        func level(_ x: Int, _ y: Int) -> UInt8 { matte.bytes[y * matte.width + x] }
        // Depth is 1 / disparity, so it rises faster toward the far side.
        #expect(level(2, 20) < 20 && level(57, 20) > 200 && level(30, 5) > level(10, 5), "near dark, far light")
        // Mirrored with Rotate/Flip, near is on the right.
        var mirrored = PhotoAdjustments()
        mirrored.orientation.isMirrored = true
        let flipped = try #require(DepthMap.deviceDepth(url: withDepth, geometry: mirrored, size: CGSize(width: 60, height: 40)))
        #expect(flipped.bytes[20 * 60 + 57] < 20)
        // The eyedropper reads its levels: around a click, or over a drag.
        let near = DevelopViewController.levels(of: matte, in: CGRect(x: 0.05, y: 0.5, width: 0, height: 0))
        #expect(near.count == 9 && near.allSatisfy { $0 < 0.15 })
        #expect(DevelopViewController.levels(of: matte, in: CGRect(x: 0, y: 0, width: 1, height: 1)).count == 60 * 40)
    }

    // MARK: Controls

    @Test("The range bar's handles set the full range, its triangles the falloff, and its middle moves it")
    @MainActor
    func rangeBar() {
        let bar = MaskRangeBar(frame: NSRect(x: 0, y: 0, width: 212, height: 26))
        bar.range = Range(lower: 0.2, lowerFull: 0.3, upperFull: 0.6, upper: 0.8)
        #expect(bar.lowerLabel == "20/30" && bar.upperLabel == "60/80")
        #expect(bar.accessibilityRole() == .slider && bar.accessibilityValue() as? String == "20/30 to 60/80")
        // The bar is 200 points wide from x = 6; triangles hang below it.
        let below = bar.barRect.maxY + 4
        #expect(bar.part(at: CGPoint(x: 46, y: below)) == .lower && bar.part(at: CGPoint(x: 166, y: below)) == .upper)
        #expect(bar.part(at: CGPoint(x: 66, y: 8)) == .lowerFull && bar.part(at: CGPoint(x: 126, y: 8)) == .upperFull)
        #expect(bar.part(at: CGPoint(x: 96, y: 8)) == .middle && bar.part(at: CGPoint(x: 190, y: 8)) == nil)

        let range = bar.range
        #expect(MaskRangeBar.drag(.lower, of: range, by: -0.1) == Range(lower: 0.1, lowerFull: 0.3, upperFull: 0.6, upper: 0.8))
        #expect(MaskRangeBar.drag(.lower, of: range, by: 0.5).lower == 0.3, "not past the full range")
        #expect(MaskRangeBar.drag(.upperFull, of: range, by: 0.3) == Range(lower: 0.2, lowerFull: 0.3, upperFull: 0.9, upper: 0.9),
                "the triangle is pushed along")
        #expect(MaskRangeBar.drag(.middle, of: range, by: 0.1) == Range(lower: 0.3, lowerFull: 0.4, upperFull: 0.7, upper: 0.9))
        #expect(MaskRangeBar.drag(.middle, of: range, by: 0.5) == Range(lower: 0.4, lowerFull: 0.5, upperFull: 0.8, upper: 1), "stops at the end")
    }

    @MainActor
    @Test("The eyedropper samples where it's clicked, or the rectangle dragged out; ⇧ adds")
    func overlaySamples() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220), styleMask: [.borderless], backing: .buffered, defer: false)
        let overlay = MaskOverlayView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        window.contentView?.addSubview(overlay)
        overlay.frameRect = CGRect(x: 10, y: 10, width: 400, height: 200)
        overlay.adjustment = mask(.colorRange(.init()))
        #expect(overlay.samples)
        var samples: [(CGRect, Bool)] = []
        overlay.onSample = { samples.append(($0, $1)) }
        var changed = false
        overlay.onChange = { _, _, _ in changed = true }
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double, shift: Bool = false) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: shift ? [.shift] : [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        overlay.mouseDown(with: event(.leftMouseDown, 110, 60))
        overlay.mouseUp(with: event(.leftMouseUp, 111, 60))
        overlay.mouseDown(with: event(.leftMouseDown, 110, 60))
        overlay.mouseDragged(with: event(.leftMouseDragged, 200, 100))
        overlay.mouseUp(with: event(.leftMouseUp, 210, 110, shift: true))
        #expect(samples.count == 2 && !changed)
        #expect(samples[0].0 == CGRect(x: 0.25, y: 0.25, width: 0, height: 0) && !samples[0].1)
        #expect(samples[1].0 == CGRect(x: 0.25, y: 0.25, width: 0.25, height: 0.25) && samples[1].1)

        overlay.adjustment = mask(.sky(.init()))
        #expect(!overlay.samples, "Sky doesn't sample")
    }

    @MainActor
    @Test("Each range mask shows its controls: Refine and a swatch, or the range bar with its map, and how to sample")
    func panelControls() throws {
        let panel = MaskPanelViewController()
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 1200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel.view
        let color = mask(.colorRange(.init())), luminance = mask(.luminanceRange(.init())), depth = mask(.depthRange(.init()))
        let sky = mask(.sky(.init()))
        panel.display(masks: [color, luminance, depth, sky], selecting: color.id)
        window.layoutIfNeeded()

        let colorControls = try #require(subview("colorRangeControls", of: NSStackView.self, in: panel.view))
        let rangeControls = try #require(subview("rangeControls", of: NSStackView.self, in: panel.view))
        let swatch = try #require(subview("colorRangeSwatch", of: NSView.self, in: panel.view))
        let refine = try #require(subview("slider.ColorRange.Refine", of: SliderRow.self, in: colorControls))
        let info = try #require(subview("rangeInfo", of: NSTextField.self, in: colorControls))
        #expect(!colorControls.isHidden && rangeControls.isHidden && swatch.isHidden, "no swatch until sampled")
        #expect(refine.value == 0.5 && refine.displayedValue == "50")
        #expect(info.stringValue == "Click anywhere to sample colors. To remove areas, create a subtract tool.")
        var sent: [PhotoAdjustments.LocalAdjustment] = []
        var actions: [String] = []
        panel.onChange = { masks, isFinal, action in if isFinal { sent = masks; actions.append(action) } }
        refine.onChange?(0.8, true)
        #expect(sent.first?.components.first?.shape == .colorRange(.init(refine: 0.8)) && actions.last == "Refine")

        var sampled = color
        sampled.components = [.init(shape: .colorRange(.init(samples: [.init(lightness: 60, a: 40, b: 60)])))]
        panel.display(masks: [sampled, luminance, depth, sky], selecting: sampled.id)
        #expect(!swatch.isHidden && swatch.layer?.backgroundColor != nil)

        // Luminance: the range bar, its labels, Show Luminance Map; no Use Device Depth.
        panel.select(luminance.id)
        let bar = try #require(subview("maskRangeBar", of: MaskRangeBar.self, in: rangeControls))
        let lower = try #require(subview("rangeLower", of: NSTextField.self, in: rangeControls))
        let upper = try #require(subview("rangeUpper", of: NSTextField.self, in: rangeControls))
        let showMap = try #require(subview("maskShowMap", of: NSButton.self, in: rangeControls))
        let deviceDepth = try #require(subview("maskUseDeviceDepth", of: NSButton.self, in: rangeControls))
        let rangeInfo = try #require(subview("rangeInfo", of: NSTextField.self, in: rangeControls))
        #expect(colorControls.isHidden && !rangeControls.isHidden)
        // Nothing to edit until the eyedropper samples the photo.
        #expect(lower.stringValue == "0/0" && upper.stringValue == "100/100" && !bar.isEnabled)
        var sampledLuminance = luminance
        sampledLuminance.components = [.init(shape: .luminanceRange(.init(range: .init(lower: 0.2, lowerFull: 0.3, upperFull: 0.4, upper: 0.6))))]
        panel.display(masks: [sampled, sampledLuminance, depth, sky], selecting: luminance.id)
        #expect(lower.stringValue == "20/30" && upper.stringValue == "40/60" && bar.isEnabled)
        #expect(showMap.title == "Show Luminance Map" && deviceDepth.isHidden)
        #expect(rangeInfo.stringValue == "Click anywhere to sample luminance. To remove areas, create a subtract tool.")
        let moved = Range(lower: 0.1, lowerFull: 0.2, upperFull: 0.5, upper: 0.7)
        bar.range = moved
        bar.onChange?(moved, true)
        #expect(sent[1].components.first?.shape == .luminanceRange(.init(range: moved)) && actions.last == "Mask Range")
        #expect(lower.stringValue == "10/20" && upper.stringValue == "50/70")
        var map: Bool?
        panel.onShowMapChange = { map = $0 }
        showMap.performClick(nil)
        #expect(map == true && panel.showsMap)

        // Depth: Show Depth Map, and Use Device Depth only for a file with its own depth map.
        panel.select(depth.id)
        #expect(showMap.title == "Show Depth Map" && !deviceDepth.isHidden)
        #expect(!deviceDepth.isEnabled && deviceDepth.state == .off)
        #expect(rangeInfo.stringValue == "Click anywhere to sample depth. To remove areas, create a subtract tool.")
        let status = try #require(subview("depthStatus", of: NSTextField.self, in: rangeControls))
        panel.subjectStatus = .finding
        #expect(status.stringValue == "Estimating depth…" && !status.isHidden)
        panel.subjectStatus = .found
        #expect(status.isHidden)
        panel.hasDeviceDepth = true
        #expect(deviceDepth.isEnabled && deviceDepth.state == .on)
        deviceDepth.performClick(nil)
        #expect(sent[2].components.first?.shape == .depthRange(.init(usesDeviceDepth: false)) && actions.last == "Use Device Depth")

        // Sky: Feather and Edge, and the sky's own status.
        panel.select(sky.id)
        let subjectControls = try #require(subview("subjectControls", of: NSStackView.self, in: panel.view))
        let skyStatus = try #require(subview("subjectStatus", of: NSTextField.self, in: subjectControls))
        #expect(!subjectControls.isHidden && rangeControls.isHidden && colorControls.isHidden)
        panel.subjectStatus = .finding
        #expect(skyStatus.stringValue == "Finding the sky…")
        panel.subjectStatus = .noSubject
        #expect(skyStatus.stringValue == "No sky found")
        panel.subjectStatus = .found
        let feather = try #require(subview("slider.Subject.Feather", of: SliderRow.self, in: subjectControls))
        feather.onChange?(0.6, true)
        #expect(sent[3].components.first?.shape == .sky(.init(feather: 0.6, edge: 0)))
        #expect(try #require(subview("brushControls", of: NSStackView.self, in: panel.view)).isHidden, "no refining brush on a sky")
    }

    @MainActor
    private func subview<View: NSView>(_ identifier: String, of type: View.Type, in view: NSView) -> View? {
        if let view = view as? View, view.accessibilityIdentifier() == identifier { return view }
        return view.subviews.lazy.compactMap { self.subview(identifier, of: type, in: $0) }.first
    }
}

@Suite("Scrubby zoom in Masking (⌘⇧-drag)")
struct ScrubZoomTests {
    private let imageSize = CGSize(width: 6000, height: 4000)
    private let pane = CGRect(x: 0, y: 0, width: 1200, height: 800)

    @Test("Dragging right zooms in and left out, continuously, keeping the photo under where the drag began")
    func scrubbed() {
        let fit = PhotoZoom()
        let start = 0.2   // Fitting: 6000 px across 1200.
        let photoPoint = CGPoint(x: 0.75, y: 0.25), anchor = CGPoint(x: 900, y: 200)
        let wider = fit.scrubbed(by: PhotoZoom.scrubDoubling, from: start, photoPoint: photoPoint, anchor: anchor, imageSize: imageSize, pane: pane)
        #expect(wider.isZoomed && abs((wider.freeScale ?? 0) - 0.4) < 1e-9)
        #expect(wider.scale(imageSize: imageSize, paneSize: pane.size) == wider.freeScale)
        // The photo point stays under the pointer.
        let viewport = CompareViewport(zoom: wider.freeScale!, center: wider.center)
        let rect = viewport.imageRect(imageSize: imageSize, paneBounds: pane, backingScale: 1)
        #expect(abs(rect.minX + photoPoint.x * rect.width - anchor.x) < 1e-6 && abs(rect.minY + photoPoint.y * rect.height - anchor.y) < 1e-6)
        // A little further is a little more: no steps.
        let further = fit.scrubbed(by: PhotoZoom.scrubDoubling + 3, from: start, photoPoint: photoPoint, anchor: anchor, imageSize: imageSize, pane: pane)
        #expect(further.freeScale! > wider.freeScale! && further.freeScale! < wider.freeScale! * 1.05)
        // Left zooms out, smaller than fitting too, and the photo is centered.
        let smaller = fit.scrubbed(by: -PhotoZoom.scrubDoubling, from: start, photoPoint: photoPoint, anchor: anchor, imageSize: imageSize, pane: pane)
        #expect(abs((smaller.freeScale ?? 0) - 0.1) < 1e-9)
        let small = CompareViewport(zoom: smaller.freeScale!, center: smaller.center).imageRect(imageSize: imageSize, paneBounds: pane, backingScale: 1)
        #expect(abs(small.midX - pane.midX) < 1e-6 && small.width == 600)
        // Within the zoom's limits.
        #expect(fit.scrubbed(by: 10_000, from: start, photoPoint: photoPoint, anchor: anchor, imageSize: imageSize, pane: pane).freeScale
                == PhotoZoom.freeScaleRange.upperBound)
        #expect(fit.scrubbed(by: -10_000, from: start, photoPoint: photoPoint, anchor: anchor, imageSize: imageSize, pane: pane).freeScale
                == PhotoZoom.freeScaleRange.lowerBound)
    }

    @Test("A dragged zoom reads as a percentage, and ends with a ratio, Fit or a click")
    @MainActor
    func endsAndShows() {
        var zoom = PhotoZoom().scrubbed(by: 0, from: 0.549, photoPoint: .init(x: 0.5, y: 0.5), anchor: .init(x: 600, y: 400),
                                        imageSize: imageSize, pane: pane)
        #expect(zoom.freeScaleTitle == "54.9%")
        let state = LibraryState()
        let control = ZoomChoiceControl(state: state)
        state.zoom = zoom
        control.update()
        #expect(control.label(forSegment: 2) == "54.9%" && control.selectedSegment == 2)

        zoom.ratio = .oneToOne
        #expect(zoom.freeScale == nil && zoom.scale(imageSize: imageSize, paneSize: pane.size) == 1)
        zoom.freeScale = 0.3
        zoom.toggle()
        #expect(!zoom.isZoomed && zoom.freeScale == nil, "a click goes back to fitting")
    }

    @Test("⌘⇧ held, a drag on the photo zooms instead of painting or sampling")
    @MainActor
    func overlayZooms() {
        #expect(MaskOverlayView.isScrubZoom([.command, .shift]) && !MaskOverlayView.isScrubZoom([.command])
                && !MaskOverlayView.isScrubZoom([.shift]) && !MaskOverlayView.isScrubZoom([.command, .shift, .option]))
        #expect(MaskOverlayView.scrubZoomCursor.image.size == NSSize(width: 34, height: 20))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220), styleMask: [.borderless], backing: .buffered, defer: false)
        let overlay = MaskOverlayView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        window.contentView?.addSubview(overlay)
        overlay.frameRect = CGRect(x: 10, y: 10, width: 400, height: 200)
        var mask = PhotoAdjustments.LocalAdjustment()
        mask.components = [.init(shape: .brush(.init()))]
        overlay.adjustment = mask
        var zooms: [(CGPoint, CGFloat, Bool)] = []
        overlay.onScrubZoom = { zooms.append(($0, $1, $2)) }
        var painted = false
        overlay.onChange = { _, _, _ in painted = true }
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [.command, .shift], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        overlay.mouseDown(with: event(.leftMouseDown, 100, 60))
        overlay.mouseDragged(with: event(.leftMouseDragged, 150, 80))
        overlay.mouseUp(with: event(.leftMouseUp, 70, 80))
        #expect(!painted)
        #expect(zooms.map(\.1) == [0, 50, -30] && zooms.map(\.2) == [false, false, true])
        #expect(zooms.allSatisfy { $0.0 == CGPoint(x: 100, y: 60) })
    }

    @Test("Space held, a drag pans the photo whatever the mask: no sampling, painting or handles")
    @MainActor
    func spaceHandPans() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220), styleMask: [.borderless], backing: .buffered, defer: false)
        let overlay = MaskOverlayView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        window.contentView?.addSubview(overlay)
        overlay.frameRect = CGRect(x: 10, y: 10, width: 400, height: 200)
        overlay.isSpaceDown = { true }
        var pans: [CGVector] = []
        overlay.onPan = { pans.append($0) }
        var sampled = false, changed = false
        overlay.onSample = { _, _ in sampled = true }
        overlay.onChange = { _, _, _ in changed = true }
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        var color = PhotoAdjustments.LocalAdjustment()
        color.components = [.init(shape: .colorRange(.init()))]
        var linear = PhotoAdjustments.LocalAdjustment()
        linear.components = [.init(shape: .linear(.init(zero: .init(x: 0.5, y: 0.3), full: .init(x: 0.5, y: 0.8))))]
        for mask in [color, linear, nil] as [PhotoAdjustments.LocalAdjustment?] {
            pans = []
            overlay.adjustment = mask
            overlay.beginHand()
            #expect(overlay.isHandHeld && !overlay.didPanWithHand)
            // Starting on the linear gradient's line, which would otherwise move it.
            overlay.mouseDown(with: event(.leftMouseDown, 150, 170))
            overlay.mouseDragged(with: event(.leftMouseDragged, 170, 160))
            overlay.mouseUp(with: event(.leftMouseUp, 170, 160))
            overlay.isHandHeld = false
            #expect(pans.first == CGVector(dx: 20, dy: -10) && overlay.didPanWithHand)
        }
        #expect(!sampled && !changed)
    }
}
