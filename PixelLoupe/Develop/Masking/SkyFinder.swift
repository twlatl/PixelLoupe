import CoreGraphics
import Foundation

/// Finds the sky in a photo for Sky masks (RAW-318). Vision has no sky segmentation, so this looks for it the way
/// a person would: smooth, fairly bright color that reaches the top of the frame, grown downward from there while
/// the color changes only gradually (a sky's gradient, not the edge of a roof or a tree), with the gaps it leaves
/// that look just like the sky around them (sky between branches, small clouds) filled in. The edge is then pulled
/// onto the photo's own edges with ``GuidedMatte``. It's found once per photo and kept by ``SubjectMatteStore``.
///
/// It looks at a small copy of the photo (`workingLongEdge`), so it takes a few tens of milliseconds.
nonisolated enum SkyFinder {
    /// Part of the cache key: change it when the way the sky is found changes, so old mattes aren't kept.
    static let version = 1
    static let workingLongEdge = 384
    /// Less sky than this share of the frame counts as none.
    static let minimumShare = 0.02

    /// The sky in `image` as a matte the image's size, `.noSubject` when there's none, or nil if it couldn't look.
    @Sendable static func find(in image: CGImage) -> SubjectMatteStore.Matte? {
        guard let small = Pixels(image, longEdge: workingLongEdge) else { return nil }
        let mask = skyMask(small)
        let covered = mask.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard Double(covered) >= Double(mask.count) * minimumShare else { return .noSubject }
        return refined(mask, width: small.width, height: small.height, onto: image)
    }

    /// Which pixels of `pixels` are sky.
    static func skyMask(_ pixels: Pixels) -> [Bool] {
        let width = pixels.width, height = pixels.height, count = width * height
        let lab = pixels.lab
        let texture = Self.texture(lab, width: width, height: height)
        func distance(_ i: Int, _ j: Int) -> Float {
            let dl = lab[i * 3] - lab[j * 3], da = lab[i * 3 + 1] - lab[j * 3 + 1], db = lab[i * 3 + 2] - lab[j * 3 + 2]
            return (dl * dl + da * da + db * db).squareRoot()
        }
        // Could be sky: not dark, smooth, and not foliage green.
        var candidate = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let l = lab[i * 3], a = lab[i * 3 + 1], b = lab[i * 3 + 2]
            let foliage = a < -12 && b > 8
            candidate[i] = l > 22 && texture[i] < 3.5 && !foliage
        }

        // Seeds: the smooth candidates along the top of the frame.
        var sky = [Bool](repeating: false, count: count)
        var queue: [Int] = []
        let seedRows = max(2, height / 40)
        for y in 0..<seedRows {
            for x in 0..<width where candidate[y * width + x] {
                sky[y * width + x] = true
                queue.append(y * width + x)
            }
        }
        guard queue.count >= width / 8 else { return sky.map { _ in false } }

        // The seeds' average color: grown pixels may drift from it gradually, but not far in hue.
        var mean: (a: Float, b: Float) = (0, 0)
        for i in queue { mean.a += lab[i * 3 + 1]; mean.b += lab[i * 3 + 2] }
        mean = (mean.a / Float(queue.count), mean.b / Float(queue.count))

        var head = 0
        while head < queue.count {
            let i = queue[head]
            head += 1
            let x = i % width, y = i / width
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                let j = ny * width + nx
                guard !sky[j], candidate[j], distance(i, j) < 4.5 else { continue }
                let hue = ((lab[j * 3 + 1] - mean.a) * (lab[j * 3 + 1] - mean.a) + (lab[j * 3 + 2] - mean.b) * (lab[j * 3 + 2] - mean.b)).squareRoot()
                guard hue < 45 else { continue }
                sky[j] = true
                queue.append(j)
            }
        }

        // Gaps the growing couldn't reach: sky seen through branches, or a cloud with a crisp edge. A smooth pixel
        // whose color matches the sky found in its rows, above the lowest sky in its column, is sky too.
        var rowColor = [(l: Float, a: Float, b: Float, n: Float)](repeating: (0, 0, 0, 0), count: height)
        var lowest = [Int](repeating: -1, count: width)
        for y in 0..<height {
            for x in 0..<width where sky[y * width + x] {
                let i = y * width + x
                rowColor[y].l += lab[i * 3]; rowColor[y].a += lab[i * 3 + 1]; rowColor[y].b += lab[i * 3 + 2]; rowColor[y].n += 1
                lowest[x] = y
            }
        }
        for y in 0..<height {
            // The sky's color over a few rows around this one.
            var sum: (l: Float, a: Float, b: Float, n: Float) = (0, 0, 0, 0)
            for r in max(0, y - 6)...min(height - 1, y + 6) {
                sum.l += rowColor[r].l; sum.a += rowColor[r].a; sum.b += rowColor[r].b; sum.n += rowColor[r].n
            }
            guard sum.n >= 4 else { continue }
            let color = (l: sum.l / sum.n, a: sum.a / sum.n, b: sum.b / sum.n)
            for x in 0..<width where !sky[y * width + x] && y <= lowest[x] && texture[y * width + x] < 6 {
                let i = y * width + x
                let dl = lab[i * 3] - color.l, da = lab[i * 3 + 1] - color.a, db = lab[i * 3 + 2] - color.b
                if (dl * dl * 0.25 + da * da + db * db).squareRoot() < 7 { sky[i] = true }
            }
        }
        fillSmallHoles(&sky, width: width, height: height, lab: lab)
        return sky
    }

    /// Fills the bits of not-sky the sky surrounds (clouds, stray specks) when they're small and bright; a tree or a
    /// tower against the sky reaches the frame's edge or is dark, so it stays.
    private static func fillSmallHoles(_ sky: inout [Bool], width: Int, height: Int, lab: [Float]) {
        let count = width * height
        var seen = [Bool](repeating: false, count: count)
        let limit = count / 20
        for start in 0..<count where !sky[start] && !seen[start] {
            var region = [start], head = 0, touchesEdge = false, brightness: Float = 0
            seen[start] = true
            while head < region.count {
                let i = region[head]
                head += 1
                brightness += lab[i * 3]
                let x = i % width, y = i / width
                if x == 0 || y == 0 || x == width - 1 || y == height - 1 { touchesEdge = true }
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    let j = ny * width + nx
                    guard !sky[j], !seen[j] else { continue }
                    seen[j] = true
                    region.append(j)
                }
            }
            if !touchesEdge, region.count <= limit, brightness / Float(region.count) > 55 {
                for i in region { sky[i] = true }
            }
        }
    }

    /// How busy the photo is around each pixel: the lightness gradient (Sobel), averaged over a few pixels.
    static func texture(_ lab: [Float], width: Int, height: Int) -> [Float] {
        var gradient = [Float](repeating: 0, count: width * height)
        func l(_ x: Int, _ y: Int) -> Float { lab[(min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))) * 3] }
        for y in 0..<height {
            for x in 0..<width {
                let gx = (l(x + 1, y - 1) + 2 * l(x + 1, y) + l(x + 1, y + 1)) - (l(x - 1, y - 1) + 2 * l(x - 1, y) + l(x - 1, y + 1))
                let gy = (l(x - 1, y + 1) + 2 * l(x, y + 1) + l(x + 1, y + 1)) - (l(x - 1, y - 1) + 2 * l(x, y - 1) + l(x + 1, y - 1))
                gradient[y * width + x] = (gx * gx + gy * gy).squareRoot() / 8
            }
        }
        return GuidedMatte.box(gradient, width: width, height: height, radius: 2)
    }

    /// The small mask enlarged to `image`'s size and pulled onto its edges.
    static func refined(_ mask: [Bool], width: Int, height: Int, onto image: CGImage) -> SubjectMatteStore.Matte? {
        let bytes = Data(mask.map { $0 ? 255 : 0 })
        guard let large = SubjectMatteStore.scaled(.init(width: width, height: height, bytes: bytes), width: image.width, height: image.height)
        else { return nil }
        return SubjectMatteStore.refined(large, guide: image)
    }

    /// A photo's pixels at a small size, rows from the top, with their CIELAB colors.
    struct Pixels {
        let width: Int
        let height: Int
        /// L, a, b for each pixel.
        let lab: [Float]

        init?(_ image: CGImage, longEdge: Int) {
            let scale = min(1, Double(longEdge) / Double(max(image.width, image.height)))
            width = max(1, Int((Double(image.width) * scale).rounded()))
            height = max(1, Int((Double(image.height) * scale).rounded()))
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let data = context.data else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
            // A table from 8-bit sRGB to linear, then CIELAB per pixel.
            let linear = (0..<256).map { ColorLUT.Transform.decodeSRGB(Double($0) / 255) }
            var lab = [Float](repeating: 0, count: width * height * 3)
            for i in 0..<(width * height) {
                let color = RangeMaskRenderer.lab(linear[Int(pixels[i * 4])], linear[Int(pixels[i * 4 + 1])], linear[Int(pixels[i * 4 + 2])])
                lab[i * 3] = Float(color.l)
                lab[i * 3 + 1] = Float(color.a)
                lab[i * 3 + 2] = Float(color.b)
            }
            self.lab = lab
        }

        /// For tests: pixels from CIELAB colors directly.
        init(width: Int, height: Int, lab: [Float]) {
            self.width = width
            self.height = height
            self.lab = lab
        }
    }
}
