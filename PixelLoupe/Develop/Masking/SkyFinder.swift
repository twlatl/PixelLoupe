import CoreGraphics
import Foundation
import Vision

/// Finds the sky in a photo for Sky masks (RAW-318). Vision has no sky segmentation, so this looks for it the way
/// a person would: smooth, fairly bright color that reaches the top of the frame, grown downward from there while
/// the color changes only gradually (a sky's gradient, not the edge of a roof or a tree), with the gaps it leaves
/// that look just like the sky around them (sky between branches, small clouds) filled in. The edge is then pulled
/// onto the photo's own edges with ``GuidedMatte``. It's found once per photo and kept by ``SubjectMatteStore``.
///
/// It looks at a small copy of the photo (`workingLongEdge`), so it takes a few tens of milliseconds.
nonisolated enum SkyFinder {
    /// Part of the cache key: change it when the way the sky is found changes, so old mattes aren't kept.
    static let version = 3
    static let workingLongEdge = 640
    /// Less sky than this share of the frame counts as none.
    static let minimumShare = 0.02

    /// The sky in `image` as a matte the image's size, `.noSubject` when there's none, or nil if it couldn't look.
    /// `subject` is what Vision found as the photo's subject (``SubjectMatteStore``): never sky, even where it looks
    /// like it (a blown-out white dome against white clouds).
    /// `model` is where ``SkyModel`` sees sky, when it's been downloaded: it decides whether there's sky at all, and
    /// where (with what's found here added, for gaps too small for it); the edge is found here either way.
    @Sendable static func find(in image: CGImage, subject: SubjectMatteStore.Matte?,
                               model: SubjectMatteStore.Matte? = nil) -> SubjectMatteStore.Matte? {
        if let model {
            // Hardly any sky to the model: none.
            let covered = model.bytes.reduce(0) { $0 + ($1 >= 128 ? 1 : 0) }
            guard Double(covered) >= Double(model.bytes.count) * minimumModelShare else { return .noSubject }
        } else if skyConfidence(image).map({ $0 < minimumConfidence }) == true {
            // A photo Vision doesn't see sky in has none: a pale wall or a canopy along the top isn't sky.
            return .noSubject
        }
        guard let small = Pixels(image, longEdge: workingLongEdge) else { return nil }
        let excluded = subject.flatMap { SubjectMatteStore.scaled($0, width: small.width, height: small.height) }?.bytes.map { $0 >= 128 }
        let modelSky = model.flatMap { SubjectMatteStore.scaled($0, width: small.width, height: small.height) }?.bytes.enumerated()
            .map { $0.element >= 128 && excluded?[$0.offset] != true }
        let found = skyMask(small, excluding: excluded)
        var mask = found
        if let modelSky { for i in mask.indices where modelSky[i] { mask[i] = true } }
        let covered = mask.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard Double(covered) >= Double(mask.count) * minimumShare else { return .noSubject }
        guard let full = Pixels(image, longEdge: max(image.width, image.height)) else {
            return refined(mask, width: small.width, height: small.height, onto: image)
        }
        let fullExcluded = subject.flatMap { SubjectMatteStore.scaled($0, width: full.width, height: full.height) }?.bytes.map { $0 >= 128 }
        // The sky's colors are learned from the sky found here, which is all one sky's color; the model's is coarse
        // (it takes in fronds, and can run on into hazy mountains).
        let foundCount = found.reduce(0) { $0 + ($1 ? 1 : 0) }
        return fullResolution(mask, small: small, full: full, excluding: fullExcluded, modelSky: modelSky,
                              colorsFrom: foundCount >= found.count / 100 ? found : nil)
    }

    /// Less of the frame than this that the model calls sky is none.
    static let minimumModelShare = 0.005

    /// The sky pixel by pixel at the image's own size: the small mask says where the sky is and what color it is in
    /// each row; near it, each pixel is sky as far as its color is the sky's. That finds the sky in gaps too small to
    /// see at the small size (between palm fronds) and leaves out what crosses it (wires, branches), with an edge
    /// that's soft only where a pixel is part sky.
    /// `modelSky` is where ``SkyModel`` sees sky at the small size (already in `mask`), when it's there.
    /// `colorsFrom` is the sky the sky's colors are learned from, when not all of `mask`.
    static func fullResolution(_ mask: [Bool], small: Pixels, full: Pixels, excluding excluded: [Bool]?,
                               modelSky: [Bool]? = nil, colorsFrom: [Bool]? = nil) -> SubjectMatteStore.Matte {
        let w = small.width, h = small.height, W = full.width, H = full.height
        // How busy the small image is over a pixel or two, and over a few, to tell the sky's own color from what crosses
        // it, and clouds (smooth) from white flags or walls.
        let gradient = gradient(small.lab, width: w, height: h)
        let fine = GuidedMatte.box(gradient, width: w, height: h, radius: 1)
        let broad = GuidedMatte.box(gradient, width: w, height: h, radius: max(2, w / 160))
        // The small sky's smooth core (sky all around), whose colors are the sky's own, not mixed with an edge or with
        // the fronds the model's coarse sky takes in.
        let source = colorsFrom ?? mask
        var core = [Bool](repeating: false, count: w * h)
        for y in 1..<max(1, h - 1) {
            for x in 1..<max(1, w - 1) where source[y * w + x] && fine[y * w + x] < 3.5 {
                core[y * w + x] = source[y * w + x - 1] && source[y * w + x + 1] && source[(y - 1) * w + x] && source[(y + 1) * w + x]
            }
        }
        // The sky's color and spread in each small row, over a few rows, carried down below the last.
        var sums = [(l: Double, a: Double, b: Double, ll: Double, aa: Double, bb: Double, n: Double)](repeating: (0, 0, 0, 0, 0, 0, 0), count: h)
        for y in 0..<h {
            for x in 0..<w where core[y * w + x] {
                let i = (y * w + x) * 3
                let l = Double(small.lab[i]), a = Double(small.lab[i + 1]), b = Double(small.lab[i + 2])
                sums[y].l += l; sums[y].a += a; sums[y].b += b
                sums[y].ll += l * l; sums[y].aa += a * a; sums[y].bb += b * b; sums[y].n += 1
            }
        }
        let reach = max(3, h / 30)
        var model = [(l: Float, a: Float, b: Float, tolerance: Float)?](repeating: nil, count: h)
        for y in 0..<h {
            var s: (l: Double, a: Double, b: Double, ll: Double, aa: Double, bb: Double, n: Double) = (0, 0, 0, 0, 0, 0, 0)
            for r in max(0, y - reach)...min(h - 1, y + reach) {
                s.l += sums[r].l; s.a += sums[r].a; s.b += sums[r].b; s.ll += sums[r].ll; s.aa += sums[r].aa; s.bb += sums[r].bb
                s.n += sums[r].n
            }
            guard s.n >= 8 else { continue }
            let l = s.l / s.n, a = s.a / s.n, b = s.b / s.n
            // How much the sky's own color varies in these rows (as the distance below measures it).
            let variance = max(0, s.ll / s.n - l * l) * 0.25 + max(0, s.aa / s.n - a * a) + max(0, s.bb / s.n - b * b)
            let tolerance = Float((2.5 * variance.squareRoot() + 5).clamped(to: 7...16))
            model[y] = (Float(l), Float(a), Float(b), tolerance)
        }
        for y in 1..<h where model[y] == nil { model[y] = model[y - 1] }
        // Near the sky: within a short reach of the small mask, or in the band just below it where the sky can still be
        // seen (as for the small mask: below the sky in each column or its neighbors, and a fifth of the frame further).
        var lowest = [Int](repeating: -1, count: w)
        for y in 0..<h { for x in 0..<w where mask[y * w + x] { lowest[x] = y } }
        let spread = max(1, w / 10), margin = h / 5
        var band = [Int](repeating: -1, count: w)
        for x in 0..<w {
            var deepest = -1
            for n in max(0, x - spread)...min(w - 1, x + spread) { deepest = max(deepest, lowest[n]) }
            band[x] = deepest < 0 ? -1 : deepest + margin
        }
        let radius = max(2, w / 40)
        var near = [Bool](repeating: false, count: w * h)
        var horizontal = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            var last = -10_000
            for x in 0..<w { if mask[y * w + x] { last = x }; if x - last <= radius { horizontal[y * w + x] = true } }
            last = 10_000
            for x in stride(from: w - 1, through: 0, by: -1) { if mask[y * w + x] { last = x }; if last - x <= radius { horizontal[y * w + x] = true } }
        }
        for x in 0..<w {
            var last = -10_000
            for y in 0..<h { if horizontal[y * w + x] { last = y }; if y - last <= radius { near[y * w + x] = true } }
            last = 10_000
            for y in stride(from: h - 1, through: 0, by: -1) { if horizontal[y * w + x] { last = y }; if last - y <= radius { near[y * w + x] = true } }
        }
        // Only the sky's own color counts in the band; near the sky, clear blue does too (not a pale blue shirt below).
        let close = near
        for x in 0..<w { for y in 0..<min(h, band[x] + 1) { near[y * w + x] = true } }

        var bytes = Data(count: W * H)
        bytes.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt8.self)
            for Y in 0..<H {
                let y = min(h - 1, Y * h / H)
                guard let color = model[y] else { continue }
                for X in 0..<W {
                    let x = min(w - 1, X * w / W), i = Y * W + X
                    guard near[y * w + x], excluded?[i] != true else { continue }
                    let l = full.lab[i * 3], a = full.lab[i * 3 + 1], b = full.lab[i * 3 + 2]
                    let dl = (l - color.l) * 0.5, da = a - color.a, db = b - color.b
                    let d = (dl * dl + da * da + db * db).squareRoot()
                    // Sky's color: in full; fading out to a little past the tolerance (part sky, part not).
                    var value = 1 - smoothstep(color.tolerance * 0.75, color.tolerance * 1.35, d)
                    // Clear blue, whatever the rows' color (a cloudy sky's rows are mostly cloud).
                    if close[y * w + x], l > 45, abs(a) < 14 { value = max(value, smoothstep(-10, -18, b)) }
                    // Clouds in the small sky: bright, nearly neutral and smooth.
                    // (Where the model sees sky, a crisp-edged cloud too.)
                    if mask[y * w + x], l > 68, (a * a + b * b).squareRoot() < 14, broad[y * w + x] < (modelSky?[y * w + x] == true ? 4 : 2) {
                        value = 1
                    }
                    if a < -12, b > 8 { value = 0 }   // Foliage.
                    out[i] = UInt8((value * 255).rounded())
                }
            }
        }
        return .init(width: W, height: H, bytes: bytes)
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = ((x - edge0) / (edge1 - edge0)).clamped(to: 0...1)
        return t * t * (3 - 2 * t)
    }

    /// How sure Vision's image classifier is that `image` shows sky (or clouds, or a sunrise or sunset), 0…1; nil if
    /// it couldn't look. Photos with sky score about 0.5 and up, those without about 0.
    static func skyConfidence(_ image: CGImage) -> Float? {
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil, let results = request.results else { return nil }
        let labels: Set<String> = ["sky", "blue_sky", "cloudy", "sunset_sunrise"]
        return results.filter { labels.contains($0.identifier) }.map(\.confidence).max() ?? 0
    }

    /// Below this, Vision doesn't see sky in the photo.
    static let minimumConfidence: Float = 0.1

    /// Which pixels of `pixels` are sky, in three steps:
    ///
    /// 1. **The open sky**: smooth, fairly bright color along the top of the frame, grown while the color changes
    ///    only gradually. This is what the sky looks like in this photo, row by row (lighter toward the horizon).
    /// 2. **Sky seen through things**: any smooth pixel close to that color, in the open sky's rows or a little below
    ///    them, wherever it is: between palm fronds, wires, strings of flags.
    /// 3. **Clouds**: bright, nearly neutral areas, smooth across a wider window (not a busy surface like a dome's
    ///    facets), joined to the sky.
    static func skyMask(_ pixels: Pixels, excluding excluded: [Bool]? = nil) -> [Bool] {
        let width = pixels.width, height = pixels.height, count = width * height
        let excluded = excluded?.count == count ? excluded! : [Bool](repeating: false, count: count)
        let lab = pixels.lab
        let gradient = Self.gradient(lab, width: width, height: height)
        let fine = GuidedMatte.box(gradient, width: width, height: height, radius: 1)
        let broad = GuidedMatte.box(gradient, width: width, height: height, radius: max(2, width / 160))
        func distance(_ i: Int, _ j: Int) -> Float {
            let dl = lab[i * 3] - lab[j * 3], da = lab[i * 3 + 1] - lab[j * 3 + 1], db = lab[i * 3 + 2] - lab[j * 3 + 2]
            return (dl * dl + da * da + db * db).squareRoot()
        }
        func isFoliage(_ i: Int) -> Bool { lab[i * 3 + 1] < -12 && lab[i * 3 + 2] > 8 }

        // 1. The open sky, grown from the smooth candidates along the top.
        var sky = [Bool](repeating: false, count: count)
        let candidate = (0..<count).map { lab[$0 * 3] > 22 && fine[$0] < 3.5 && !isFoliage($0) && !excluded[$0] }
        var queue: [Int] = []
        for y in 0..<max(2, height / 40) {
            for x in 0..<width where candidate[y * width + x] {
                sky[y * width + x] = true
                queue.append(y * width + x)
            }
        }
        guard queue.count >= width / 8 else { return sky.map { _ in false } }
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
                let da = lab[j * 3 + 1] - mean.a, db = lab[j * 3 + 2] - mean.b
                guard (da * da + db * db).squareRoot() < 45 else { continue }
                sky[j] = true
                queue.append(j)
            }
        }

        // The open sky's color in each row, smoothed over a few rows; below its last row, its last.
        var sums = [(l: Float, a: Float, b: Float, n: Float)](repeating: (0, 0, 0, 0), count: height)
        var lowest = [Int](repeating: -1, count: width)
        for y in 0..<height {
            for x in 0..<width where sky[y * width + x] {
                let i = y * width + x
                sums[y].l += lab[i * 3]; sums[y].a += lab[i * 3 + 1]; sums[y].b += lab[i * 3 + 2]; sums[y].n += 1
                lowest[x] = y
            }
        }
        let reach = max(3, height / 40)
        var rowColor = [(l: Float, a: Float, b: Float)?](repeating: nil, count: height)
        for y in 0..<height {
            var sum: (l: Float, a: Float, b: Float, n: Float) = (0, 0, 0, 0)
            for r in max(0, y - reach)...min(height - 1, y + reach) {
                sum.l += sums[r].l; sum.a += sums[r].a; sum.b += sums[r].b; sum.n += sums[r].n
            }
            if sum.n >= 4 { rowColor[y] = (sum.l / sum.n, sum.a / sum.n, sum.b / sum.n) }
        }
        for y in 1..<height where rowColor[y] == nil { rowColor[y] = rowColor[y - 1] }

        // How far down the sky can be seen: below the open sky in each column (and its neighbors, so sky between
        // fronds beside it counts), and a little further.
        let spread = max(1, width / 10), margin = height / 5
        var lowestNear = [Int](repeating: -1, count: width)
        for x in 0..<width {
            for n in max(0, x - spread)...min(width - 1, x + spread) { lowestNear[x] = max(lowestNear[x], lowest[n]) }
        }

        // 2. Sky seen through things, and 3. clouds, wherever they join the sky (or each other's sky).
        var reachable = [Bool](repeating: false, count: count)
        var isCloud = [Bool](repeating: false, count: count)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                guard !sky[i], !excluded[i], lowestNear[x] >= 0, y <= lowestNear[x] + margin, let color = rowColor[y] else { continue }
                let l = lab[i * 3], a = lab[i * 3 + 1], b = lab[i * 3 + 2]
                let dl = (l - color.l) * 0.4, da = a - color.a, db = b - color.b
                // The open sky's color in this row, or (lower down, where a clear sky pales toward the horizon) any
                // clear blue.
                let matchesRow = (dl * dl + da * da + db * db).squareRoot() < 11
                let clearBlue = l > 45 && b < -15 && abs(a) < 14
                if fine[i] < 6, !isFoliage(i), matchesRow || clearBlue {
                    reachable[i] = true
                } else if l > 68, (a * a + b * b).squareRoot() < 14, b < 6, broad[i] < 1.2 {
                    reachable[i] = true
                    isCloud[i] = true
                }
            }
        }
        // Sky-colored patches count where they're big enough to be sky and not a speck of something blue; clouds only
        // where they touch the sky (a white wall below it doesn't).
        var seen = [Bool](repeating: false, count: count)
        let minimumPatch = max(4, count / 20_000)
        for start in 0..<count where reachable[start] && !seen[start] {
            var region = [start], head = 0, touchesSky = false, clouds = 0
            seen[start] = true
            while head < region.count {
                let i = region[head]
                head += 1
                if isCloud[i] { clouds += 1 }
                let x = i % width, y = i / width
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    let j = ny * width + nx
                    if sky[j] { touchesSky = true }
                    guard reachable[j], !seen[j] else { continue }
                    seen[j] = true
                    region.append(j)
                }
            }
            let isAllCloud = clouds == region.count
            if touchesSky || (!isAllCloud && region.count >= minimumPatch) {
                for i in region where touchesSky || !isCloud[i] { sky[i] = true }
            }
        }
        fillSmallHoles(&sky, width: width, height: height, lab: lab)
        for i in 0..<count where excluded[i] { sky[i] = false }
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

    /// How sharply the lightness changes at each pixel (Sobel), in L per pixel.
    static func gradient(_ lab: [Float], width: Int, height: Int) -> [Float] {
        var gradient = [Float](repeating: 0, count: width * height)
        func l(_ x: Int, _ y: Int) -> Float { lab[(min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))) * 3] }
        for y in 0..<height {
            for x in 0..<width {
                let gx = (l(x + 1, y - 1) + 2 * l(x + 1, y) + l(x + 1, y + 1)) - (l(x - 1, y - 1) + 2 * l(x - 1, y) + l(x - 1, y + 1))
                let gy = (l(x - 1, y + 1) + 2 * l(x, y + 1) + l(x + 1, y + 1)) - (l(x - 1, y - 1) + 2 * l(x, y - 1) + l(x + 1, y - 1))
                gradient[y * width + x] = (gx * gx + gy * gy).squareRoot() / 8
            }
        }
        return gradient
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
