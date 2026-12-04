import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The Exif of exports written by libjxl and libwebp, which take it as bytes.
nonisolated enum ExportExif {
    /// Exif as TIFF data, for the encoders ImageIO doesn't have: ImageIO makes the Exif from the metadata, in a
    /// one-pixel JPEG of the same color space, and it's moved over with the real size.
    static func tiff(for metadata: CGImageMetadata, settings: ExportSettings, width: Int, height: Int) -> Data? {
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
        return Data(tiff)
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
