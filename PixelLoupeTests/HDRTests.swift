import AppKit
import CoreData
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import QuartzCore
import Testing
import UniformTypeIdentifiers
@testable import PixelLoupe

private let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
private let context = CIContext(options: [.workingColorSpace: linearP3, .cacheIntermediates: false])

/// A flat patch of linear Display P3.
private func patch(_ red: Double, _ green: Double, _ blue: Double, size: CGFloat = 64) -> CIImage {
    CIImage(color: CIColor(red: red, green: green, blue: blue, colorSpace: linearP3)!).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

/// The middle pixel (or the one at `point`), linear Display P3.
private func pixel(_ image: CIImage, at point: CGPoint? = nil) -> [Double] {
    var values = [Float](repeating: 0, count: 4)
    let at = point ?? CGPoint(x: image.extent.midX.rounded(.down), y: image.extent.midY.rounded(.down))
    context.render(image, toBitmap: &values, rowBytes: 16, bounds: CGRect(origin: at, size: CGSize(width: 1, height: 1)), format: .RGBAf, colorSpace: linearP3)
    return values.prefix(3).map(Double.init)
}

private func isClose(_ a: [Double], _ b: [Double], within fraction: Double) -> Bool {
    zip(a, b).allSatisfy { abs($0 - $1) <= max(abs($1) * fraction, 0.003) }
}

/// A 16-bit PQ PNG, its left half mid gray and its right half 2 stops above SDR white.
private func writeHDRPhoto(in directory: TemporaryDirectory) throws -> URL {
    let url = directory.url.appending(path: "HDR.png")
    let rect = CGRect(x: 0, y: 0, width: 128, height: 64)
    let image = patch(4, 4, 4, size: 64).transformed(by: CGAffineTransform(translationX: 64, y: 0))
        .composited(over: CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: linearP3)!).cropped(to: rect))
    let cgImage = try #require(context.createCGImage(image, from: rect, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.displayP3_PQ)!))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cgImage, nil)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

/// A floating-point TIFF, its left half mid gray and its right half `stops` above SDR white.
private func writePhoto(stops: Double, in directory: TemporaryDirectory) throws -> URL {
    let url = directory.url.appending(path: "Stops\(stops).tif")
    let peak = pow(2, stops), rect = CGRect(x: 0, y: 0, width: 128, height: 64)
    let image = patch(peak, peak, peak).transformed(by: CGAffineTransform(translationX: 64, y: 0))
        .composited(over: CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: linearP3)!).cropped(to: rect))
    try context.writeTIFFRepresentation(of: image, to: url, format: .RGBAf, colorSpace: linearP3)
    return url
}

private func hdrAdjustments(_ change: (inout PhotoAdjustments) -> Void = { _ in }) -> PhotoAdjustments {
    var adjustments = PhotoAdjustments()
    adjustments.hdr.isEnabled = true
    change(&adjustments)
    return adjustments
}

@Suite("HDR tone")
struct HDRToneTests {
    @Test func stopsAreAQuarterEachAboveSDRWhite() {
        #expect(abs(HDRTone.encode(1) - 1) < 1e-9)
        #expect(abs(HDRTone.encode(0.18) - ColorLUT.Transform.encodeSRGB(0.18)) < 1e-12)
        #expect(abs(HDRTone.encode(2) - 1.25) < 1e-12 && HDRTone.encode(16) == 2 && HDRTone.encode(256) == 3)
        for value in [0, 0.01, 0.5, 1, 1.5, 7, 16, 256] { #expect(abs(HDRTone.decode(HDRTone.encode(value)) - value) < 1e-9) }
        #expect(HDRTone.fraction(of: 1, stops: 8) == 0.5 && HDRTone.fraction(of: 2, stops: 8) == 0.75 && HDRTone.fraction(of: 2, stops: 4) == 1)
        for fraction in [0, 0.3, 0.5, 0.8, 1] {
            #expect(abs(HDRTone.fraction(of: HDRTone.tone(at: fraction, stops: 8), stops: 8) - fraction) < 1e-9)
        }
    }

    @Test(arguments: [0.02, 0.18, 0.9, 1.0, 3.0, 12.0], [4.0, 8]) func theKernelsMatchIt(value: Double, stops: Double) throws {
        let encoded = try #require(HDRRenderer.encoded(patch(value, value, value), stops: stops))
        #expect(abs(pixel(encoded)[0] - HDRTone.fraction(of: HDRTone.encode(value), stops: stops)) < 0.002)
    }

    @Test(arguments: [4.0, 8, 11]) func aTableThatChangesNothingInHighlightsKeepsThem(stops: Double) throws {
        // Black Point only moves the dark tones.
        let adjustments = hdrAdjustments { $0.light.blackPoint = 0.2 }
        let key = try #require(ColorLUT.key(for: adjustments, hdrStops: stops))
        for value in [1.1, 5, pow(2, stops) * 0.9] {
            let result = HDRRenderer.apply(key, to: patch(value, value, value))
            #expect(isClose(pixel(result), [value, value, value], within: 0.01), "\(value): \(pixel(result))")
        }
    }

    /// Dragging a slider makes only the table it changes again, and Exposure none.
    @Test func stagesChangeApart() throws {
        let start = hdrAdjustments { $0.light.contrast = 0.2; $0.presence.vibrance = 0.3; $0.profile.kind = .vivid }
        func stages(_ edit: (inout PhotoAdjustments) -> Void) throws -> (before: ColorLUT.Key?, tone: ColorLUT.Key?, after: ColorLUT.Key?) {
            var edited = start
            edit(&edited)
            return try #require(ColorLUT.key(for: edited, hdrStops: 6)).stages
        }
        let base = try stages { _ in }
        #expect(base.before != nil && base.tone != nil && base.after != nil)
        let toned = try stages { $0.light.contrast = 0.4 }, colored = try stages { $0.presence.vibrance = 0.5 }
        #expect(toned.before == base.before && toned.tone != base.tone && toned.after == base.after)
        #expect(colored.before == base.before && colored.tone == base.tone && colored.after != base.after)
        var exposed = start
        exposed.light.exposure = 1
        #expect(ColorLUT.key(for: exposed, hdrStops: 6) == ColorLUT.key(for: start, hdrStops: 6))
    }

    /// The table's kernel finds each color's place in it, for colors whose channels are in any order.
    @Test func theTableIsReadWhereItShouldBe() throws {
        let adjustments = hdrAdjustments {
            $0.selectiveColor[.blue].hue = 0.5
            $0.presence.saturation = 0.3
            $0.light.contrast = 0.2
            $0.calibration.redHue = 0.2
            $0.curves.red.addPoint(x: 0.5, y: 0.55)
        }
        let key = try #require(ColorLUT.key(for: adjustments, hdrStops: 6)), transform = ColorLUT.Transform(key: key)
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        for (r, g, b) in [(0.1, 0.2, 0.5), (0.5, 0.2, 0.1), (0.2, 0.6, 0.3), (3, 1, 0.5), (0.4, 2, 6), (9, 20, 5)] {
            let image = CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: space)!).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            var values = [Float](repeating: 0, count: 4)
            context.render(HDRRenderer.apply(key, to: image), toBitmap: &values, rowBytes: 16,
                           bounds: CGRect(x: 4, y: 4, width: 1, height: 1), format: .RGBAf, colorSpace: space)
            let expected = transform.apply(HDRTone.encode(r), HDRTone.encode(g), HDRTone.encode(b))
            let found = values.prefix(3).map { HDRTone.encode(Double($0)) }
            #expect(zip(found, [expected.r, expected.g, expected.b]).allSatisfy { abs($0 - $1) < 0.02 }, "\(r), \(g), \(b): \(found), not \(expected)")
        }
    }

    @Test func colorWithinSDRIsAsInSDR() throws {
        var adjustments = PhotoAdjustments()
        adjustments.presence.saturation = 0.4
        adjustments.color.midtones = .init(hue: 0.6, amount: 0.4, luminance: 0.1)
        adjustments.selectiveColor[.orange].hue = 0.5
        let sdr = ColorLUT.Transform(key: try #require(ColorLUT.key(for: adjustments)))
        let hdr = ColorLUT.Transform(key: try #require(ColorLUT.key(for: adjustments, hdrStops: 8)))
        for color in [(0.2, 0.3, 0.5), (0.8, 0.6, 0.4), (0.1, 0.1, 0.1)] {
            let a = sdr.apply(color.0, color.1, color.2), b = hdr.apply(color.0, color.1, color.2)
            #expect(abs(a.r - b.r) < 0.002 && abs(a.g - b.g) < 0.002 && abs(a.b - b.b) < 0.002)
        }
    }

    @Test(arguments: [-1.0, -0.5, 0.5, 1.0]) func lightNeverInvertsTones(amount: Double) {
        let paths: [WritableKeyPath<PhotoAdjustments.Light, Double>] = [
            \.highlights, \.whites, \.contrast, \.brightness, \.blackPoint, \.brilliance,
        ]
        for path in paths {
            var light = PhotoAdjustments.Light()
            light[keyPath: path] = amount
            let values = (0...400).map { ColorLUT.Transform.hdrLightTone(Double($0) / 200, light) }
            #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "\(path) at \(amount)")
        }
    }

    @Test func whitesAndHighlightsReachIntoHDRAndBack() {
        var light = PhotoAdjustments.Light()
        light.whites = 1
        #expect(ColorLUT.Transform.hdrLightTone(1, light) > 1.2)
        light.whites = 0
        light.highlights = -1
        #expect(ColorLUT.Transform.hdrLightTone(1.2, light) < 1, "highlights above SDR white come down into it")
    }

    @Test func limitRollsOffAndLeavesTheRest() {
        for stops in [0.0, 1, 2.3, 4] {
            let bright = pixel(HDRRenderer.limit(patch(16, 8, 4), stops: stops))
            #expect(bright[0] <= pow(2, stops) * 1.001)
            #expect(abs(bright[0] / bright[1] - 2) < 0.01, "the color's ratios stay")
        }
        #expect(isClose(pixel(HDRRenderer.limit(patch(3, 2, 1), stops: 4)), [3, 2, 1], within: 0.002))
    }

    @Test func standardRenditionFitsSDR() {
        let hdr = hdrAdjustments().hdr
        let values = [0.05, 0.18, 0.4, 0.8, 1, 2, 4, 8, 16, 250].map { pixel(HDRRenderer.standardRendition(patch($0, $0, $0), hdr, stops: 8))[0] }
        #expect(values.allSatisfy { $0 <= 1.0001 })
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 }, "every tone stays apart from the next")
        #expect(abs(values[1] - 0.18) < 0.002, "midtones are as edited")
    }

    @Test func standardRenditionSliders() {
        func gray(_ value: Double, _ change: (inout PhotoAdjustments.SDRRendition) -> Void) -> Double {
            var hdr = hdrAdjustments().hdr
            change(&hdr.sdr)
            return pixel(HDRRenderer.standardRendition(patch(value, value, value), hdr, stops: 4))[0]
        }
        let dark = gray(0.02) { _ in }, bright = gray(3) { _ in }
        #expect(gray(0.02) { $0.shadows = 1 } > dark * 1.3)
        #expect(gray(0.18) { $0.brightness = 0.5 } > 0.2)
        #expect(gray(3) { $0.highlights = -1 } < bright && gray(3) { $0.whites = 1 } > bright)
        #expect(gray(0.02) { $0.contrast = 1 } < dark)
        #expect(gray(3) { $0.whites = 1; $0.isEnabled = false } == bright, "switched off, they do nothing")
        var hdr = hdrAdjustments().hdr
        func spread(_ c: [Double]) -> Double { (c.max()! - c.min()!) / c.max()! }
        let normal = spread(pixel(HDRRenderer.standardRendition(patch(6, 3, 2), hdr, stops: 4)))
        hdr.sdr.highlightSaturation = 1
        #expect(spread(pixel(HDRRenderer.standardRendition(patch(6, 3, 2), hdr, stops: 4))) > normal)
    }
}

@Suite("HDR settings")
struct HDRSettingsTests {
    @Test func offByDefaultAndForOlderSettings() throws {
        #expect(!PhotoAdjustments().hdr.isEnabled)
        let old = try JSONDecoder().decode(PhotoAdjustments.self, from: Data(#"{"light":{"exposure":1}}"#.utf8))
        #expect(old.hdr == .init())
        let partial = try JSONDecoder().decode(PhotoAdjustments.self, from: Data(#"{"hdr":{"isEnabled":true,"limit":8}}"#.utf8))
        #expect(partial.hdr.isEnabled && partial.hdr.limit == 8)
        #expect(PhotoAdjustments().hdr.limit == nil, "no limit but the photo's own")
    }

    @Test func curvesKeepTheirHDRPoints() throws {
        var curve = ToneCurve.identity
        curve.addPoint(x: 1.5, y: 1.7, upTo: 2)
        let decoded = try JSONDecoder().decode(ToneCurve.self, from: JSONEncoder().encode(curve))
        #expect(decoded == curve && decoded.points.last == .init(x: 1.5, y: 1.7))
        #expect(abs(curve.value(at: 1.5, upTo: 2) - 1.7) < 1e-9)
        #expect(curve.value(at: 1) <= 1, "an SDR photo stays in SDR")
    }

    @Test func curvesMadeInSDRLeaveHighlightsAlone() {
        let curve = PointCurvePreset.strongContrast.curve
        #expect(abs(curve.value(at: 1.6, upTo: 2) - 1.6) < 1e-9)
        #expect(curve.value(at: 1.6) == 1)
    }

    @Test func presetsRoundTrip() throws {
        let adjustments = hdrAdjustments {
            $0.hdr.limit = 2.5
            $0.hdr.sdr = .init(brightness: 0.1, contrast: -0.2, clarity: 0.3, highlights: -0.4, shadows: 0.5, whites: -0.6, highlightSaturation: 0.7)
            $0.curves.rgb.addPoint(x: 1.5, y: 1.2, upTo: 2)
        }
        let written = PresetWriter.settings(for: adjustments, sections: [.hdr, .toneCurve])
        #expect(written["HDREditMode"] == .number(1) && written["HDRMaxValue"] == .number(2.5) && written["SDRBlend"] == .number(70))
        guard case .curve(let points)? = written["ToneCurvePV2012"] else { Issue.record("no curve"); return }
        #expect(points.allSatisfy { $0.0 <= 255 && $0.1 <= 255 }, "Lightroom's own curve ends at SDR white")
        let curves = try #require(HDRCurvesPreset.curves(HDRCurvesPreset.text(adjustments.curves)))
        #expect(curves == adjustments.curves)
        #expect(HDRCurvesPreset.text(PhotoAdjustments().curves) == nil)
        #expect(!PresetSection.hdr.isCheckedByDefault)
    }

    @Test func copiedWithItsCheckbox() {
        let source = hdrAdjustments { $0.hdr.limit = 2 }
        #expect(DevelopSetting.apply([.hdr], from: source, to: PhotoAdjustments()).hdr == source.hdr)
        #expect(DevelopSetting.apply([.exposure], from: source, to: PhotoAdjustments()).hdr == .init())
    }
}

@Suite("HDR rendering")
struct HDRRenderingTests {
    private static let bright = CGPoint(x: 96, y: 32), gray = CGPoint(x: 32, y: 32)

    @Test func everySectionKeepsHighlights() throws {
        let directory = try TemporaryDirectory()
        let source = try #require(DevelopSource(url: writeHDRPhoto(in: directory)))
        let plain = pixel(source.image(with: hdrAdjustments(), scale: 1, dynamicRange: .high), at: Self.bright)
        #expect(isClose(plain, [4, 4, 4], within: 0.03))
        let edits: [(String, (inout PhotoAdjustments) -> Void)] = [
            ("light", { $0.light.brilliance = 0.3; $0.light.shadows = 0.5 }),
            ("presence", { $0.presence.dehaze = 0.3; $0.presence.clarity = 0.3; $0.presence.texture = 0.3; $0.presence.vibrance = 0.3 }),
            ("haze", { $0.presence.dehaze = -0.1 }),
            ("curves", { $0.curves.rgb = PointCurvePreset.strongContrast.curve; $0.curves.parametric.darks = 0.4 }),
            ("levels", { $0.levels.gamma = 1.2 }),
            ("color", { $0.color.highlights = .init(hue: 0.1, amount: 0.3); $0.selectiveColor[.red].saturation = 0.5 }),
            ("black and white", { $0.blackAndWhite.isEnabled = true; $0.profile.kind = .vivid }),
            ("detail", { $0.sharpen.intensity = 0.5; $0.sharpen.masking = 0.3; $0.definition.intensity = 0.4; $0.noiseReduction.amount = 0.3 }),
            ("grain", { $0.effects.grain = 0.3 }),
            ("older grain", { $0.effects.grain = 0.3; $0.effects.grainProcess = .overlay }),
            ("vignette", { $0.vignette.strength = 0.2 }),
            ("mask", {
                var mask = PhotoAdjustments.LocalAdjustment()
                mask.components = [.init(shape: .brush(.init()), isInverted: true)]
                mask.settings.light.contrast = 0.2
                mask.settings.presence.saturation = 0.3
                $0.masks = [mask]
            }),
        ]
        for (name, edit) in edits {
            let result = pixel(source.image(with: hdrAdjustments(edit), scale: 1, dynamicRange: .high), at: Self.bright)
            #expect(result.max()! > 2, "\(name) clipped the highlights: \(result)")
            let standard = pixel(source.image(with: hdrAdjustments(edit), scale: 1), at: Self.bright)
            #expect(standard.max()! <= 1.001, "\(name)'s SDR rendition: \(standard)")
        }
    }

    /// As iPhones take them: an SDR photo with a gain map, which shows its highlights once HDR is on.
    @Test func gainMapPhotosOpenInBothRanges() async throws {
        let directory = try TemporaryDirectory()
        var settings = ExportSettings()
        settings.outputsHDR = true
        settings.quality = 95
        let url = directory.url.appending(path: "gain.jpg")
        let item = ExportItem(source: try writeHDRPhoto(in: directory), adjustments: hdrAdjustments(), metadata: PhotoMetadata(), keywords: [],
                              rating: 0, captureDate: .now)
        try await PhotoExporter.export(item, to: url, settings: settings, watermark: nil)
        let source = try #require(DevelopSource(url: url))
        #expect(pixel(source.image(with: PhotoAdjustments(), scale: 1), at: Self.bright).max()! <= 1.001)
        #expect(pixel(source.image(with: hdrAdjustments(), scale: 1, dynamicRange: .high), at: Self.bright).max()! > 3.5)
        #expect(pixel(source.image(with: PhotoAdjustments(), scale: 1), at: Self.bright).max()! <= 1.001, "and back")
    }

    /// As many stops as the photo has data for, all the way through.
    @Test(arguments: [2.0, 6, 8, 10]) func coversTheStopsThePhotoHas(stops: Double) throws {
        let directory = try TemporaryDirectory()
        let source = try #require(DevelopSource(url: writePhoto(stops: stops, in: directory)))
        #expect(source.hdrStops(for: PhotoAdjustments()) == nil)
        #expect(source.hdrStops(for: hdrAdjustments()) == max(stops, 4))
        let peak = pow(2, stops)
        for edit: (inout PhotoAdjustments) -> Void in [{ _ in }, { $0.presence.vibrance = 0.2; $0.light.blackPoint = 0.1 }] {
            let image = source.image(with: hdrAdjustments(edit), scale: 1, dynamicRange: .high)
            #expect(isClose(pixel(image, at: Self.bright), [peak, peak, peak], within: 0.04))
        }
        #expect(pixel(source.image(with: hdrAdjustments(), scale: 1), at: Self.bright).max()! <= 1.001)
        let limited = source.image(with: hdrAdjustments { $0.hdr.limit = 3 }, scale: 1, dynamicRange: .high)
        #expect(pixel(limited, at: Self.bright).max()! <= 8.01)
    }

    @Test func editsThatBrightenMakeRoom() {
        func stops(_ peak: Double, _ edit: (inout PhotoAdjustments) -> Void = { _ in }) -> Double { HDRTone.stops(peak: peak, adjustments: hdrAdjustments(edit)) }
        #expect(stops(0) == 4 && stops(8) == 8 && stops(8.02) == 8 && stops(8.3) == 9 && stops(40) == 16)
        #expect(stops(6) { $0.light.exposure = 1 } == 7 && stops(6) { $0.light.exposure = -1 } == 5)
        #expect(stops(6) { $0.light.whites = 1 } == 8)
        #expect(stops(6) { $0.light.whites = 1; $0.light.isEnabled = false } == 6)
        #expect(stops(6) { $0.curves.rgb.addPoint(x: 2, y: 2.5, upTo: 3) } == 8)
    }

    @Test func limitHoldsAtTheEndOfThePipeline() throws {
        let directory = try TemporaryDirectory()
        let source = try #require(DevelopSource(url: writeHDRPhoto(in: directory)))
        let image = source.image(with: hdrAdjustments { $0.hdr.limit = 1; $0.light.exposure = 2 }, scale: 1, dynamicRange: .high)
        #expect(pixel(image, at: Self.bright).max()! <= 2.01)
    }

    @Test func histogramSpansBothHalves() throws {
        let image = patch(4, 4, 4).transformed(by: CGAffineTransform(translationX: 64, y: 0)).composited(over: patch(1, 1, 1))
        let histogram = try #require(HistogramCalculator.histogram(of: image, hdrStops: 4))
        #expect(histogram.isHDR)
        func count(_ bins: ClosedRange<Int>) -> Int { histogram.red[bins].reduce(0) { $0 + Int($1) } }
        #expect(count(126...129) > 4000, "SDR white is in the middle")
        #expect(count(190...194) > 4000, "two stops above it is halfway through HDR")
        #expect(histogram.clippedChannels(atBlack: false, headroom: 4).isEmpty)
        #expect(histogram.clippedChannels(atBlack: false, headroom: 1) == [.red, .green, .blue], "beyond this display")
        let wide = try #require(HistogramCalculator.histogram(of: image, hdrStops: 8))
        #expect(wide.red[158...162].reduce(0, +) > 4000, "two of eight stops")
    }

    @Test func zonesAreWhereLightroomHasThem() {
        #expect(HistogramZone.at(fraction: 0.25, isHDR: true) == .exposure && HistogramZone.at(fraction: 0.2, isHDR: true) == .shadows && HistogramZone.at(fraction: 0.5, isHDR: false) == .exposure)
        #expect(HistogramZone.at(fraction: 0.8, isHDR: true) == .whites && HistogramZone.at(fraction: 0.6, isHDR: true) == .highlights)
        #expect(HistogramZone.whites.range(isHDR: true).upperBound == 1)
    }

    @Test func clippingAndVisualizeMarkOnlyTheirParts() {
        let dim = patch(1.5, 1.5, 1.5), bright = patch(6, 6, 6)
        func marked(_ image: CIImage) -> [Double] { pixel(ClippingOverlay.apply(to: image, shadows: false, highlights: true, headroom: 2)) }
        #expect(isClose(marked(dim), [1.5, 1.5, 1.5], within: 0.01))
        #expect(marked(bright)[0] > 0.7 && marked(bright)[0] < 1 && marked(bright)[1] < 0.2)
        #expect(isClose(pixel(HDRRenderer.visualize(patch(0.9, 0.5, 0.2))), [0.9, 0.5, 0.2], within: 0.001))
        let colors = [1.5, 3, 6, 12, 24, 48, 96, 200].map { pixel(HDRRenderer.visualize(patch($0, $0, $0))) }
        #expect(Set(colors).count == 8, "a color for each stop")
    }
}

@Suite("HDR export")
struct HDRExportTests {
    private func item(_ url: URL, _ adjustments: PhotoAdjustments) -> ExportItem {
        ExportItem(source: url, adjustments: adjustments, metadata: PhotoMetadata(), keywords: ["harbor"], rating: 4,
                   captureDate: Date(timeIntervalSince1970: 1_791_000_000))
    }

    nonisolated private static let formats = ExportSettings.Format.allCases.filter(\.supportsHDR)

    @Test(arguments: formats, ExportSettings.HDRColorSpace.allCases)
    func highlightsAndMetadataSurvive(format: ExportSettings.Format, space: ExportSettings.HDRColorSpace) async throws {
        let directory = try TemporaryDirectory()
        let source = try writeHDRPhoto(in: directory)
        var settings = ExportSettings()
        settings.format = format
        settings.quality = 95
        settings.outputsHDR = true
        settings.hdrColorSpace = space
        let url = directory.url.appending(path: "out.\(format.fileExtension!)")
        try await PhotoExporter.export(item(source, hdrAdjustments()), to: url, settings: settings, watermark: nil)

        let image = try #require(CIImage(contentsOf: url, options: [.expandToHDR: true]))
        #expect(image.extent.size == CGSize(width: 128, height: 64))
        let bright = pixel(image, at: CGPoint(x: 96, y: 32)), gray = pixel(image, at: CGPoint(x: 32, y: 32))
        #expect(isClose(bright, [4, 4, 4], within: 0.08), "\(format) \(space): \(bright)")
        #expect(isClose(gray, [0.18, 0.18, 0.18], within: 0.08), "\(format) \(space): \(gray)")
        let file = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let hasGainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(file, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
        #expect(hasGainMap == (format == .jpeg))
        if format == .psd {
            #expect(try Data(contentsOf: url).range(of: Data("harbor".utf8)) != nil)
        } else {
            let metadata = try #require(CGImageSourceCopyMetadataAtIndex(file, 0, nil))
            #expect(CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:Rating" as CFString) as String? == "4")
        }
    }

    @Test func jpegsLookLikeTheSDRRenditionWithoutHDR() async throws {
        let directory = try TemporaryDirectory()
        let source = try writeHDRPhoto(in: directory)
        var settings = ExportSettings()
        settings.outputsHDR = true
        settings.quality = 95
        let url = directory.url.appending(path: "out.jpg")
        try await PhotoExporter.export(item(source, hdrAdjustments()), to: url, settings: settings, watermark: nil)
        let develop = try #require(DevelopSource(url: source))
        let expected = pixel(develop.image(with: hdrAdjustments(), scale: 1), at: CGPoint(x: 96, y: 32))
        let base = pixel(try #require(CIImage(contentsOf: url)), at: CGPoint(x: 96, y: 32))
        #expect(isClose(base, expected, within: 0.04))
    }

    @Test func onlyPhotosEditedInHDRAreWrittenInIt() throws {
        let directory = try TemporaryDirectory()
        let source = try writeHDRPhoto(in: directory)
        var settings = ExportSettings()
        settings.format = .heic
        settings.outputsHDR = true
        #expect(!settings.writesHDR(PhotoAdjustments()) && settings.writesHDR(hdrAdjustments()))
        #expect(ExportNaming.fileName(for: item(source, hdrAdjustments()), index: 0, total: 1, settings: settings) == "HDR.hif")
        #expect(ExportNaming.fileName(for: item(source, PhotoAdjustments()), index: 0, total: 1, settings: settings) == "HDR.heic")
        settings.format = .webp
        #expect(!settings.writesHDR(hdrAdjustments()))
        settings.format = .tiff
        settings.outputsHDR = false
        let rendered = try PhotoExporter.render(item(source, hdrAdjustments()), settings: settings, watermark: nil).image
        #expect(rendered.bitsPerComponent == 8 && rendered.colorSpace == CGColorSpace(name: CGColorSpace.sRGB))
    }

    @Test func bordersStayAtSDRWhite() async throws {
        let directory = try TemporaryDirectory()
        let source = try writeHDRPhoto(in: directory)
        var settings = ExportSettings()
        settings.format = .tiff
        settings.outputsHDR = true
        settings.borders = true
        settings.borderWidth = 10
        let url = directory.url.appending(path: "out.tif")
        try await PhotoExporter.export(item(source, hdrAdjustments()), to: url, settings: settings, watermark: nil)
        let image = try #require(CIImage(contentsOf: url))
        #expect(image.extent.size == CGSize(width: 148, height: 84))
        #expect(isClose(pixel(image, at: CGPoint(x: 4, y: 40)), [1, 1, 1], within: 0.01))
        #expect(isClose(pixel(image, at: CGPoint(x: 106, y: 42)), [4, 4, 4], within: 0.03))
    }

    /// PQ ends 5.6 stops above SDR white: brighter highlights are brought under that, still apart from each other.
    @Test func highlightsPastPQRollOff() async throws {
        let directory = try TemporaryDirectory()
        var settings = ExportSettings()
        settings.format = .tiff
        settings.outputsHDR = true
        var written: [Double] = []
        for stops in [5.0, 7, 8] {
            let url = directory.url.appending(path: "out\(stops).tif")
            try await PhotoExporter.export(item(try writePhoto(stops: stops, in: directory), hdrAdjustments()), to: url, settings: settings, watermark: nil)
            written.append(log2(pixel(try #require(CIImage(contentsOf: url)), at: CGPoint(x: 96, y: 32))[0]))
        }
        #expect(abs(written[0] - 5) < 0.03, "a photo that fits is as it is")
        #expect(written[1] < written[2] && written[2] < ExportSettings.HDRColorSpace.maximumStops && written[1] > 5)
    }

    @Test func settingsRoundTrip() throws {
        var settings = ExportSettings()
        settings.format = .avif
        settings.outputsHDR = true
        settings.hdrColorSpace = .rec2020
        #expect(try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(settings)) == settings)
        let old = try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format":"jpeg"}"#.utf8))
        #expect(!old.outputsHDR)
    }
}

@MainActor
@Suite("HDR in Develop", .serialized)
struct HDRDevelopTests {
    private func wait(_ seconds: Double = 30, until done: () -> Bool) async throws {
        let start = Date()
        while !done(), Date().timeIntervalSince(start) < seconds { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func theCheckboxSwitchesTheCanvasTheHistogramAndTheControls() async throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        let photo = Photo(context: store.viewContext)
        photo.id = UUID()
        let url = try writeHDRPhoto(in: directory)
        photo.fileName = url.lastPathComponent
        photo.filePath = url.path(percentEncoded: false)
        photo.fileType = "PNG"
        (photo.pixelWidth, photo.pixelHeight, photo.orientation) = (128, 64, 1)
        photo.captureDate = Date()
        photo.importDate = Date()
        photo.editDate = Date()
        try store.viewContext.save()
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }
        controller.showWindow(nil)
        controller.state.selectedPhotoIDs = [try #require(controller.state.photoOrder.first)]
        controller.state.mode = .develop
        let develop = controller.rootViewController.main.develop
        let panel = develop.adjustmentsPanelForTesting
        try await wait { develop.hasDrawnPhoto && panel.histogram != nil }
        let canvas = try #require(develop.canvasLayer as? CAMetalLayer)
        #expect(canvas.pixelFormat == .bgra8Unorm && panel.histogram?.isHDR == false)

        func control<Control: NSView>(_ identifier: String, _: Control.Type = Control.self) throws -> Control {
            try #require(panel.view.descendants.first { $0.accessibilityIdentifier() == identifier } as? Control)
        }
        let toggle: NSButton = try control("hdrToggle"), preview: NSButton = try control("previewForSDR"), visualize: NSButton = try control("visualizeHDR")
        let editor: CurveEditorView = try control("curveEditor")
        #expect(visualize.isHidden && !editor.isHDR)

        toggle.performClick(nil)
        #expect(photo.adjustments.hdr.isEnabled && !visualize.isHidden && editor.isHDR)
        try await wait { panel.histogram?.isHDR == true }
        #expect(panel.histogram?.isHDR == true)
        #expect(canvas.pixelFormat == .rgba16Float && canvas.preferredDynamicRange == .high)
        #expect(canvas.colorspace == CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))

        preview.performClick(nil)
        try await wait { panel.histogram?.isHDR == false }
        #expect(panel.histogram?.isHDR == false && canvas.pixelFormat == .bgra8Unorm, "the SDR rendition")
        #expect(editor.isHDR, "the curve still edits HDR")

        // Compare HDR and SDR: both in one view, with a line to drag, in place of the preview.
        let compare: NSButton = try control("compareRenditions"), overlay = develop.beforeAfterOverlay
        compare.performClick(nil)
        #expect(compare.state == .on && preview.state == .off)
        try await wait { overlay.arrangement?.draggable != nil }
        guard case .renditions(let shown, let middle)? = overlay.arrangement else { Issue.record("no comparison"); return }
        #expect(abs((middle - shown.minX) / shown.width - 0.5) < 0.02 && canvas.pixelFormat == .rgba16Float)
        overlay.onDrag?(0.2)
        try await wait { overlay.arrangement?.draggable.map { $0.dividerX < middle - 5 } == true }
        #expect(overlay.arrangement?.draggable.map { abs(($0.dividerX - $0.photo.minX) / $0.photo.width - 0.2) < 0.02 } == true)
        controller.state.beforeAfter = .split
        try await wait { if case .split? = overlay.arrangement { true } else { false } }
        #expect(overlay.arrangement?.draggable == nil, "Before/After shows in its place")
        controller.state.beforeAfter = nil
        preview.performClick(nil)
        #expect(compare.state == .off && preview.state == .on, "one or the other")
        preview.performClick(nil)

        // A click is one undo step in the app; here nothing ends the event it would be grouped by.
        let undo = try #require(store.viewContext.undoManager)
        store.viewContext.processPendingChanges()
        while undo.groupingLevel > 0 { undo.endUndoGrouping() }
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        toggle.performClick(nil)
        store.viewContext.processPendingChanges()
        undo.endUndoGrouping()
        #expect(!photo.adjustments.hdr.isEnabled && visualize.isHidden)
        try await wait { canvas.pixelFormat == .bgra8Unorm }
        #expect(canvas.pixelFormat == .bgra8Unorm)
        undo.undo()
        #expect(photo.adjustments.hdr.isEnabled, "it's undoable")
        undo.beginUndoGrouping()
        #expect(controller.perform(.hdr) && !photo.adjustments.hdr.isEnabled, "⇧H")
        store.viewContext.processPendingChanges()
        undo.endUndoGrouping()
        let item = MainMenu.hdrItem()
        #expect(controller.validateUserInterfaceItem(item) && item.state == .off)
    }
}

@MainActor
@Suite("HDR and SDR line")
struct RenditionLineTests {
    @Test func labelsBothSidesAndTakesOnlyItsOwnClicks() {
        let parent = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 440))
        let overlay = BeforeAfterOverlayView(frame: CGRect(x: 20, y: 20, width: 600, height: 400))
        parent.addSubview(overlay)
        overlay.arrangement = .renditions(photo: CGRect(x: 50, y: 0, width: 500, height: 400), dividerX: 300)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.shownLabels == ["HDR", "SDR"])
        #expect(overlay.hitTest(CGPoint(x: 320, y: 200)) === overlay)
        #expect(overlay.hitTest(CGPoint(x: 360, y: 200)) == nil, "the photo beside the line gets its clicks")
        var dragged: CGFloat?
        overlay.onDrag = { dragged = $0 }
        #expect(overlay.accessibilityPerformIncrement() && abs((dragged ?? 0) - 0.6) < 0.001)
        overlay.arrangement = .original(photo: CGRect(x: 50, y: 0, width: 500, height: 400), dividerX: 300)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.shownLabels == ["Original", "Super Resolution"])
        overlay.arrangement = nil
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.shownLabels.isEmpty && overlay.hitTest(CGPoint(x: 320, y: 200)) == nil)
    }
}

@MainActor
@Suite("HDR settings and commands", .serialized)
struct HDRCommandTests {
    @Test func shiftHIsHDR() {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "H", charactersIgnoringModifiers: "H", isARepeat: false, keyCode: 4)!
        #expect(KeyCommand(event: event) == .hdr)
        let item = MainMenu.hdrItem()
        #expect(item.keyEquivalent == "h" && item.keyEquivalentModifierMask == .shift && item.title == "Edit in HDR")
    }

    @Test func theDefaultIsOffAndTheGuideHasFourSlates() {
        #expect(!AppSettings.startsHDRPhotosInHDR && !AppSettings.shared.editsHDRPhotosInHDR)
        AppSettings.shared.editsHDRPhotosInHDR = true
        #expect(AppSettings.startsHDRPhotosInHDR)
        AppSettings.shared.editsHDRPhotosInHDR = false
        #expect(HDRGuideView.slates.count == 4 && Set(HDRGuideView.slates.map(\.imageName)).count == 4)
        for slate in HDRGuideView.slates {
            #expect(NSImage(named: slate.imageName)?.size == NSSize(width: HDRGuideView.pictureSide, height: HDRGuideView.pictureSide), "\(slate.imageName)")
            #expect(NSImage(systemSymbolName: slate.symbol, accessibilityDescription: nil) != nil, "\(slate.symbol)")
        }
    }

    @Test func metadataKnowsHDRPhotos() async throws {
        let directory = try TemporaryDirectory()
        let hdr = try writeHDRPhoto(in: directory)
        #expect(try #require(ImageMetadata.read(from: hdr)).isHDR, "an HDR color space")
        let plain = directory.url.appending(path: "plain.jpg")
        try Fixtures.writeJPEG(to: plain, width: 60, height: 40)
        #expect(try !#require(ImageMetadata.read(from: plain)).isHDR)
        var settings = ExportSettings()
        settings.outputsHDR = true
        let gain = directory.url.appending(path: "gain.jpg")
        let item = ExportItem(source: hdr, adjustments: hdrAdjustments(), metadata: PhotoMetadata(), keywords: [], rating: 0, captureDate: .now)
        try await PhotoExporter.export(item, to: gain, settings: settings, watermark: nil)
        #expect(try #require(ImageMetadata.read(from: gain)).isHDR, "a gain map")
    }

    /// The Export dialog's HDR Output, and the color spaces it offers.
    @Test func exportOffersHDR() throws {
        let form = ExportSettingsForm(settings: ExportSettings(), watermarks: WatermarkPresets(directory: try TemporaryDirectory().url))
        _ = form.section(.fileSettings, stateKey: "HDRCommandTests")
        form.updateControls()
        #expect(form.hdrCheckbox.state == .off && form.hdrCheckbox.isEnabled)
        #expect(form.colorSpacePopUp.itemTitles == ExportSettings.ColorSpace.allCases.map(\.title))
        form.hdrCheckbox.performClick(nil)
        #expect(form.settings.outputsHDR)
        #expect(form.colorSpacePopUp.itemTitles == ["HDR sRGB (Rec. 709)", "HDR P3", "HDR Rec. 2020"] && form.colorSpacePopUp.isEnabled)
        form.colorSpacePopUp.selectItem(at: 2)
        form.colorSpacePopUp.sendAction(form.colorSpacePopUp.action, to: form.colorSpacePopUp.target)
        #expect(form.settings.hdrColorSpace == .rec2020 && form.settings.colorSpace == .sRGB)
        form.hdrCheckbox.performClick(nil)
        #expect(form.colorSpacePopUp.itemTitles == ExportSettings.ColorSpace.allCases.map(\.title) && form.settings.bitDepth == 8)
    }
}

@MainActor
@Suite("Histogram clipping view")
struct HistogramClippingViewTests {
    @Test func shadowsAreOnWhiteByChannel() {
        func shown(_ r: Double, _ g: Double, _ b: Double) -> [Double] {
            pixel(HDRRenderer.clipping(patch(r, g, b), shadows: true, displayHeadroom: nil))
        }
        #expect(isClose(shown(0.2, 0.2, 0.2), [1, 1, 1], within: 0.01) && isClose(shown(1, 1, 1), [1, 1, 1], within: 0.01))
        #expect(isClose(shown(0, 0, 0), [0, 0, 0], within: 0.01))
        #expect(isClose(shown(0.1, 0, 0), [1, 0, 0], within: 0.01) && isClose(shown(0.1, 0.1, 0), [1, 1, 0], within: 0.01))
    }

    @Test func highlightsAreOnBlack() {
        func shown(_ r: Double, _ g: Double, _ b: Double, headroom: Double? = nil) -> [Double] {
            pixel(HDRRenderer.clipping(patch(r, g, b), shadows: false, displayHeadroom: headroom))
        }
        #expect(isClose(shown(0.8, 0.8, 0.8), [0, 0, 0], within: 0.01) && isClose(shown(1, 1, 1), [1, 1, 1], within: 0.01))
        #expect(isClose(shown(1, 0.5, 0.5), [1, 0, 0], within: 0.01), "only red is clipped")
        #expect(isClose(shown(1, 1, 1, headroom: 2), [0, 0, 0], within: 0.01), "SDR white isn't clipped in HDR")
        let near = shown(2, 1, 1, headroom: 2), beyond = shown(8, 8, 8, headroom: 2)
        #expect(near[0] > 0.9 && near[1] > 0.4 && near[2] < 0.1, "yellow: the display shows it")
        #expect(beyond[0] > 0.8 && beyond[1] < 0.1, "red: it doesn't")
        #expect(shown(1.5, 1.5, 1.5, headroom: 0)[1] < 0.1, "an SDR display shows none of it")
    }

    @Test func optionPressShowsTheClippingUntilLetGo() throws {
        let window = TestWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
        let view = HistogramView(frame: CGRect(x: 0, y: 0, width: 300, height: 260))
        window.contentView = view
        view.settings = HistogramSettings()
        view.isEditingEnabled = true
        view.layoutSubtreeIfNeeded()
        var zones: [HistogramZone?] = [], changes = 0
        view.onClippingZoneChange = { zones.append($0) }
        view.onChange = { _, _, _ in changes += 1 }
        func send(_ type: NSEvent.EventType, x: CGFloat, _ flags: NSEvent.ModifierFlags) {
            let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: view.bounds.maxY - 40), modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        send(.leftMouseDown, x: 75, .option)
        #expect(view.clippingZone == .shadows && zones == [.shadows])
        send(.leftMouseDragged, x: 77, .option)
        #expect(changes == 0, "a click that slips a little adjusts nothing")
        send(.leftMouseUp, x: 77, .option)
        #expect(zones == [.shadows, nil] && changes == 0)

        send(.leftMouseDown, x: 150, .option)
        send(.leftMouseDragged, x: 180, .option)
        #expect(view.clippingZone == .exposure && changes == 1, "a drag still adjusts")
        send(.leftMouseUp, x: 180, .option)
        send(.leftMouseDown, x: 150, [])
        #expect(view.clippingZone == nil, "only with Option")
        send(.leftMouseUp, x: 150, [])
    }
}
