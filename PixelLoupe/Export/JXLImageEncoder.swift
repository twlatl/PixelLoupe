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
        switch settings.colorSpace {
        case .sRGB: color = PixelLoupeJXLColorSRGB
        case .displayP3: color = PixelLoupeJXLColorDisplayP3
        case .adobeRGB, .proPhotoRGB:
            color = PixelLoupeJXLColorICC
            guard let profile = settings.colorSpace.cgColorSpace.copyICCData() as Data? else { throw EncodeError.unsupportedImage }
            icc = profile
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

    /// The Exif box: ImageIO makes the Exif from the metadata, in a one-pixel JPEG of the same color space,
    /// and it's moved over with the real size. The box starts with a 4-byte offset to the TIFF data, 0.
    static func exifBox(for metadata: CGImageMetadata, settings: ExportSettings, width: Int, height: Int) -> Data? {
        let data = NSMutableData()
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: settings.colorSpace.cgColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixel = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImageAndMetadata(destination, pixel, metadata, [
            kCGImagePropertyDPIWidth: settings.pixelsPerInch, kCGImagePropertyDPIHeight: settings.pixelsPerInch,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination), var tiff = exifTIFF(inJPEG: [UInt8](data as Data)) else { return nil }
        setPixelDimensions(width: width, height: height, in: &tiff)
        return Data([0, 0, 0, 0] + tiff)
    }

    /// The TIFF data of a JPEG's Exif segment.
    private static func exifTIFF(inJPEG bytes: [UInt8]) -> [UInt8]? {
        var offset = 2
        while offset + 4 <= bytes.count, bytes[offset] == 0xFF, bytes[offset + 1] != 0xDA {
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length >= 2, offset + 2 + length <= bytes.count else { return nil }
            if bytes[offset + 1] == 0xE1, length >= 8, Array(bytes[(offset + 4)..<(offset + 10)]) == Array("Exif\0\0".utf8) {
                return Array(bytes[(offset + 10)..<(offset + 2 + length)])
            }
            offset += 2 + length
        }
        return nil
    }

    /// Replaces the one-pixel image's PixelXDimension and PixelYDimension in the Exif directory.
    private static func setPixelDimensions(width: Int, height: Int, in tiff: inout [UInt8]) {
        guard tiff.count >= 8 else { return }
        let bigEndian = tiff[0] == 0x4D
        func read(_ offset: Int, _ count: Int) -> Int? {
            guard offset >= 0, offset + count <= tiff.count else { return nil }
            let bytes = tiff[offset..<(offset + count)]
            return (bigEndian ? Array(bytes) : bytes.reversed()).reduce(0) { $0 << 8 | Int($1) }
        }
        /// The offset of `tag`'s entry in the directory at `directory`.
        func entry(_ tag: Int, in directory: Int) -> Int? {
            guard let count = read(directory, 2) else { return nil }
            return (0..<count).map { directory + 2 + $0 * 12 }.first { read($0, 2) == tag }
        }
        guard let first = read(4, 4), let pointer = entry(0x8769, in: first), let exif = read(pointer + 8, 4) else { return }
        for (tag, value) in [(0xA002, width), (0xA003, height)] {
            // Written as a LONG (type 4), whatever it was: its value fits in the entry either way.
            guard let at = entry(tag, in: exif), at + 12 <= tiff.count else { continue }
            func write(_ value: Int, _ count: Int, at offset: Int) {
                for i in 0..<count {
                    tiff[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * (bigEndian ? count - 1 - i : i)))
                }
            }
            write(4, 2, at: at + 2)
            write(1, 4, at: at + 4)
            write(value, 4, at: at + 8)
        }
    }
}
