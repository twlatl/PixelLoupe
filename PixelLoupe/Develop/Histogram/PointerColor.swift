import CoreImage

/// The color of the photo under the pointer, shown under the histogram (Lightroom's Show RGB / Lab
/// Color Values).
nonisolated struct PointerColor: Equatable, Sendable {
    /// Encoded values in the vectorscope's color space, 0…1.
    var red: Double
    var green: Double
    var blue: Double
    /// CIE L*a*b* (D50, as Lightroom and Photoshop give it).
    var lightness: Double
    var a: Double
    var b: Double
    /// How far above SDR white it is, in stops, on a photo edited in HDR.
    var stopsAboveWhite = 0.0

    /// The text under the histogram, for example "R 45.2  G 40.1  B 38.0 %".
    func text(_ values: HistogramSettings.ColorValues, percentages: Bool) -> String {
        // Red, green and blue stop at 100% and say nothing more about a color in HDR; its stops do.
        if stopsAboveWhite >= 0.05 {
            return "HDR +" + stopsAboveWhite.formatted(.number.precision(.fractionLength(1)))
        }
        switch values {
        case .rgb where percentages:
            let format = { (value: Double) in (value.clamped(to: 0...1) * 100).formatted(.number.precision(.fractionLength(1))) }
            return "R \(format(red))   G \(format(green))   B \(format(blue)) %"
        case .rgb:
            let format = { (value: Double) in String(Int((value.clamped(to: 0...1) * 255).rounded())) }
            return "R \(format(red))   G \(format(green))   B \(format(blue))"
        case .lab:
            let format = { (value: Double) in value.formatted(.number.precision(.fractionLength(1))) }
            return "L \(format(lightness))   a \(format(a))   b \(format(b))"
        }
    }

    /// L*a*b* (D50) of linear sRGB values.
    static func lab(linearRed red: Double, green: Double, blue: Double) -> (l: Double, a: Double, b: Double) {
        // Linear sRGB → XYZ, Bradford-adapted to D50.
        let x = 0.4360747 * red + 0.3850649 * green + 0.1430804 * blue
        let y = 0.2225045 * red + 0.7168786 * green + 0.0606169 * blue
        let z = 0.0139322 * red + 0.0971045 * green + 0.7141733 * blue
        func f(_ t: Double) -> Double {
            t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116
        }
        let fx = f(x / 0.9642), fy = f(y), fz = f(z / 0.8249)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }
}

/// Reads single pixels of the rendered photo. Core Image renders only the pixel asked for, so it's
/// cheap enough to follow the pointer.
nonisolated enum PointerColorSampler {
    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .cacheIntermediates: false,
    ])

    @concurrent
    static func color(of input: HistogramCalculator.Input, at point: CGPoint, in colorSpace: VectorscopeColorSpace) async -> PointerColor? {
        LargeStack.run { color(of: input.image, at: point, in: colorSpace, isHDR: input.isHDR) }
    }

    /// The color of the pixel at `point` (in the image's coordinates).
    static func color(of image: CIImage, at point: CGPoint, in colorSpace: VectorscopeColorSpace, isHDR: Bool = false) -> PointerColor? {
        let pixel = CGRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)
        guard image.extent.intersects(pixel) else { return nil }
        var encoded = [Float](repeating: 0, count: 4)
        var linear = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &encoded, rowBytes: 16, bounds: pixel, format: .RGBAf, colorSpace: colorSpace.colorSpace)
        context.render(image, toBitmap: &linear, rowBytes: 16, bounds: pixel, format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        let lab = PointerColor.lab(linearRed: Double(linear[0]), green: Double(linear[1]), blue: Double(linear[2]))
        return PointerColor(red: Double(encoded[0]), green: Double(encoded[1]), blue: Double(encoded[2]),
                            lightness: lab.l, a: lab.a, b: lab.b,
                            stopsAboveWhite: isHDR ? max(0, log2(Double(max(linear[0], linear[1], linear[2], 1)))) : 0)
    }
}
