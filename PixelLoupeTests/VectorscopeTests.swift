import AppKit
import CoreImage
import Foundation
import Testing
@testable import PixelLoupe

@Suite("Histogram settings")
struct HistogramSettingsTests {
    private func throwawayDefaults() throws -> UserDefaults {
        let name = "net.pixegen.PixelLoupe.HistogramSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func defaultsMatchLightroom() {
        let settings = HistogramSettings()
        #expect(settings.showsClippingIndicators && settings.showsClippingOnIndicatorHover && settings.showsInfo)
        #expect(settings.colorValues == .rgb && settings.showsValuesAsPercentages)
        #expect(settings.showsHistogram && settings.showsVectorscope)
        #expect(settings.vectorscopeColorSpace == .sRGB)
    }

    @Test func savesAndLoads() throws {
        let defaults = try throwawayDefaults()
        #expect(HistogramSettings.load(from: defaults) == HistogramSettings(), "nothing saved yet")
        var settings = HistogramSettings()
        settings.colorValues = .lab
        settings.showsInfo = false
        settings.vectorscopeColorSpace = .proPhoto
        settings.save(to: defaults)
        #expect(HistogramSettings.load(from: defaults) == settings)
    }

    @Test func missingKeysKeepTheirDefaults() throws {
        let decoded = try JSONDecoder().decode(HistogramSettings.self, from: Data(#"{"showsInfo": false}"#.utf8))
        var expected = HistogramSettings()
        expected.showsInfo = false
        #expect(decoded == expected)
    }

    @Test func oneOfThePlotsIsAlwaysShown() throws {
        let decoded = try JSONDecoder().decode(HistogramSettings.self, from: Data(#"{"showsHistogram": false, "showsVectorscope": false}"#.utf8))
        #expect(decoded.showsHistogram)
    }
}

@Suite("Vectorscope")
struct VectorscopeTests {
    private func degrees(_ radians: Double) -> Double {
        let d = radians * 180 / .pi
        return d < 0 ? d + 360 : d
    }

    @Test func grayHasNoChroma() {
        for space in VectorscopeColorSpace.allCases {
            let (cb, cr) = space.chroma(red: 0.4, green: 0.4, blue: 0.4)
            #expect(abs(cb) < 1e-9 && abs(cr) < 1e-9)
        }
    }

    @Test func primariesSitWhereABroadcastScopePutsThem() {
        let targets = VectorscopeColorSpace.sRGB.targetPolar
        // Red, Magenta, Blue, Cyan, Green, Yellow: counterclockwise from red near the top.
        let angles = targets.map { degrees($0.angle) }
        #expect(abs(angles[0] - 103) < 1, "red: \(angles[0])")
        #expect(abs(angles[2] - 355) < 1, "blue: \(angles[2])")
        #expect(abs(angles[5] - 175) < 1, "yellow: \(angles[5])")
        // Each secondary is opposite its complementary primary.
        #expect(abs(abs(angles[0] - angles[3]) - 180) < 0.01, "red and cyan")
        #expect(abs(abs(angles[2] - angles[5]) - 180) < 0.01, "blue and yellow")
    }

    @Test func ticksAt75PercentWithTheOutermostAtNineTenths() {
        for space in VectorscopeColorSpace.allCases {
            let ticks = space.targetPolar.map { VectorscopeColorSpace.tickSaturation * $0.radius / space.rimChroma }
            #expect(abs(ticks.max()! - VectorscopeColorSpace.outermostTickFraction) < 1e-9, "\(space)")
            #expect(ticks.allSatisfy { $0 > 0.5 && $0 <= 0.9 + 1e-9 })
        }
    }

    @Test func skinToneLineFallsBetweenRedAndYellow() {
        for space in VectorscopeColorSpace.allCases {
            let skin = space.skinToneAngles
            let targets = space.targetPolar
            let line = degrees(skin.line)
            #expect(line > degrees(targets[0].angle) && line < degrees(targets[5].angle), "\(space): \(line)")
            #expect(skin.range.contains(skin.line))
        }
    }

    @Test func colorSpacesHaveDistinctLuma() {
        let coefficients = VectorscopeColorSpace.allCases.map(\.lumaCoefficients)
        for (red, blue) in coefficients {
            #expect(red > 0 && blue >= 0 && red + blue < 1)
        }
        #expect(Set(coefficients.map(\.red)).count == VectorscopeColorSpace.allCases.count)
    }

    /// The bin for a solid color's encoded values in `space`.
    private func expectedBin(_ rgb: (Double, Double, Double), in space: VectorscopeColorSpace) -> Int? {
        let (cb, cr) = space.chroma(red: rgb.0, green: rgb.1, blue: rgb.2)
        return space.bin(cb: cb, cr: cr).map { $0.y * Vectorscope.size + $0.x }
    }

    private func occupiedBins(_ scope: Vectorscope) -> [Int] {
        (0..<(Vectorscope.size * Vectorscope.size)).filter { scope.pixels[$0 * 4 + 3] > 0 }
    }

    @Test func aGrayPhotoLandsInTheCenter() throws {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        let scope = try #require(VectorscopeCalculator.vectorscope(of: image, in: .sRGB))
        let bins = occupiedBins(scope)
        let center = Vectorscope.size / 2
        #expect(bins.count == 1)
        let bin = try #require(bins.first)
        #expect(abs(bin % Vectorscope.size - center) <= 1 && abs(bin / Vectorscope.size - center) <= 1)
    }

    @Test func aSolidColorLandsInItsBin() throws {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.8, colorSpace: sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 30))
        let scope = try #require(VectorscopeCalculator.vectorscope(of: image, in: .sRGB))
        let bins = occupiedBins(scope)
        let expected = try #require(expectedBin((0.2, 0.4, 0.8), in: .sRGB))
        #expect(bins.count == 1)
        let bin = try #require(bins.first)
        #expect(abs(bin % Vectorscope.size - expected % Vectorscope.size) <= 1 && abs(bin / Vectorscope.size - expected / Vectorscope.size) <= 1)
        // Drawn in its own hue, at full brightness: blue strongest.
        let pixel = Array(scope.pixels[bin * 4..<bin * 4 + 4])
        #expect(pixel[3] == 255 && pixel[2] == 255 && pixel[0] < pixel[1])
    }

    @Test func busierBinsAreMoreOpaque() {
        // 1 pixel of red-ish, 100 of blue-ish.
        let values = [Float](repeating: 0, count: 0) + [0.9, 0.2, 0.2, 1] + (0..<100).flatMap { _ in [Float(0.2), 0.3, 0.9, 1] }
        let scope = VectorscopeCalculator.bin(values, pixelCount: 101, in: .sRGB)
        let alphas = (0..<(Vectorscope.size * Vectorscope.size)).map { scope.pixels[$0 * 4 + 3] }.filter { $0 > 0 }.sorted()
        #expect(alphas.count == 2)
        #expect(alphas[0] > 0 && alphas[0] < alphas[1], "a stray pixel shows, fainter")
    }

    @Test func largePhotosAreReducedFirst() throws {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CIImage(color: CIColor(red: 0.3, green: 0.5, blue: 0.2, colorSpace: sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 6000, height: 4000))
        #expect(VectorscopeCalculator.vectorscope(of: image, in: .displayP3) != nil)
    }
}

@Suite("Pointer color")
struct PointerColorTests {
    @Test func labOfWhiteGrayAndBlack() {
        let white = PointerColor.lab(linearRed: 1, green: 1, blue: 1)
        #expect(abs(white.l - 100) < 0.1 && abs(white.a) < 0.1 && abs(white.b) < 0.1)
        let black = PointerColor.lab(linearRed: 0, green: 0, blue: 0)
        #expect(abs(black.l) < 1e-6)
        // 18% gray is L* ≈ 49.5.
        let gray = PointerColor.lab(linearRed: 0.18, green: 0.18, blue: 0.18)
        #expect(abs(gray.l - 49.5) < 0.2)
        let red = PointerColor.lab(linearRed: 1, green: 0, blue: 0)
        #expect(red.a > 60 && red.b > 40, "sRGB red is warm: \(red)")
    }

    @Test func formatsLikeLightroom() {
        let color = PointerColor(red: 0.452, green: 0.4, blue: 1.2, lightness: 45.26, a: -3.14, b: 12)
        #expect(color.text(.rgb, percentages: true) == "R 45.2   G 40.0   B 100.0 %")
        #expect(color.text(.rgb, percentages: false) == "R 115   G 102   B 255")
        #expect(color.text(.lab, percentages: true) == "L 45.3   a -3.1   b 12.0")
    }

    @Test func samplesTheRenderedPixel() throws {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CIImage(color: CIColor(red: 1, green: 0, blue: 0, colorSpace: sRGB)!).cropped(to: CGRect(x: 10, y: 0, width: 10, height: 10))
            .composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: sRGB)!).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 10)))
        let gray = try #require(PointerColorSampler.color(of: image, at: CGPoint(x: 3.6, y: 5), in: .sRGB))
        #expect(abs(gray.red - 0.5) < 0.01 && abs(gray.green - 0.5) < 0.01 && abs(gray.blue - 0.5) < 0.01)
        #expect(abs(gray.a) < 0.5 && abs(gray.b) < 0.5)
        let red = try #require(PointerColorSampler.color(of: image, at: CGPoint(x: 15, y: 5), in: .sRGB))
        #expect(red.red > 0.99 && red.green < 0.01 && red.blue < 0.01)
        // The same red is less saturated in a wider space.
        let wide = try #require(PointerColorSampler.color(of: image, at: CGPoint(x: 15, y: 5), in: .proPhoto))
        #expect(wide.red < 0.95 && wide.green > 0.05)
        #expect(PointerColorSampler.color(of: image, at: CGPoint(x: 40, y: 5), in: .sRGB) == nil, "off the photo")
    }
}

@Suite("Histogram menu")
struct HistogramMenuTests {
    private func view(_ settings: HistogramSettings? = HistogramSettings()) -> (HistogramView, changes: Box<[HistogramSettings]>) {
        let view = HistogramView(frame: NSRect(x: 0, y: 0, width: 280, height: 400))
        view.settings = settings
        let changes = Box<[HistogramSettings]>([])
        view.onSettingsChange = { changes.value.append($0) }
        return (view, changes)
    }

    final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try #require(menu.items.first { $0.title == title })
    }

    private func choose(_ title: String, in view: HistogramView) throws {
        let menu = view.makeSettingsMenu()
        let item = try item(title, in: menu)
        try #require(item.action != nil, "\(title) is enabled")
        menu.performActionForItem(at: menu.index(of: item))
    }

    @Test func hasLightroomsItemsInOrder() {
        let (view, _) = view()
        let titles = view.makeSettingsMenu().items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titles == [
            "Reset All", "-", "Show Clipping", "-", "Show Clipping Indicators", "Show Clipping When Mouse is Over Indicator", "-",
            "Show Info", "-", "Show RGB Color Values", "Show Lab Color Values", "-", "Show Values as Percentages", "-",
            "Show Histogram", "Show Vectorscope",
        ])
        let menu = view.makeSettingsMenu()
        let clipping = menu.items[2]
        #expect(clipping.keyEquivalent == "j" && clipping.keyEquivalentModifierMask.isEmpty, "shown with J")
    }

    @Test func togglesAreCheckedAndChangeTheSettings() throws {
        let (view, changes) = view()
        #expect(try item("Show Info", in: view.makeSettingsMenu()).state == .on)
        try choose("Show Info", in: view)
        #expect(view.settings?.showsInfo == false)
        #expect(changes.value.last?.showsInfo == false)
        #expect(try item("Show Info", in: view.makeSettingsMenu()).state == .off)
    }

    @Test func rgbAndLabAreEitherOr() throws {
        let (view, _) = view()
        try choose("Show Lab Color Values", in: view)
        let menu = view.makeSettingsMenu()
        #expect(try item("Show Lab Color Values", in: menu).state == .on)
        #expect(try item("Show RGB Color Values", in: menu).state == .off)
        #expect(try item("Show Values as Percentages", in: menu).action == nil, "percentages only apply to RGB")
    }

    @Test func theLastPlotCantBeHidden() throws {
        let (view, _) = view()
        try choose("Show Vectorscope", in: view)
        #expect(view.settings?.showsVectorscope == false)
        #expect(try item("Show Histogram", in: view.makeSettingsMenu()).action == nil)
        try choose("Show Vectorscope", in: view)
        try choose("Show Histogram", in: view)
        #expect(try item("Show Vectorscope", in: view.makeSettingsMenu()).action == nil)
    }

    @Test func showClippingTogglesBothOverlays() throws {
        let (view, _) = view()
        try choose("Show Clipping", in: view)
        #expect(view.showsShadowClipping && view.showsHighlightClipping)
        #expect(try item("Show Clipping", in: view.makeSettingsMenu()).state == .on)
        try choose("Show Clipping", in: view)
        #expect(!view.showsShadowClipping && !view.showsHighlightClipping)
    }

    @Test func resetAllRestoresTheDefaults() throws {
        var changed = HistogramSettings()
        changed.showsInfo = false
        changed.colorValues = .lab
        changed.vectorscopeColorSpace = .rec2020
        let (view, _) = view(changed)
        view.showsShadowClipping = true
        try choose("Reset All", in: view)
        #expect(view.settings == HistogramSettings())
        #expect(!view.showsShadowClipping)
    }

    @Test func theLibrarysHistogramHasNoMenu() throws {
        let (view, _) = view(nil)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(view.menu(for: event) == nil)
        view.settings = HistogramSettings()
        #expect(view.menu(for: event) != nil)
    }

    private func label(_ identifier: String, in view: NSView) -> NSTextField? {
        view.descendants.first { $0.accessibilityIdentifier() == identifier } as? NSTextField
    }

    @Test func showsTheColorUnderThePointer() throws {
        let (view, _) = view()
        view.shootingInfo = ShootingInfo()
        let values = try #require(label("histogramColorValues", in: view))
        #expect(values.isHidden)
        view.pointerColor = PointerColor(red: 0.5, green: 0.25, blue: 1, lightness: 50, a: 10, b: -20)
        #expect(!values.isHidden)
        #expect(values.stringValue == "R 50.0   G 25.0   B 100.0 %")
        try choose("Show Lab Color Values", in: view)
        #expect(values.stringValue == "L 50.0   a 10.0   b -20.0")
        view.pointerColor = nil
        #expect(values.isHidden)
    }

    @Test func aPlainOriginalNeedsNoNote() throws {
        let (view, _) = view()
        let status = try #require(label("histogramSourceStatus", in: view))
        view.sourceStatus = .original
        #expect(status.stringValue.isEmpty && status.isHidden)
        view.sourceStatus = .originalAndSmartPreview
        #expect(status.stringValue == "Original + Smart Preview" && !status.isHidden)
    }

    @Test func colorSpacePopUpOffersLightroomsSpaces() throws {
        let (view, changes) = view()
        let popUp = try #require(view.descendants.first { $0.accessibilityIdentifier() == "vectorscopeColorSpace" } as? NSPopUpButton)
        #expect(popUp.itemTitles == ["sRGB", "Adobe RGB (1998)", "Display P3", "Rec. 2020", "ProPhoto"])
        popUp.selectItem(at: 4)
        popUp.sendAction(popUp.action, to: popUp.target)
        #expect(view.settings?.vectorscopeColorSpace == .proPhoto)
        #expect(changes.value.last?.vectorscopeColorSpace == .proPhoto)
    }
}

@Suite("Vectorscope hover")
struct VectorscopeHoverTests {
    @Test func dotsAndTheSkinSliceAreHoverable() {
        let view = VectorscopeView(frame: NSRect(x: 0, y: 0, width: 300, height: 240))
        let side: CGFloat = 240
        let center = CGPoint(x: 150, y: 120)
        let rim = side * Vectorscope.rimFraction / 2
        let targets = VectorscopeColorSpace.sRGB.targetPolar
        for (index, target) in targets.enumerated() {
            let dot = CGPoint(x: center.x + rim * cos(target.angle), y: center.y + rim * sin(target.angle))
            #expect(view.hover(at: dot) == .target(index))
        }
        let skin = VectorscopeColorSpace.sRGB.skinToneAngles.line
        #expect(view.hover(at: CGPoint(x: center.x + rim * 0.6 * cos(skin), y: center.y + rim * 0.6 * sin(skin))) == .skin)
        #expect(view.hover(at: center) == nil, "the center is neither")
        // Halfway around from the skin tones, nothing.
        #expect(view.hover(at: CGPoint(x: center.x + rim * 0.6 * cos(skin + .pi), y: center.y + rim * 0.6 * sin(skin + .pi))) == nil)
    }

    @Test func eachDotIsNamedForVoiceOver() {
        let view = VectorscopeView(frame: NSRect(x: 0, y: 0, width: 300, height: 240))
        let labels = (view.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        #expect(labels == ["Red", "Magenta", "Blue", "Cyan", "Green", "Yellow", "Skin tone line"])
    }
}
