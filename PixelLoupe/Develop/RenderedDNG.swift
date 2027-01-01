import CoreImage
import Foundation
import ImageIO

/// Render to DNG (RAW-355): a photo's edits baked into a Linear DNG.
///
/// The pixels are the finished picture, so the RAW engine must add nothing of its own: no tone curve, shadow lift,
/// sharpening or noise reduction. `DNGPrivateData` marks the file so PixelLoupe opens it that way, and the file also
/// carries a straight tone curve and no black rendering for other apps.
nonisolated enum RenderedDNG {
    /// What `DNGPrivateData` starts with.
    static let creator = "PixelLoupeRender"
    static var privateData: [UInt8] { Array(creator.utf8) + [0] }

    enum Failure: LocalizedError {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): String(localized: "“\(name)” couldn’t be read.")
            }
        }
    }

    static func isRendered(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "dng", let file = TIFFFile(contentsOf: url), let entry = file.ifd0[50740],
              let bytes = file.bytes(entry) else { return false }
        return bytes.starts(with: privateData)
    }

    /// Sets `raw`, opened on a rendered DNG, up to show its pixels as they are.
    static func apply(to raw: CIRAWFilter) {
        raw.boostAmount = 0
        raw.shadowBias = 0
        raw.localToneMapAmount = 0
        raw.isGamutMappingEnabled = false
        if raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
        if raw.isDetailSupported { raw.detailAmount = 0 }
        if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0 }
        if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 0 }
    }

    /// The rendered DNG at `url` scaled to fit `maxPixels`, for thumbnails (ImageIO would add its own tone curve).
    static func preview(of url: URL, maxPixels: Int) -> CGImage? {
        guard let raw = CIRAWFilter(imageURL: url) else { return nil }
        apply(to: raw)
        let longEdge = max(raw.nativeSize.width, raw.nativeSize.height)
        if longEdge > 0 { raw.scaleFactor = Float(min(1, CGFloat(maxPixels) / longEdge)) }
        guard let image = raw.outputImage else { return nil }
        return PhotoRenderer.screenImage(image, from: image.extent, isHDR: false)
    }

    /// Renders `source` with `adjustments` at full size and writes it to `url`. Returns the size in pixels.
    /// Blocks the calling thread, which needs a large stack (a ``RenderQueue``'s).
    static func write(source: URL, adjustments: PhotoAdjustments, metadata: DNGMetadata, to url: URL) throws -> (width: Int, height: Int) {
        guard let develop = DevelopSource(url: source) else { throw Failure.unreadable(source.lastPathComponent) }
        let image = develop.image(with: adjustments, scale: 1, dynamicRange: adjustments.hdr.isEnabled ? .high : .standard)
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, height > 0, let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) else {
            throw Failure.unreadable(source.lastPathComponent)
        }
        // A strip at a time, so a large photo isn't held a second time with its alpha.
        let stripHeight = 1024
        var pixels = [Float16](repeating: 0, count: width * height * 3)
        var strip = [Float16](repeating: 0, count: width * stripHeight * 4)
        let peak: Float16 = adjustments.hdr.isEnabled ? .greatestFiniteMagnitude : 1
        for top in stride(from: 0, to: height, by: stripHeight) {
            let rows = min(stripHeight, height - top)
            strip.withUnsafeMutableBytes { buffer in
                PhotoRenderer.context.render(
                    image, toBitmap: buffer.baseAddress!, rowBytes: width * 8,
                    bounds: CGRect(x: extent.minX, y: extent.maxY - CGFloat(top + rows), width: extent.width, height: CGFloat(rows)),
                    format: .RGBAh, colorSpace: colorSpace)
            }
            for pixel in 0..<(width * rows) {
                let from = pixel * 4, to = (top * width + pixel) * 3
                for channel in 0..<3 {
                    let value = strip[from + channel]
                    pixels[to + channel] = value > 0 ? min(value, peak) : 0
                }
            }
        }
        var metadata = metadata
        metadata.privateData = privateData
        metadata.isRendered = true
        try LinearDNGWriter.write(LinearDNGImage(width: width, height: height, pixels: pixels), metadata: metadata, to: url)
        return (width, height)
    }
}
