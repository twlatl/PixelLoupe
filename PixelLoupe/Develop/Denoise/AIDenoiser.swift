import Accelerate
import CoreImage
import Foundation

/// Denoises one square tile in place: planar RGB (all red, then green, then blue), sRGB-encoded 0…1, rows from the top.
/// AI Denoise's model (``DenoiseModel``), or a stand-in in tests.
nonisolated protocol TileDenoising: Sendable {
    /// The tile's width and height in pixels.
    var tileSide: Int { get }
    /// False when the tile couldn't be denoised (the whole run is then given up).
    func denoise(_ tile: UnsafeMutableBufferPointer<Float>) -> Bool
}

/// Runs AI Denoise's model over a whole photo (RAW-316).
///
/// The model was trained on sRGB photos (NAFNet, on the SIDD smartphone dataset), so it's given the RAW engine's linear
/// stage scaled so its brightest pixels (bar a few) reach 1 and sRGB-encoded, in overlapping tiles. Each tile's result is
/// blended into its neighbours with linear ramps over the overlap, so no seams show, and only a band of rows as tall as
/// a tile is kept in floating point at once.
nonisolated enum AIDenoiser {
    /// The model's output for the whole photo: sRGB-encoded RGB, 16 bits per channel, rows from the top, in the
    /// encoding `encodingScale` gave it, and the average of the stage it was made from.
    struct Result: Sendable {
        var width: Int
        var height: Int
        /// `width` × `height` × 3 values.
        var pixels: [UInt16]
        /// What the stage was multiplied by before it was encoded.
        var encodingScale: Float
        /// The stage's average linear RGB, at As Shot white balance and no exposure.
        var referenceMean: SIMD3<Float>
    }

    /// The share of the brightest pixels allowed to clip in the encoding (they keep the photo's own pixels).
    static let clippedShare = 0.001

    /// The stage `stage` (from the origin) denoised by `denoiser`; nil when it's cancelled or a tile fails.
    static func run(_ stage: CIImage, denoiser: any TileDenoising, context: CIContext,
                    progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) -> Result? {
        let extent = stage.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let stage = stage.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let width = Int(extent.width), height = Int(extent.height)
        let stageMean = mean(of: stage, context: context)
        let encodingScale = 1 / max(brightEnd(of: stage, context: context) * 1.05, 1 / 256)
        let encoded = encode(stage, scale: encodingScale)

        let side = denoiser.tileSide, overlap = max(8, side / 8)
        let xs = positions(width, side: side, overlap: overlap), ys = positions(height, side: side, overlap: overlap)
        var output = [UInt16](repeating: 0, count: width * height * 3)
        // A band of `side` rows: the weighted sum of each channel, and of the weights.
        var sums = [Float](repeating: 0, count: 3 * side * width)
        var weights = [Float](repeating: 0, count: side * width)
        var rgba = [Float](repeating: 0, count: side * side * 4)
        var tile = [Float](repeating: 0, count: side * side * 3)
        var alpha = [Float](repeating: 0, count: side * side)
        var row = [Float](repeating: 0, count: max(width, side))
        let count = Double(xs.count * ys.count)
        var done = 0.0

        for (yi, y0) in ys.enumerated() {
            let rows = min(side, height - y0)
            let rampY = ramp(side: side, overlap: overlap, first: yi == 0, last: yi == ys.count - 1)
            for (xi, x0) in xs.enumerated() {
                if isCancelled() { return nil }
                // The tile's square, in Core Image's coordinates (from the bottom); past the edges repeats the edge.
                let bounds = CGRect(x: x0, y: height - y0 - side, width: side, height: side)
                context.render(encoded, toBitmap: &rgba, rowBytes: side * 16, bounds: bounds, format: .RGBAf, colorSpace: nil)
                planes(rgba, into: &tile, alpha: &alpha, side: side)
                let ok = tile.withUnsafeMutableBufferPointer { denoiser.denoise($0) }
                guard ok else { return nil }
                let rampX = ramp(side: side, overlap: overlap, first: xi == 0, last: xi == xs.count - 1)
                let columns = min(side, width - x0)
                for r in 0..<rows {
                    // Weights for this row of the tile, then each channel's weighted values added to the band.
                    var wy = rampY[r]
                    vDSP_vsmul(rampX, 1, &wy, &row, 1, vDSP_Length(columns))
                    let band = r * width + x0
                    weights.withUnsafeMutableBufferPointer { w in
                        vDSP_vadd(row, 1, w.baseAddress! + band, 1, w.baseAddress! + band, 1, vDSP_Length(columns))
                    }
                    for c in 0..<3 {
                        tile.withUnsafeBufferPointer { t in
                            sums.withUnsafeMutableBufferPointer { s in
                                let sum = s.baseAddress! + c * side * width + band
                                vDSP_vma(t.baseAddress! + c * side * side + r * side, 1, row, 1, sum, 1, sum, 1, vDSP_Length(columns))
                            }
                        }
                    }
                }
                done += 1
                progress(done / count)
            }
            // Rows above the next band of tiles are finished: write them out and move the rest of the band up.
            let next = yi + 1 < ys.count ? ys[yi + 1] : height
            let finished = next - y0
            for r in 0..<finished { finish(row: r, of: y0, sums: sums, weights: weights, width: width, side: side, into: &output) }
            shiftBand(&sums, &weights, by: finished, width: width, side: side)
        }
        // The model, working on encoded pixels, moves the photo's average color a little (a few percent in deep shadows).
        // The reference is moved to make up for it, so the denoised photo keeps the original's color and brightness.
        var result = Result(width: width, height: height, pixels: output, encodingScale: encodingScale, referenceMean: stageMean)
        if let denoised = image(of: result) {
            let correction = meanCorrection(stage: stage, denoised: denoised, encodingScale: encodingScale, context: context)
            result.referenceMean = stageMean / correction
        }
        return result
    }

    /// The model's output as an image: sRGB-encoded 16-bit RGB, which Core Image decodes into its linear working space.
    static func cgImage(of result: Result) -> CGImage? {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let data = result.pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: result.width, height: result.height, bitsPerComponent: 16, bitsPerPixel: 48,
                       bytesPerRow: result.width * 6, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func image(of result: Result) -> CIImage? { cgImage(of: result).map { CIImage(cgImage: $0) } }

    /// The stage's average over the denoised stage's, per channel, where neither clipped in the encoding, measured on
    /// copies at most 1024 pixels on their long edge. `denoised` is linear and multiplied by `encodingScale`.
    static func meanCorrection(stage: CIImage, denoised: CIImage, encodingScale: Float, context: CIContext) -> SIMD3<Float> {
        let extent = stage.extent
        let scale = min(1, 1024 / max(extent.width, extent.height))
        func small(_ image: CIImage) -> [Float] {
            let shrunk = scale < 1
                ? image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
                : image
            let bounds = CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(.down), height: (extent.height * scale).rounded(.down))
            var pixels = [Float](repeating: 0, count: Int(bounds.width * bounds.height) * 4)
            context.render(shrunk, toBitmap: &pixels, rowBytes: Int(bounds.width) * 16, bounds: bounds, format: .RGBAf, colorSpace: nil)
            return pixels
        }
        let k = encodingScale
        let s = small(stage), d = small(denoised)
        var sumStage = SIMD3<Float>(repeating: 0), sumDenoised = SIMD3<Float>(repeating: 0)
        for i in Swift.stride(from: 0, to: s.count, by: 4) {
            let a = SIMD3(s[i], s[i + 1], s[i + 2]), b = SIMD3(d[i], d[i + 1], d[i + 2])
            guard a.max() * k < 0.9, b.max() < 0.9 else { continue }
            sumStage += a
            sumDenoised += b / k
        }
        let correction = sumStage / sumDenoised
        // Nothing to go on (all clipped, or black): no correction.
        return SIMD3(correction.x.isFinite && correction.x > 0 ? correction.x : 1, correction.y.isFinite && correction.y > 0 ? correction.y : 1,
                     correction.z.isFinite && correction.z > 0 ? correction.z : 1)
    }

    /// The tiles' starts along a side `length` long: `side` apart less the overlap, the last one flush with the end.
    static func positions(_ length: Int, side: Int, overlap: Int) -> [Int] {
        guard length > side else { return [0] }
        let stride = side - overlap
        var starts = Array(Swift.stride(from: 0, to: length - side, by: stride))
        starts.append(length - side)
        return starts
    }

    /// A tile's weights along one side: rising over the overlap from a neighbour before it, falling toward one after.
    /// Two neighbours' ramps add up to 1 where they overlap by exactly `overlap`.
    static func ramp(side: Int, overlap: Int, first: Bool, last: Bool) -> [Float] {
        (0..<side).map { t in
            var w: Float = 1
            if !first { w = min(w, Float(t + 1) / Float(overlap + 1)) }
            if !last { w = min(w, Float(side - t) / Float(overlap + 1)) }
            return w
        }
    }

    /// The stage scaled by `scale`, clipped to 0…1 and sRGB-encoded: what the model sees.
    static func encode(_ stage: CIImage, scale: Float) -> CIImage {
        let s = CGFloat(scale)
        return stage.clampedToExtent()
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: s, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: s, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: s, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            .applyingFilter("CIColorClamp")
            .applyingFilter("CILinearToSRGBToneCurve")
    }

    /// The stage's average RGB, as the stage filter measures it (``DenoiseStageFilter``).
    static func mean(of image: CIImage, context: CIContext) -> SIMD3<Float> {
        let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var pixel = [Float](repeating: 0, count: 4)
        context.render(average, toBitmap: &pixel, rowBytes: 16, bounds: average.extent, format: .RGBAf, colorSpace: nil)
        return SIMD3(pixel[0], pixel[1], pixel[2])
    }

    /// How bright the stage's brightest pixels are, leaving out the brightest ``clippedShare``: each pixel's largest
    /// channel, measured on a copy at most 512 pixels on its long edge.
    static func brightEnd(of image: CIImage, context: CIContext) -> Float {
        let extent = image.extent
        let scale = min(1, 512 / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = small.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        guard width > 0, height > 0 else { return 1 }
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(small, toBitmap: &pixels, rowBytes: width * 16, bounds: bounds, format: .RGBAf, colorSpace: nil)
        var tops = (0..<(width * height)).map { max(pixels[$0 * 4], pixels[$0 * 4 + 1], pixels[$0 * 4 + 2]) }
        tops.sort()
        let index = min(tops.count - 1, Int(Double(tops.count) * (1 - clippedShare)))
        return max(tops[index], 0)
    }

    /// RGBA pixels to the tile's three planes.
    private static func planes(_ rgba: [Float], into tile: inout [Float], alpha: inout [Float], side: Int) {
        let n = side * side
        rgba.withUnsafeBufferPointer { source in
            tile.withUnsafeMutableBufferPointer { planes in
                alpha.withUnsafeMutableBufferPointer { a in
                    var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: vImagePixelCount(side),
                                            width: vImagePixelCount(side), rowBytes: side * 16)
                    var r = vImage_Buffer(data: planes.baseAddress!, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                    var g = vImage_Buffer(data: planes.baseAddress! + n, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                    var b = vImage_Buffer(data: planes.baseAddress! + 2 * n, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                    var alphaPlane = vImage_Buffer(data: a.baseAddress!, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
                    // The ARGB conversion takes the channels in memory order, so RGBA comes out as red, green, blue, alpha.
                    vImageConvert_ARGBFFFFtoPlanarF(&src, &r, &g, &b, &alphaPlane, vImage_Flags(kvImageNoFlags))
                }
            }
        }
    }

    /// Row `r` of the band (image row `top + r`): the weighted average, clipped to 0…1, as 16-bit values.
    private static func finish(row r: Int, of top: Int, sums: [Float], weights: [Float], width: Int, side: Int, into output: inout [UInt16]) {
        var values = [Float](repeating: 0, count: width)
        var low: Float = 0, high: Float = 1, full: Float = 65535
        output.withUnsafeMutableBufferPointer { out in
            for c in 0..<3 {
                sums.withUnsafeBufferPointer { s in
                    weights.withUnsafeBufferPointer { w in
                        vDSP_vdiv(w.baseAddress! + r * width, 1, s.baseAddress! + c * side * width + r * width, 1, &values, 1, vDSP_Length(width))
                    }
                }
                vDSP_vclip(values, 1, &low, &high, &values, 1, vDSP_Length(width))
                vDSP_vsmul(values, 1, &full, &values, 1, vDSP_Length(width))
                vDSP_vfixru16(values, 1, out.baseAddress! + (top + r) * width * 3 + c, 3, vDSP_Length(width))
            }
        }
    }

    /// Moves the band's rows after the first `count` to its top and clears the rest.
    private static func shiftBand(_ sums: inout [Float], _ weights: inout [Float], by count: Int, width: Int, side: Int) {
        guard count > 0 else { return }
        let kept = (side - count) * width
        func shift(_ plane: UnsafeMutablePointer<Float>) {
            if kept > 0 { memmove(plane, plane + count * width, kept * MemoryLayout<Float>.stride) }
            (plane + kept).update(repeating: 0, count: count * width)
        }
        sums.withUnsafeMutableBufferPointer { s in
            for c in 0..<3 { shift(s.baseAddress! + c * side * width) }
        }
        weights.withUnsafeMutableBufferPointer { shift($0.baseAddress!) }
    }
}
