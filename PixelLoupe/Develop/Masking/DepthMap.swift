import CoreImage
import Foundation
import ImageIO
import Synchronization
import Vision

/// The depth maps Depth Range masks select from (RAW-318), as gray mattes over the frame: black nearest, white
/// farthest. They're found once per photo and kept by ``SubjectMatteStore``.
///
/// - The **device depth** is the depth (or disparity) map a camera saved in the file, as iPhone Portrait photos have.
/// - Without one, the depth is **estimated** from the photo. Vision has no depth estimation, so it's built from
///   what's known about most photos: the sky is farthest; the ground recedes from the bottom of the frame up to the
///   horizon (where the sky meets the land); what stands on it (each subject Vision finds) is as far as the ground
///   at its foot; and the land beyond the horizon is far. The map is then pulled onto the photo's own edges. It
///   separates a subject from what's behind it and near ground from far, which is what a depth range is mostly
///   for; it can't tell the depth of things Vision doesn't see as subjects, as a depth model would.
nonisolated enum DepthMap {
    /// Part of the cache key: change it when the way depth is estimated (or read) changes.
    static let version = 1
    static let workingLongEdge = 384

    // MARK: - Estimated

    /// The depth estimated for `image` given its sky (nil or `.noSubject` when there's none), the image's size.
    @Sendable static func estimate(in image: CGImage, sky: SubjectMatteStore.Matte?) -> SubjectMatteStore.Matte? {
        let scale = min(1, Double(workingLongEdge) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        let skyMask: [Float] = sky.flatMap { SubjectMatteStore.scaled($0, width: width, height: height) }
            .map { $0.bytes.map { Float($0) / 255 } } ?? [Float](repeating: 0, count: width * height)
        let subjects = subjectInstances(in: image).compactMap { SubjectMatteStore.scaled($0, width: width, height: height) }
            .map { $0.bytes.map { $0 >= 128 } }
        let depth = estimate(width: width, height: height, sky: skyMask, subjects: subjects)
        let bytes = Data(depth.map { UInt8(min(255, max(0, $0 * 255 + 0.5))) })
        guard let large = SubjectMatteStore.scaled(.init(width: width, height: height, bytes: bytes), width: image.width, height: image.height)
        else { return nil }
        return SubjectMatteStore.refined(large, guide: image)
    }

    /// How far the ground is at the horizon, and the land past it, on the 0…1 scale (the sky is 1).
    static let horizonDepth: Float = 0.85
    static let beyondHorizonDepth: Float = 0.92

    /// The estimate at `width` × `height` (rows from the top): `sky` is 0…1 per pixel, `subjects` each subject's pixels.
    static func estimate(width: Int, height: Int, sky: [Float], subjects: [[Bool]]) -> [Float] {
        // The horizon: where the sky ends, in most of the columns that have any (a third of the way down without sky).
        var ends: [Int] = []
        for x in 0..<width {
            var end = -1
            for y in 0..<height where sky[y * width + x] >= 0.5 { end = y }
            if end >= 0 { ends.append(end) }
        }
        ends.sort()
        let horizon = ends.count >= width / 10 ? ends[ends.count * 3 / 4] : height / 3
        // The ground, nearest at the bottom of the frame and as far as the horizon at it.
        func ground(_ y: Int) -> Float {
            guard y > horizon else { return beyondHorizonDepth }
            let t = Float(height - 1 - y) / Float(max(1, height - 1 - horizon))
            return horizonDepth * min(1, max(0, t))
        }
        var depth = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let level = ground(y)
            for x in 0..<width { depth[y * width + x] = level }
        }
        // The sky is farthest.
        for i in 0..<(width * height) { depth[i] = depth[i] + (1 - depth[i]) * min(1, max(0, sky[i])) }
        // Each subject stands where its foot is (the lowest of its pixels, give or take a few stray ones), in front of
        // the sky where they overlap.
        for subject in subjects {
            var rows: [Int] = []
            for y in 0..<height { for x in 0..<width where subject[y * width + x] { rows.append(y) } }
            guard !rows.isEmpty else { continue }
            let foot = rows[min(rows.count - 1, rows.count * 49 / 50)]
            let level = min(ground(foot), horizonDepth)
            for i in 0..<(width * height) where subject[i] { depth[i] = level }
        }
        return depth
    }

    /// Each foreground subject Vision finds in `image`, as its own matte.
    static func subjectInstances(in image: CGImage) -> [SubjectMatteStore.Matte] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let observation = request.results?.first else { return [] }
        return observation.allInstances.compactMap { instance in
            (try? observation.generateScaledMaskForImage(forInstances: [instance], from: handler)).flatMap(SubjectMatteStore.matte(from:))
        }
    }

    // MARK: - Device depth

    /// Whether `url`'s file has a depth or disparity map of its own (Use Device Depth).
    static func hasDeviceDepth(_ url: URL) -> Bool {
        if let known = cache.withLock({ $0[url] }) { return known }
        var found = false
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            found = [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth].contains {
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil
            }
        }
        cache.withLock { $0[url] = found }
        return found
    }

    private static let cache = Mutex<[URL: Bool]>([:])

    /// The file's own depth map placed on the frame `size` (the detection image's), with `geometry`'s Rotate/Flip and
    /// Transform: black nearest, white farthest, spread over the depths in the photo. Nil when the file has none.
    /// (Lens Corrections' distortion isn't applied to it; it moves edges by a pixel or two at this size.)
    static func deviceDepth(url: URL, geometry: PhotoAdjustments, size: CGSize) -> SubjectMatteStore.Matte? {
        let read: (CIImage, Bool)? = if let disparity = CIImage(contentsOf: url, options: [.auxiliaryDisparity: true, .applyOrientationProperty: true]) {
            (disparity, true)
        } else if let depth = CIImage(contentsOf: url, options: [.auxiliaryDepth: true, .applyOrientationProperty: true]) {
            (depth, false)
        } else {
            nil
        }
        guard let (map, isDisparity) = read, size.width >= 1, size.height >= 1 else { return nil }
        // The map is small; enlarge it to the frame before Rotate/Flip, which swaps the sides.
        let unoriented = geometry.orientation.swapsDimensions ? CGSize(width: size.height, height: size.width) : size
        let extent = map.extent
        var image = map
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: unoriented.width / extent.width, y: unoriented.height / extent.height))
        image = TransformRenderer.apply(geometry.transform, to: DevelopSource.orient(image, geometry.orientation))
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        var values = [Float](repeating: 0, count: width * height * 4)
        PhotoRenderer.context.render(image, toBitmap: &values, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                     format: .RGBAf, colorSpace: nil)
        // Rows from the top, as mattes are; disparity is nearer when larger, depth when smaller.
        var depth = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let value = values[((height - 1 - y) * width + x) * 4]
                depth[y * width + x] = isDisparity ? (value > 1e-6 ? 1 / value : .infinity) : value
            }
        }
        let finite = depth.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return nil }
        // The nearest and farthest hundredth left out, so a stray value doesn't squeeze the rest together.
        let near = finite[finite.count / 100], far = finite[finite.count * 99 / 100]
        let span = max(far - near, 1e-6)
        let bytes = Data(depth.map { value -> UInt8 in
            let level = value.isFinite ? (value - near) / span : 1
            return UInt8(min(255, max(0, level * 255 + 0.5)))
        })
        return .init(width: width, height: height, bytes: bytes)
    }
}
