import CoreGraphics
import CoreImage

/// A vectorscope of a rendered photo: every pixel placed by its hue (the angle) and saturation
/// (the distance from the center), drawn in its own color, the way Lightroom Classic 16's is.
///
/// Colors are split into luma and chroma (Y′CbCr) using the chosen color space's encoded values and
/// luminance weights: Cb runs left (yellow) to right (blue), Cr bottom (cyan) to top (red).
nonisolated struct Vectorscope: Equatable, Sendable {
    /// Bins across and up the plot.
    static let size = 256
    /// The rim (where the most saturated primary sits) as a fraction of the plot's side. The plot is
    /// a square as tall as the view (0.8 of its width), so the rim spans 0.65 of the width, as Lightroom's does.
    static let rimFraction = 0.8125

    var colorSpace: VectorscopeColorSpace
    /// `size` × `size` premultiplied RGBA, bottom row first: each bin in its pixels' average color,
    /// more opaque where there are more pixels.
    var pixels: [UInt8]

    /// The plot as an image the size of the bins.
    func image() -> CGImage? {
        let size = Self.size
        // CGImage rows run top first.
        var flipped = [UInt8](repeating: 0, count: pixels.count)
        let row = size * 4
        for y in 0..<size {
            flipped.replaceSubrange((size - 1 - y) * row..<(size - y) * row, with: pixels[y * row..<(y + 1) * row])
        }
        guard let provider = CGDataProvider(data: Data(flipped) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: colorSpace.imageColorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Geometry

nonisolated extension VectorscopeColorSpace {
    /// Chroma (Cb, Cr) of encoded RGB values in this space.
    func chroma(red: Double, green: Double, blue: Double) -> (cb: Double, cr: Double) {
        let (kr, kb) = lumaCoefficients
        let luma = kr * red + (1 - kr - kb) * green + kb * blue
        return ((blue - luma) / (2 * (1 - kb)), (red - luma) / (2 * (1 - kr)))
    }

    /// The primaries and secondaries, in the order they go around the scope.
    static let targets: [(name: String, rgb: (Double, Double, Double))] = [
        (String(localized: "Red"), (1, 0, 0)), (String(localized: "Magenta"), (1, 0, 1)), (String(localized: "Blue"), (0, 0, 1)),
        (String(localized: "Cyan"), (0, 1, 1)), (String(localized: "Green"), (0, 1, 0)), (String(localized: "Yellow"), (1, 1, 0)),
    ]

    /// Where each fully saturated primary and secondary sits: its angle (radians, counterclockwise
    /// from Cb's positive axis) and chroma.
    var targetPolar: [(angle: Double, radius: Double)] {
        Self.targets.map { target in
            let (cb, cr) = chroma(red: target.rgb.0, green: target.rgb.1, blue: target.rgb.2)
            return (atan2(cr, cb), (cb * cb + cr * cr).squareRoot())
        }
    }

    /// Like a broadcast vectorscope's targets (and Lightroom's ticks), the ticks mark each primary and
    /// secondary at 75% saturation.
    static let tickSaturation = 0.75
    /// How far out the most saturated tick sits, as a fraction of the rim.
    static let outermostTickFraction = 0.9

    /// The chroma at the scope's rim. Fully saturated colors fall at or past it, which spreads the
    /// colors of ordinary photos across the scope as Lightroom's does.
    var rimChroma: Double {
        (targetPolar.map(\.radius).max() ?? 0.5) * Self.tickSaturation / Self.outermostTickFraction
    }

    /// The angles of skin tones in this space: the middle one is drawn as the skin tone line, and
    /// the others bound the shaded wedge around it. Skin of every complexion falls close to the same
    /// hue, which is what makes the line useful.
    var skinToneAngles: (line: Double, range: ClosedRange<Double>) {
        // Light, medium and deep skin, in sRGB.
        let references: [(CGFloat, CGFloat, CGFloat)] = [(0.95, 0.80, 0.70), (0.80, 0.58, 0.45), (0.45, 0.30, 0.22)]
        let angles = references.map { reference in
            let rgb = Self.convert(reference, to: colorSpace)
            let (cb, cr) = chroma(red: rgb.0, green: rgb.1, blue: rgb.2)
            return atan2(cr, cb)
        }
        let margin = 4 * Double.pi / 180
        return (angles[1], (angles.min()! - margin)...(angles.max()! + margin))
    }

    /// An sRGB color's encoded values in `space`.
    private static func convert(_ rgb: (CGFloat, CGFloat, CGFloat), to space: CGColorSpace) -> (Double, Double, Double) {
        let source = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [rgb.0, rgb.1, rgb.2, 1])!
        let components = source.converted(to: space, intent: .relativeColorimetric, options: nil)?.components ?? [rgb.0, rgb.1, rgb.2]
        return (Double(components[0]), Double(components[1]), Double(components[2]))
    }

    /// The bin (column, row) chroma falls in, or nil when it's off the plot.
    func bin(cb: Double, cr: Double) -> (x: Int, y: Int)? {
        let scale = Vectorscope.rimFraction / 2 / rimChroma
        let x = Int(((cb * scale) + 0.5) * Double(Vectorscope.size))
        let y = Int(((cr * scale) + 0.5) * Double(Vectorscope.size))
        guard (0..<Vectorscope.size).contains(x), (0..<Vectorscope.size).contains(y) else { return nil }
        return (x, y)
    }
}

// MARK: - Calculating

/// Computes vectorscopes off the main thread: the photo is reduced, rendered into the chosen color
/// space, and each pixel binned on the CPU (a few tens of thousands of pixels).
nonisolated enum VectorscopeCalculator {
    /// The longest side the photo is reduced to first.
    static let maximumSide: CGFloat = 384

    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .cacheIntermediates: false,
    ])

    @concurrent
    static func vectorscope(of input: HistogramCalculator.Input, in colorSpace: VectorscopeColorSpace) async -> Vectorscope? {
        LargeStack.run {
            // The scope is about hue and saturation: what's brighter than SDR white is shown as if at white.
            vectorscope(of: input.isHDR ? HDRRenderer.normalized(input.image) : input.image, in: colorSpace)
        }
    }

    static func vectorscope(of image: CIImage, in colorSpace: VectorscopeColorSpace) -> Vectorscope? {
        guard !image.extent.isEmpty, !image.extent.isInfinite else { return nil }
        let extent = image.extent
        let scale = min(1, maximumSide / max(extent.width, extent.height))
        let width = Int((extent.width * scale).rounded(.down)), height = Int((extent.height * scale).rounded(.down))
        guard width >= 1, height >= 1 else { return nil }
        let reduced = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var values = [Float](repeating: 0, count: width * height * 4)
        context.render(reduced, toBitmap: &values, rowBytes: width * 16,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: colorSpace.colorSpace)
        return bin(values, pixelCount: width * height, in: colorSpace)
    }

    /// Bins encoded RGBA values (four per pixel) by their chroma.
    static func bin(_ values: [Float], pixelCount: Int, in colorSpace: VectorscopeColorSpace) -> Vectorscope {
        let size = Vectorscope.size
        var counts = [UInt32](repeating: 0, count: size * size)
        var sums = [SIMD3<Float>](repeating: .zero, count: size * size)
        let (kr, kb) = (Float(colorSpace.lumaCoefficients.red), Float(colorSpace.lumaCoefficients.blue))
        let kg = 1 - kr - kb
        let scale = Float(Vectorscope.rimFraction / 2 / colorSpace.rimChroma)
        let bins = Float(size)
        values.withUnsafeBufferPointer { values in
            for pixel in 0..<pixelCount {
                let red = values[pixel * 4], green = values[pixel * 4 + 1], blue = values[pixel * 4 + 2]
                let luma = kr * red + kg * green + kb * blue
                let cb = (blue - luma) / (2 * (1 - kb)), cr = (red - luma) / (2 * (1 - kr))
                let x = Int((cb * scale + 0.5) * bins), y = Int((cr * scale + 0.5) * bins)
                guard x >= 0, x < size, y >= 0, y < size else { continue }
                let index = y * size + x
                counts[index] += 1
                sums[index] += SIMD3(red, green, blue)
            }
        }

        // Opacity rises with the log of the count, so a few stray pixels still show but a large
        // patch of one color doesn't swamp everything else.
        let busiest = Float(counts.max() ?? 0)
        let logBusiest = log1p(max(busiest, 1))
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for index in counts.indices where counts[index] > 0 {
            let count = Float(counts[index])
            let alpha = min(1, 0.35 + 0.65 * log1p(count) / logBusiest)
            // The bin's average color at full brightness: the scope shows hue and saturation, not tone.
            let average = (sums[index] / count).clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1))
            let brightest = max(average.x, average.y, average.z)
            let color = brightest > 0.001 ? average / brightest : SIMD3<Float>(repeating: 1)
            pixels[index * 4] = UInt8((color.x * alpha * 255).rounded())
            pixels[index * 4 + 1] = UInt8((color.y * alpha * 255).rounded())
            pixels[index * 4 + 2] = UInt8((color.z * alpha * 255).rounded())
            pixels[index * 4 + 3] = UInt8((alpha * 255).rounded())
        }
        return Vectorscope(colorSpace: colorSpace, pixels: pixels)
    }
}
