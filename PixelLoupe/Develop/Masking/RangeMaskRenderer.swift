import CoreImage
import Foundation

/// Color, Luminance and Depth Range masks (RAW-318): selections made from the photo's own pixels, or its depth map,
/// rather than from shapes. The photo is measured in CIELAB (D65), on the GPU by `RangeMaskKernels.ci.metal` and on
/// the CPU (`lab`) when the eyedropper samples it, so a sample and what it selects agree.
nonisolated enum RangeMaskRenderer {
    /// Extended linear sRGB: what the kernels expect, whatever the context's working space.
    static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// The Color Range mask over `photo`'s extent, or nil when nothing has been sampled.
    static func colorRange(_ range: PhotoAdjustments.ColorRange, photo: CIImage) -> CIImage? {
        let samples = range.samples.prefix(PhotoAdjustments.ColorRange.maximumSamples)
        guard !samples.isEmpty else { return nil }
        // The kernel takes five; unused ones repeat the first (and aren't read).
        var vectors = samples.map { CIVector(x: $0.lightness, y: $0.a, z: $0.b, w: $0.spread) }
        while vectors.count < PhotoAdjustments.ColorRange.maximumSamples { vectors.append(vectors[0]) }
        let reach = self.reach(refine: range.refine)
        let arguments: [Any] = [linear(photo)] + vectors + [Float(samples.count), CIVector(x: reach.full, y: reach.falloff)]
        return RangeMaskKernels.colorRange.apply(extent: photo.extent, arguments: arguments)
    }

    /// How far past a sample's own spread (ΔE) a Color Range selects fully, and how far beyond that it falls off to
    /// nothing, for Refine at `refine` (0…1): a tight range at 0, a wide one at 1.
    static func reach(refine: Double) -> (full: Double, falloff: Double) {
        let refine = refine.clamped(to: 0...1)
        return (2 + 18 * refine, 4 + 26 * refine)
    }

    /// The Luminance Range mask over `photo`'s extent.
    static func luminanceRange(_ range: PhotoAdjustments.RangeSelection, photo: CIImage) -> CIImage? {
        luminanceMap(photo).flatMap { self.range(range, of: $0) }
    }

    /// The photo's luminance as gray, 0…1 (L* / 100): what Luminance Range selects from, and Show Luminance Map shows.
    static func luminanceMap(_ photo: CIImage) -> CIImage? {
        RangeMaskKernels.luminanceMap.apply(extent: photo.extent, arguments: [linear(photo)])
    }

    /// How much of each level of `map` (gray, 0…1: luminance, or depth from near to far) `range` selects.
    static func range(_ range: PhotoAdjustments.RangeSelection, of map: CIImage) -> CIImage? {
        let range = range.normalized
        let vector = CIVector(x: range.lower, y: range.lowerFull, z: range.upperFull, w: range.upper)
        return RangeMaskKernels.rangeWeight.apply(extent: map.extent, arguments: [map, vector])
    }

    private static func linear(_ image: CIImage) -> CIImage {
        image.matchedFromWorkingSpace(to: linearSRGB) ?? image
    }

    // MARK: - Sampling

    /// Linear sRGB to CIELAB (L 0…100), as the kernels do.
    static func lab(_ red: Double, _ green: Double, _ blue: Double) -> (l: Double, a: Double, b: Double) {
        let r = max(red, 0), g = max(green, 0), b = max(blue, 0)
        func curve(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116.0 }
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        let fx = curve(x), fy = curve(y), fz = curve(z)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// CIELAB back to sRGB (encoded, 0…1), for the sampled color's swatch.
    static func sRGB(lightness: Double, a: Double, b: Double) -> (red: Double, green: Double, blue: Double) {
        let fy = (lightness + 16) / 116, fx = fy + a / 500, fz = fy - b / 200
        func inverse(_ t: Double) -> Double { t * t * t > 0.008856 ? t * t * t : (t - 16.0 / 116.0) / 7.787 }
        let x = inverse(fx) * 0.95047, y = inverse(fy), z = inverse(fz) * 1.08883
        let linear = (3.2404542 * x - 1.5371385 * y - 0.4985314 * z,
                      -0.9692660 * x + 1.8760108 * y + 0.0415560 * z,
                      0.0556434 * x - 0.2040259 * y + 1.0572252 * z)
        func encode(_ v: Double) -> Double { ColorLUT.Transform.encodeSRGB(v.clamped(to: 0...1)) }
        return (encode(linear.0), encode(linear.1), encode(linear.2))
    }

    /// A Color Range sample from linear sRGB pixels (RGBA, 4 floats each): their average color, and how far most of
    /// them (nine in ten) are from it, so a drag over varied colors selects them all.
    static func colorSample(fromLinearRGBA pixels: [Float]) -> PhotoAdjustments.ColorSample? {
        let count = pixels.count / 4
        guard count > 0 else { return nil }
        let colors = (0..<count).map { lab(Double(pixels[$0 * 4]), Double(pixels[$0 * 4 + 1]), Double(pixels[$0 * 4 + 2])) }
        let n = Double(count)
        let mean = (colors.reduce(0) { $0 + $1.l } / n, colors.reduce(0) { $0 + $1.a } / n, colors.reduce(0) { $0 + $1.b } / n)
        var distances = colors.map { hypot(($0.l - mean.0) * 0.5, hypot($0.a - mean.1, $0.b - mean.2)) }
        distances.sort()
        let spread = count < 10 ? 0 : distances[min(count - 1, count * 9 / 10)]
        func rounded(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return .init(lightness: rounded(mean.0), a: rounded(mean.1), b: rounded(mean.2), spread: rounded(min(spread, 40)))
    }

    /// The range a Luminance or Depth Range eyedropper sets from sampled levels (0…1): around the one value of a
    /// click, or the middle nine-tenths of a drag's.
    static func range(sampling levels: [Double]) -> PhotoAdjustments.RangeSelection? {
        guard !levels.isEmpty else { return nil }
        let sorted = levels.sorted()
        let low = sorted[sorted.count / 20], high = sorted[min(sorted.count - 1, sorted.count * 19 / 20)]
        let range = PhotoAdjustments.RangeSelection.sampled(low: low, high: high)
        func rounded(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return .init(lower: rounded(range.lower), lowerFull: rounded(range.lowerFull), upperFull: rounded(range.upperFull),
                     upper: rounded(range.upper))
    }

    /// Luminance (0…1) of linear sRGB pixels (RGBA, 4 floats each).
    static func luminanceLevels(fromLinearRGBA pixels: [Float]) -> [Double] {
        (0..<(pixels.count / 4)).map {
            (lab(Double(pixels[$0 * 4]), Double(pixels[$0 * 4 + 1]), Double(pixels[$0 * 4 + 2])).l / 100).clamped(to: 0...1)
        }
    }
}

nonisolated enum RangeMaskKernels {
    static let luminanceMap = color("luminanceMap")
    static let rangeWeight = color("rangeWeight")
    static let colorRange = color("colorRange")

    private static let library: Data? = Bundle.main.url(forResource: "default", withExtension: "metallib")
        .flatMap { try? Data(contentsOf: $0) }

    private static func color(_ name: String) -> CIColorKernel {
        guard let library, let kernel = try? CIColorKernel(functionName: name, fromMetalLibraryData: library) else {
            fatalError("The Core Image kernel \(name) is missing from the app's Metal library.")
        }
        return kernel
    }
}
