import CoreGraphics
import Foundation
import ImageIO
import JXLEncoder
import UniformTypeIdentifiers

/// Writes JPEG XL files with the bundled libjxl (RAW-315): ImageIO reads JPEG XL but doesn't write it.
nonisolated enum JXLImageEncoder {
    enum EncodeError: Error, Equatable {
        case unsupportedImage
        case encoderFailed
    }

    /// Lossy JPEG XL's effort (1…10), and lossless's: a 61 MP photo takes about two seconds at 7 lossy, and half a
    /// second at 3 lossless, where more effort is many times slower.
    private static let lossyEffort: Int32 = 7
    private static let losslessEffort: Int32 = 3
    /// The least lossy distance Quality reaches. libjxl makes 100 lossless, which is the Lossless setting's job.
    private static let minimumDistance: Float = 0.1

    /// Quality (0…100) as libjxl's Butteraugli distance.
    static func distance(quality: Double) -> Float {
        max(minimumDistance, pixelloupe_jxl_distance(Float(quality.clamped(to: 0...100))))
    }

    /// `image` (16-bit RGBX, as ``PhotoExporter/render(_:settings:watermark:)`` makes it) as a JPEG XL file.
    static func encode(_ image: CGImage, metadata: CGImageMetadata, settings: ExportSettings) throws -> Data {
        let samples = try rgbSamples(of: image)
        let color: PixelLoupeJXLColor
        var icc = Data()
        if let hdr = ExportSettings.HDRColorSpace.allCases.first(where: { $0.cgColorSpace == image.colorSpace }) {
            color = switch hdr {
            case .sRGB: PixelLoupeJXLColorSRGBPQ
            case .p3: PixelLoupeJXLColorDisplayP3PQ
            case .rec2020: PixelLoupeJXLColorRec2020PQ
            }
        } else {
            switch settings.colorSpace {
            case .sRGB: color = PixelLoupeJXLColorSRGB
            case .displayP3: color = PixelLoupeJXLColorDisplayP3
            case .adobeRGB, .proPhotoRGB:
                color = PixelLoupeJXLColorICC
                guard let profile = settings.colorSpace.cgColorSpace.copyICCData() as Data? else { throw EncodeError.unsupportedImage }
                icc = profile
            }
        }
        let exif = [UInt8](exifBox(for: metadata, settings: settings, width: image.width, height: image.height) ?? Data())
        let xmp = [UInt8](CGImageMetadataCreateXMPData(metadata, nil) as Data? ?? Data())
        let profile = [UInt8](icc)

        var output: UnsafeMutablePointer<UInt8>?
        var size = 0
        let status = pixelloupe_jxl_encode_image(
            samples, UInt32(image.width), UInt32(image.height),
            settings.isLossless ? 0 : distance(quality: settings.quality),
            settings.isLossless ? losslessEffort : lossyEffort,
            color, profile, profile.count, exif, exif.count, xmp, xmp.count, &output, &size
        )
        guard status == PixelLoupeJXLSuccess, let output else { throw EncodeError.encoderFailed }
        defer { pixelloupe_jxl_free(output) }
        return Data(bytes: output, count: size)
    }

    /// The image's samples without the unused fourth channel.
    private static func rgbSamples(of image: CGImage) throws -> [UInt16] {
        guard image.bitsPerComponent == 16, image.bitsPerPixel == 64, image.byteOrderInfo == .order16Little,
              let data = image.dataProvider?.data as Data? else { throw EncodeError.unsupportedImage }
        let width = image.width, height = image.height, bytesPerRow = image.bytesPerRow
        guard data.count >= bytesPerRow * (height - 1) + width * 8 else { throw EncodeError.unsupportedImage }
        return [UInt16](unsafeUninitializedCapacity: width * height * 3) { output, count in
            data.withUnsafeBytes { bytes in
                var to = 0
                for y in 0..<height {
                    let row = UnsafeRawBufferPointer(rebasing: bytes[(y * bytesPerRow)..<(y * bytesPerRow + width * 8)])
                        .bindMemory(to: UInt16.self)
                    for x in 0..<width {
                        output[to] = row[x * 4]
                        output[to + 1] = row[x * 4 + 1]
                        output[to + 2] = row[x * 4 + 2]
                        to += 3
                    }
                }
            }
            count = width * height * 3
        }
    }

    // MARK: - Exif

    /// The Exif box: a 4-byte offset to the TIFF data, 0, then the TIFF data.
    static func exifBox(for metadata: CGImageMetadata, settings: ExportSettings, width: Int, height: Int) -> Data? {
        ExportExif.tiff(for: metadata, settings: settings, width: width, height: height).map { Data([0, 0, 0, 0]) + $0 }
    }
}
