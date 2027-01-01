import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders a photo with its Develop settings to a bitmap, off the main thread.
nonisolated enum PhotoRenderer {
    /// A rendered image handed back to the main actor. `CGImage` is immutable.
    struct Rendered: @unchecked Sendable {
        let image: CGImage
    }

    static let context = CIContext(options: [.cacheIntermediates: false])

    /// `image` for showing on screen: 8-bit Display P3, or floating point with its highlights above SDR white when it's a
    /// photo edited in HDR (the layer showing it has to allow them; see `CALayer.preferredDynamicRange`).
    static func screenImage(_ image: CIImage, from rect: CGRect, isHDR: Bool) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: isHDR ? CGColorSpace.extendedLinearDisplayP3 : CGColorSpace.displayP3) else { return nil }
        return LargeStack.run { context.createCGImage(image, from: rect, format: isHDR ? .RGBAh : .RGBA8, colorSpace: colorSpace) }
    }

    /// Renders the photo at `location` so its long edge is at most `maxPixels` (never upscaled).
    ///
    /// The render runs on `queue`, one at a time and off the cooperative pool (RAW-256). Returns nil
    /// without rendering when the calling task is cancelled before its turn comes.
    /// `dynamicRange`: high only for a layer that shows HDR.
    static func render(
        _ location: PhotoSourceLocation, adjustments: PhotoAdjustments, maxPixels: CGFloat, queue: RenderQueue = .fullSize,
        dynamicRange: PhotoDynamicRange = .standard
    ) async -> Rendered? {
        (try? await queue.run { renderNow(location, adjustments: adjustments, maxPixels: maxPixels, dynamicRange: dynamicRange) }) ?? nil
    }

    /// Renders on the calling thread, which it blocks until done.
    private static func renderNow(_ location: PhotoSourceLocation, adjustments: PhotoAdjustments, maxPixels: CGFloat,
                                  dynamicRange: PhotoDynamicRange) -> Rendered? {
        guard let source = DevelopSource.open(location) else { return nil }
        let image = source.image(with: adjustments, scale: source.scale(toFit: maxPixels, adjustments: adjustments), dynamicRange: dynamicRange)
        guard let cgImage = screenImage(image, from: image.extent, isHDR: dynamicRange == .high && adjustments.hdr.isEnabled)
        else { return nil }
        return Rendered(image: cgImage)
    }

    enum JPEGError: Error {
        case unreadable, unwritable
    }

    /// Writes the photo as it looks in PixelLoupe (edits applied) to a full-size sRGB JPEG at `url`,
    /// keeping the original's metadata (EXIF, IPTC, GPS) except its orientation, which is applied.
    @concurrent
    static func writeJPEG(of source: URL, adjustments: PhotoAdjustments, to url: URL, quality: CGFloat = 0.9) async throws {
        guard let develop = DevelopSource(url: source) else { throw JPEGError.unreadable }
        let image = develop.image(with: adjustments, scale: 1)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = LargeStack.run({ context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace) })
        else { throw JPEGError.unreadable }

        var properties: [CFString: Any] = [:]
        if let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary,
                        kCGImagePropertyGPSDictionary, kCGImagePropertyExifAuxDictionary] {
                if let value = original[key] { properties[key] = value }
            }
            // The pixels are already upright and sized as rendered.
            if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
            if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = cgImage.width
                exif[kCGImagePropertyExifPixelYDimension] = cgImage.height
                properties[kCGImagePropertyExifDictionary] = exif
            }
        }
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImageDestinationLossyCompressionQuality] = quality

        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw JPEGError.unwritable }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw JPEGError.unwritable }
    }
}
