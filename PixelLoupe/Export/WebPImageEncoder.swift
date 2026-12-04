import CoreGraphics
import Foundation
import ImageIO
import WebPEncoder

/// Writes WebP files with the bundled libwebp (GH-209): ImageIO reads WebP but doesn't write it.
nonisolated enum WebPImageEncoder {
    enum EncodeError: Error, Equatable {
        case unsupportedImage
        /// Wider or taller than WebP's 16,383 pixels.
        case tooLarge
        case encoderFailed
    }

    /// The largest width or height a WebP image can have.
    static let maximumDimension = Int(PIXELLOUPE_WEBP_MAX_DIMENSION)

    /// `image` (8-bit RGBX, as ``PhotoExporter/render(_:settings:watermark:)`` makes it) as a WebP file. WebP is
    /// 8-bit only. The color space's ICC profile is always embedded: WebP has no other way to name one, and viewers
    /// take an untagged file as sRGB.
    static func encode(_ image: CGImage, metadata: CGImageMetadata, settings: ExportSettings) throws -> Data {
        guard image.width <= maximumDimension, image.height <= maximumDimension else { throw EncodeError.tooLarge }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              [.noneSkipLast, .premultipliedLast, .last].contains(image.alphaInfo),
              [.orderDefault, .order32Big].contains(image.byteOrderInfo),
              let pixels = image.dataProvider?.data as Data?,
              pixels.count >= image.bytesPerRow * (image.height - 1) + image.width * 4,
              let icc = settings.colorSpace.cgColorSpace.copyICCData() as Data?
        else { throw EncodeError.unsupportedImage }
        let exif = [UInt8](ExportExif.tiff(for: metadata, settings: settings, width: image.width, height: image.height) ?? Data())
        let xmp = [UInt8](CGImageMetadataCreateXMPData(metadata, nil) as Data? ?? Data())
        let profile = [UInt8](icc)

        var output: UnsafeMutablePointer<UInt8>?
        var size = 0
        let status = pixels.withUnsafeBytes { bytes in
            pixelloupe_webp_encode_image(
                bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(image.width), UInt32(image.height), image.bytesPerRow,
                Float(settings.quality.clamped(to: 0...100)), settings.isLossless ? 1 : 0,
                profile, profile.count, exif, exif.count, xmp, xmp.count, &output, &size
            )
        }
        switch status {
        case PixelLoupeWebPSuccess:
            guard let output else { throw EncodeError.encoderFailed }
            defer { pixelloupe_webp_free(output) }
            return Data(bytes: output, count: size)
        case PixelLoupeWebPTooLarge: throw EncodeError.tooLarge
        case PixelLoupeWebPInvalidArgument: throw EncodeError.unsupportedImage
        default: throw EncodeError.encoderFailed
        }
    }
}
