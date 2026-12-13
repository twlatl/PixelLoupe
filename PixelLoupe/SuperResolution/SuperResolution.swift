import Accelerate
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Super Resolution (RAW-317): a photo upscaled 2× per side into a new file beside it. A RAW photo becomes a Linear DNG,
/// a JPEG or TIFF a 16-bit TIFF. No Develop edits are baked into it, bar those made where the pixels are decoded (white
/// balance, AI Denoise and the camera's built-in lens profile); the new photo takes the rest.
nonisolated enum SuperResolution {
    /// The most pixels, and the longest side, a result may have.
    static let largestPixelCount = 128_000_000
    static let longestSide = 32_500
    /// What the result's name adds to the original's: `IMG_0001-Enhanced-SR.dng`.
    static let suffix = "Enhanced-SR"
    /// How a result's DNG is compressed: JPEG XL at libjxl's gentlest lossy distance. A 2× result of a 21 MP photo is
    /// 19 MB (264 MB uncompressed, 88 MB lossless) and renders within 0.3 levels of 255 of the uncompressed file on
    /// average, 0.9 pushed three stops.
    static let compression = JXLTileEncoder.Settings(distance: 0.05)
    /// The quality a JPEG's result is saved at.
    static let jpegQuality = 0.95

    enum Problem: LocalizedError, Equatable {
        case unsupported(String)
        case tooLarge(String)
        case alreadyEnhanced(String)
        case offline(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let name): String(localized: "“\(name)” isn’t a RAW, JPEG or TIFF photo.")
            case .tooLarge(let name): String(localized: "“\(name)” is too large. Super Resolution makes photos of up to 128 megapixels, so the original can have up to 64 at 2× and 32 at 4×.")
            case .alreadyEnhanced(let name): String(localized: "“\(name)” already has Super Resolution.")
            case .offline(let name): String(localized: "The original of “\(name)” can’t be found.")
            }
        }
    }

    enum RunError: LocalizedError {
        case unreadable(String)
        case upscalingFailed

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): String(localized: "“\(name)” can’t be read.")
            case .upscalingFailed: String(localized: "The photo couldn’t be upscaled.")
            }
        }
    }

    /// How many times the original's pixels the result has.
    enum Size: Int, CaseIterable, Sendable {
        case double = 2
        case quadruple = 4

        /// The defaults key for the size last chosen.
        static let defaultsKey = "superResolutionSize"

        static var last: Size { Size(rawValue: Defaults.store.integer(forKey: defaultsKey)) ?? .double }

        /// The result's width and height for a `width` × `height` original.
        func dimensions(width: Int, height: Int) -> (width: Int, height: Int) {
            let side = Double(rawValue).squareRoot()
            return (Int((Double(width) * side).rounded()), Int((Double(height) * side).rounded()))
        }

        /// "2× (44 MP)".
        func title(width: Int, height: Int) -> String {
            let size = dimensions(width: width, height: height)
            let megapixels = (Double(size.width * size.height) / 1_000_000).formatted(.number.precision(.fractionLength(0)))
            return String(localized: "\(rawValue)× (\(megapixels) MP)")
        }

        /// Whether a `width` × `height` original can be made this size.
        func fits(width: Int, height: Int) -> Bool {
            let size = dimensions(width: width, height: height)
            return size.width * size.height <= largestPixelCount && max(size.width, size.height) <= longestSide
        }
    }

    /// The extension of the file made from `url`, or nil when it can't be enhanced.
    static func fileExtension(for url: URL) -> String? {
        if SupportedImageTypes.isVideo(url) { return nil }
        if SupportedImageTypes.isRaw(url) { return "dng" }
        return switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "jpg"
        case "tif", "tiff": "tif"
        default: nil
        }
    }

    /// Why a `width` × `height` photo at `url` can't be enhanced, or nil when it can.
    static func problem(url: URL, width: Int, height: Int, isResult: Bool, size: Size = .double) -> Problem? {
        let name = url.lastPathComponent
        if isResult { return .alreadyEnhanced(name) }
        if fileExtension(for: url) == nil { return .unsupported(name) }
        if !size.fits(width: width, height: height) { return .tooLarge(name) }
        return nil
    }

    /// What was written.
    struct Output: Sendable {
        var width: Int
        var height: Int
        var fileSize: Int64
        /// The original's Develop settings as the new photo takes them.
        var adjustments: PhotoAdjustments
    }

    /// Upscales the photo at `source` and writes it to `destination`. Slow and large: call it off the main thread.
    /// Cancelling stops it before anything is written.
    @concurrent
    static func run(
        source url: URL, adjustments: PhotoAdjustments, destination: URL, size: Size = .double,
        upscaler: any TileUpscaling = SuperResolutionModel.shared,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Output {
        let input = try decoded(url: url, adjustments: adjustments)
        try Task.checkCancellation()
        progress(0.1)
        guard var pixels = SuperResolver.run(
            pixels: input.pixels, width: input.width, height: input.height, peak: input.peak, upscaler: upscaler,
            progress: { progress(0.1 + $0 * 0.8) }, isCancelled: { Task.isCancelled }
        ) else {
            try Task.checkCancellation()
            throw RunError.upscalingFailed
        }
        var width = input.width * SuperResolver.factor, height = input.height * SuperResolver.factor
        // The model doubles each side; a smaller result is its output scaled back down.
        let wanted = size.dimensions(width: input.width, height: input.height)
        if wanted.width < width {
            guard let smaller = scaled(pixels, width: width, height: height, to: wanted) else { throw RunError.upscalingFailed }
            (pixels, width, height) = (smaller, wanted.width, wanted.height)
        }
        let headroom = LinearDNGWriter.headroom(peak: input.peak)
        let image = LinearDNGImage(width: width, height: height, pixels: pixels, headroom: headroom)
        if let info = input.info {
            var metadata = dngMetadata(for: url)
            metadata.baselineExposure = input.baselineExposure
            metadata.privateData = try info.scaled(peak: input.peak).dngPrivateData()
            try LinearDNGWriter.write(image, metadata: metadata, to: destination, jpegXL: compression)
        } else if destination.pathExtension == "jpg" {
            try writeJPEG(image, like: url, to: destination)
        } else {
            try FocusStackTIFFWriter.write(image, like: url, to: destination)
        }
        progress(1)
        let fileSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return Output(width: width, height: height, fileSize: fileSize,
                      adjustments: resultAdjustments(adjustments, isRaw: input.info != nil, builtInLensApplied: input.builtInLensApplied))
    }

    /// The new photo's settings: the original's, less what's in its pixels now.
    static func resultAdjustments(_ original: PhotoAdjustments, isRaw: Bool, builtInLensApplied: Bool) -> PhotoAdjustments {
        var adjustments = original
        guard isRaw else { return adjustments }
        adjustments.whiteBalance = PhotoAdjustments().whiteBalance
        adjustments.denoise = PhotoAdjustments().denoise
        // Profile corrections with the built-in profile in the pixels would correct the lens a second time.
        if builtInLensApplied { adjustments.lens.enableProfileCorrections = false }
        return adjustments
    }

    /// `image` (linear Rec. 2020, 0…1) as a JPEG in the color space of the one at `source`, with its metadata.
    private static func writeJPEG(_ image: LinearDNGImage, like source: URL, to url: URL) throws {
        func failure() -> CocoaError { CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path(percentEncoded: false)]) }
        let file = CGImageSourceCreateWithURL(source as CFURL, nil)
        var space = file.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.colorSpace
        if space?.model != .rgb { space = CGColorSpace(name: CGColorSpace.sRGB) }
        guard let space, let encoded = FocusStackTIFFWriter.encoded(image, format: .RGBX8, colorSpace: space) else { throw failure() }

        var properties = file.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth, kCGImagePropertyColorModel,
                    kCGImagePropertyProfileName] {
            properties[key] = nil
        }
        // The pixels are upright.
        properties[kCGImagePropertyOrientation] = 1
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        properties[kCGImagePropertyTIFFDictionary] = tiff
        properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw failure() }
        CGImageDestinationAddImage(destination, encoded, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw failure() }
        try (data as Data).write(to: url, options: .atomic)
    }

    private struct Input {
        var pixels: [Float16]
        var width: Int
        var height: Int
        /// What the pixels are divided by to fit 0…1.
        var peak: Float
        /// A RAW file's rendering settings; nil for a JPEG or TIFF.
        var info: SuperResolutionInfo?
        var baselineExposure = 0.0
        var builtInLensApplied = false
    }

    /// The photo's pixels in linear Rec. 2020, as the writers take them.
    private static func decoded(url: URL, adjustments: PhotoAdjustments) throws -> Input {
        let name = url.lastPathComponent
        let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        guard let source = DevelopSource(url: url) else { throw RunError.unreadable(name) }
        let image: CIImage, info: SuperResolutionInfo?, baselineExposure: Double
        if source.isRaw {
            guard let input = source.superResolutionInput(adjustments) else { throw RunError.unreadable(name) }
            (image, info, baselineExposure) = (input.image, input.info, input.baselineExposure)
        } else {
            (image, info, baselineExposure) = (source.baseImage(with: PhotoAdjustments(), scale: 1), nil, 0)
        }
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, height > 0 else { throw RunError.unreadable(name) }
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes {
            context.render(image, toBitmap: $0.baseAddress!, rowBytes: width * 8, bounds: extent, format: .RGBAh, colorSpace: space)
        }
        // Only a RAW file keeps highlights above white.
        let (pixels, peak) = rgb(rgba, width: width, height: height, clippedAt: info == nil ? 1 : Float(Float16.greatestFiniteMagnitude))
        return Input(pixels: pixels, width: width, height: height, peak: peak, info: info, baselineExposure: baselineExposure,
                     builtInLensApplied: source.isBuiltInLensProfileApplied(adjustments))
    }

    /// Interleaved RGB half floats scaled to `size`, a channel at a time with vImage (which has no size limit, unlike
    /// a texture).
    static func scaled(_ pixels: [Float16], width: Int, height: Int, to size: (width: Int, height: Int)) -> [Float16]? {
        var output = [Float16](repeating: 0, count: size.width * size.height * 3)
        var plane = [Float16](repeating: 0, count: width * height), small = [Float16](repeating: 0, count: size.width * size.height)
        for c in 0..<3 {
            for i in 0..<(width * height) { plane[i] = pixels[i * 3 + c] }
            let status = plane.withUnsafeMutableBytes { from in
                small.withUnsafeMutableBytes { to in
                    var source = vImage_Buffer(data: from.baseAddress, height: vImagePixelCount(height),
                                               width: vImagePixelCount(width), rowBytes: width * 2)
                    var destination = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(size.height),
                                                    width: vImagePixelCount(size.width), rowBytes: size.width * 2)
                    return vImageScale_Planar16F(&source, &destination, nil, vImage_Flags(kvImageHighQualityResampling))
                }
            }
            guard status == kvImageNoError else { return nil }
            // Lanczos can dip below black at hard edges.
            for i in 0..<(size.width * size.height) { output[i * 3 + c] = max(small[i], 0) }
        }
        return output
    }

    /// RGBA pixels as RGB, clipped to 0…`limit`, with the largest value (at least 1).
    private static func rgb(_ rgba: [Float16], width: Int, height: Int, clippedAt limit: Float) -> (pixels: [Float16], peak: Float) {
        var pixels = [Float16](repeating: 0, count: width * height * 3)
        var from = [Float](repeating: 0, count: width * 4), to = [Float](repeating: 0, count: width * 3)
        var low: Float = 0, high = limit, peak: Float = 1
        rgba.withUnsafeBufferPointer { input in
            pixels.withUnsafeMutableBufferPointer { output in
                from.withUnsafeMutableBufferPointer { from in
                    to.withUnsafeMutableBufferPointer { to in
                        for y in 0..<height {
                            SuperResolver.convert(input.baseAddress! + y * width * 4, to: from.baseAddress!, count: width * 4)
                            for c in 0..<3 {
                                vDSP_vclip(from.baseAddress! + c, 4, &low, &high, to.baseAddress! + c, 3, vDSP_Length(width))
                            }
                            var largest: Float = 0
                            vDSP_maxv(to.baseAddress!, 1, &largest, vDSP_Length(width * 3))
                            peak = max(peak, largest)
                            var source = vImage_Buffer(data: to.baseAddress!, height: 1, width: vImagePixelCount(width * 3), rowBytes: width * 12)
                            var destination = vImage_Buffer(data: output.baseAddress! + y * width * 3, height: 1,
                                                            width: vImagePixelCount(width * 3), rowBytes: width * 6)
                            vImageConvert_PlanarFtoPlanar16F(&source, &destination, vImage_Flags(kvImageNoFlags))
                        }
                    }
                }
            }
        }
        return (pixels, peak)
    }

    /// The original's camera and capture details, for the DNG's TIFF and EXIF tags.
    private static func dngMetadata(for url: URL) -> DNGMetadata {
        guard let read = ImageMetadata.read(from: url) else { return DNGMetadata() }
        return DNGMetadata(
            make: read.cameraMake, model: read.cameraModel, lensModel: read.lensModel, captureDate: read.captureDate,
            timeZone: nil, exposureTime: read.shutterSpeed, aperture: read.aperture, iso: read.iso, focalLength: read.focalLength
        )
    }
}
