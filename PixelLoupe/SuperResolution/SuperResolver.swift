import Accelerate
import Foundation

/// Runs Super Resolution's model over a whole photo (RAW-317).
///
/// The model was trained on sRGB photos, so each tile of the linear pixels is scaled by the brightest one and
/// sRGB-encoded. Its result is then pulled back to agree with the input ("back projection": the difference between the
/// input and the result scaled back down is added to the result), so colors and tones stay the original's and only
/// detail is new. Tiles overlap and are blended with linear ramps, and only a band of rows as tall as a tile is kept
/// in floating point at once.
nonisolated enum SuperResolver {
    /// How much each side grows.
    static let factor = 2

    /// `pixels` (interleaved linear RGB, rows from the top) at twice the size, divided by `peak`; nil when a tile
    /// fails or it's cancelled.
    static func run(
        pixels: [Float16], width: Int, height: Int, peak: Float, upscaler: any TileUpscaling,
        progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }
    ) -> [Float16]? {
        precondition(pixels.count == width * height * 3)
        let side = upscaler.tileSide, overlap = max(8, side / 8)
        let xs = AIDenoiser.positions(width, side: side, overlap: overlap)
        let ys = AIDenoiser.positions(height, side: side, overlap: overlap)
        let outSide = side * factor, outOverlap = overlap * factor, outWidth = width * factor, outHeight = height * factor
        var output = [Float16](repeating: 0, count: outWidth * outHeight * 3)
        // A band of `outSide` rows: the weighted sum of each channel, and of the weights.
        var sums = [Float](repeating: 0, count: 3 * outSide * outWidth)
        var weights = [Float](repeating: 0, count: outSide * outWidth)
        var input = [Float](repeating: 0, count: 3 * side * side)
        var tile = [Float](repeating: 0, count: 3 * outSide * outSide)
        var row = [Float](repeating: 0, count: max(outWidth, outSide))
        let scale = 1 / max(peak, 1e-6)
        let count = Double(xs.count * ys.count)
        var done = 0.0

        for (yi, y0) in ys.enumerated() {
            let top = y0 * factor
            let rows = min(outSide, outHeight - top)
            let rampY = AIDenoiser.ramp(side: outSide, overlap: outOverlap, first: yi == 0, last: yi == ys.count - 1)
            for (xi, x0) in xs.enumerated() {
                if isCancelled() { return nil }
                fill(&input, from: pixels, width: width, height: height, x0: x0, y0: y0, side: side, scale: scale)
                // A copy, since the model may write on its input.
                var given = input
                let ok = given.withUnsafeMutableBufferPointer { given in
                    tile.withUnsafeMutableBufferPointer { upscaler.upscale(given, into: $0) }
                }
                guard ok else { return nil }
                backProject(&tile, onto: input, side: side)
                look(&tile, up: decodingTable)

                let left = x0 * factor
                let columns = min(outSide, outWidth - left)
                let rampX = AIDenoiser.ramp(side: outSide, overlap: outOverlap, first: xi == 0, last: xi == xs.count - 1)
                for r in 0..<rows {
                    var wy = rampY[r]
                    vDSP_vsmul(rampX, 1, &wy, &row, 1, vDSP_Length(columns))
                    let band = r * outWidth + left
                    weights.withUnsafeMutableBufferPointer { w in
                        vDSP_vadd(row, 1, w.baseAddress! + band, 1, w.baseAddress! + band, 1, vDSP_Length(columns))
                    }
                    for c in 0..<3 {
                        tile.withUnsafeBufferPointer { t in
                            sums.withUnsafeMutableBufferPointer { s in
                                let sum = s.baseAddress! + c * outSide * outWidth + band
                                vDSP_vma(t.baseAddress! + c * outSide * outSide + r * outSide, 1, row, 1, sum, 1, sum, 1, vDSP_Length(columns))
                            }
                        }
                    }
                }
                done += 1
                progress(done / count)
            }
            // Rows above the next band of tiles are finished: write them out and move the rest of the band up.
            let next = yi + 1 < ys.count ? ys[yi + 1] * factor : outHeight
            let finished = next - top
            write(finished, from: sums, weights: weights, width: outWidth, side: outSide, into: &output, at: top)
            shift(&sums, &weights, by: finished, width: outWidth, side: outSide)
        }
        return output
    }

    /// The tile at (`x0`, `y0`) as planes, scaled and sRGB-encoded; past the edges repeats the edge. The loops here and
    /// below go through Accelerate so a Debug build isn't many times slower.
    private static func fill(_ tile: inout [Float], from pixels: [Float16], width: Int, height: Int, x0: Int, y0: Int,
                             side: Int, scale: Float) {
        let columns = min(side, width - x0)
        var row = [Float](repeating: 0, count: columns * 3)
        var scale = scale
        tile.withUnsafeMutableBufferPointer { out in
            pixels.withUnsafeBufferPointer { input in
                row.withUnsafeMutableBufferPointer { row in
                    for y in 0..<side {
                        let line = min(y0 + y, height - 1) * width
                        convert(input.baseAddress! + (line + x0) * 3, to: row.baseAddress!, count: columns * 3)
                        for c in 0..<3 {
                            let destination = out.baseAddress! + c * side * side + y * side
                            vDSP_vsmul(row.baseAddress! + c, 3, &scale, destination, 1, vDSP_Length(columns))
                            if columns < side {
                                var last = destination[columns - 1]
                                vDSP_vfill(&last, destination + columns, 1, vDSP_Length(side - columns))
                            }
                        }
                    }
                }
            }
        }
        look(&tile, up: encodingTable)
    }

    /// Half floats to floats.
    static func convert(_ source: UnsafePointer<Float16>, to destination: UnsafeMutablePointer<Float>, count: Int) {
        var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
        var to = vImage_Buffer(data: destination, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
        vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
    }

    /// sRGB-encoded values for 65536 linear ones.
    private static let encodingTable: [Float] = (0..<65536).map { i in
        let v = Float(i) / 65535
        return v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
    }

    /// Linear values for 65536 encoded ones.
    private static let decodingTable: [Float] = (0..<65536).map { i in
        let v = Float(i) / 65535
        return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }

    /// Replaces each value, clipped to 0…1, with `table`'s for it.
    private static func look(_ values: inout [Float], up table: [Float]) {
        var low: Float = 0, high: Float = 1, scale: Float = 65535, offset: Float = 0
        let count = vDSP_Length(values.count)
        values.withUnsafeMutableBufferPointer { values in
            let base = values.baseAddress!
            vDSP_vclip(base, 1, &low, &high, base, 1, count)
            vDSP_vtabi(base, 1, &scale, &offset, table, vDSP_Length(table.count), base, 1, count)
        }
    }

    /// Adds to `output` what it's missing of `input`: the difference between the input and the output averaged back down,
    /// spread smoothly over the larger pixels.
    static func backProject(_ output: inout [Float], onto input: [Float], side: Int) {
        let outSide = side * factor, n = vDSP_Length(side)
        var quarter: Float = 0.25, near: Float = 0.75, far: Float = 0.25, one: Float = 1
        // What's missing, a row and a column wider on each side, repeating the edges.
        let wide = side + 2
        var residual = [Float](repeating: 0, count: wide * wide)
        var sum = [Float](repeating: 0, count: side), lower = [Float](repeating: 0, count: side)
        var blended = [Float](repeating: 0, count: wide)
        output.withUnsafeMutableBufferPointer { out in
            input.withUnsafeBufferPointer { input in
                residual.withUnsafeMutableBufferPointer { residual in
                    let residual = residual.baseAddress!
                    for c in 0..<3 {
                        let plane = out.baseAddress! + c * outSide * outSide
                        for y in 0..<side {
                            let upper = plane + 2 * y * outSide
                            vDSP_vadd(upper, 2, upper + 1, 2, &sum, 1, n)
                            vDSP_vadd(upper + outSide, 2, upper + outSide + 1, 2, &lower, 1, n)
                            vDSP_vadd(sum, 1, lower, 1, &sum, 1, n)
                            vDSP_vsmul(sum, 1, &quarter, &sum, 1, n)
                            let line = residual + (y + 1) * wide + 1
                            vDSP_vsub(sum, 1, input.baseAddress! + c * side * side + y * side, 1, line, 1, n)
                            line[-1] = line[0]
                            line[side] = line[side - 1]
                        }
                        residual.update(from: residual + wide, count: wide)
                        (residual + (side + 1) * wide).update(from: residual + side * wide, count: wide)
                        // Bilinear: each large pixel is a quarter of the way from its small pixel to the next one over.
                        blended.withUnsafeMutableBufferPointer { blended in
                            let blended = blended.baseAddress!
                            for y in 0..<outSide {
                                let row = residual + (y / 2 + 1) * wide
                                let other = y % 2 == 0 ? row - wide : row + wide
                                vDSP_vsmsma(row, 1, &near, other, 1, &far, blended, 1, vDSP_Length(wide))
                                let line = plane + y * outSide
                                // Left and right halves of each small pixel.
                                for (half, neighbor) in [(0, blended), (1, blended + 2)] {
                                    vDSP_vsmsma(blended + 1, 1, &near, neighbor, 1, &far, &sum, 1, n)
                                    vDSP_vsma(&sum, 1, &one, line + half, 2, line + half, 2, n)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The band's first `count` rows, weighted averages, into the image from row `top`.
    private static func write(_ count: Int, from sums: [Float], weights: [Float], width: Int, side: Int,
                              into output: inout [Float16], at top: Int) {
        var row = [Float](repeating: 0, count: width * 3)
        output.withUnsafeMutableBufferPointer { out in
            sums.withUnsafeBufferPointer { s in
                weights.withUnsafeBufferPointer { w in
                    row.withUnsafeMutableBufferPointer { row in
                        for r in 0..<count {
                            for c in 0..<3 {
                                vDSP_vdiv(w.baseAddress! + r * width, 1, s.baseAddress! + c * side * width + r * width, 1,
                                          row.baseAddress! + c, 3, vDSP_Length(width))
                            }
                            var from = vImage_Buffer(data: row.baseAddress!, height: 1, width: vImagePixelCount(width * 3), rowBytes: width * 12)
                            var to = vImage_Buffer(data: out.baseAddress! + (top + r) * width * 3, height: 1,
                                                   width: vImagePixelCount(width * 3), rowBytes: width * 6)
                            vImageConvert_PlanarFtoPlanar16F(&from, &to, vImage_Flags(kvImageNoFlags))
                        }
                    }
                }
            }
        }
    }

    /// Moves the band's rows after the first `count` to its top and clears the rest.
    private static func shift(_ sums: inout [Float], _ weights: inout [Float], by count: Int, width: Int, side: Int) {
        guard count > 0 else { return }
        let kept = (side - count) * width
        func move(_ plane: UnsafeMutablePointer<Float>) {
            if kept > 0 { memmove(plane, plane + count * width, kept * MemoryLayout<Float>.stride) }
            (plane + kept).update(repeating: 0, count: count * width)
        }
        sums.withUnsafeMutableBufferPointer { s in
            for c in 0..<3 { move(s.baseAddress! + c * side * width) }
        }
        weights.withUnsafeMutableBufferPointer { move($0.baseAddress!) }
    }
}
