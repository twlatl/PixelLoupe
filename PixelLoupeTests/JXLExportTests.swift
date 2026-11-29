import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PixelLoupe

/// JPEG XL exports (RAW-315), read back through ImageIO.
@Suite("JPEG XL export")
struct JXLExportTests {
    private static let width = 300, height = 200

    /// A 16-bit gradient, as the exporter renders it.
    private static func gradient(_ space: ExportSettings.ColorSpace) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: space.cgColorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        ))
        let samples = try #require(context.data).bindMemory(to: UInt16.self, capacity: context.bytesPerRow / 2 * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * context.bytesPerRow / 2 + x * 4
                samples[i] = UInt16(x * 65535 / (width - 1))
                samples[i + 1] = UInt16(y * 65535 / (height - 1))
                samples[i + 2] = UInt16((x + y) * 65535 / (width + height - 2))
                samples[i + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private static func metadata() -> CGMutableImageMetadata {
        let metadata = CGImageMetadataCreateMutable()
        CGImageMetadataSetValueWithPath(metadata, nil, "tiff:Make" as CFString, "Canon" as CFString)
        CGImageMetadataSetValueWithPath(metadata, nil, "tiff:Model" as CFString, "EOS R5" as CFString)
        CGImageMetadataSetValueWithPath(metadata, nil, "dc:title" as CFString, "Morning Light" as CFString)
        return metadata
    }

    private static func encode(_ image: CGImage, _ settings: ExportSettings) throws -> Data {
        var settings = settings
        settings.format = .jxl
        return try PhotoExporter.encode(image, metadata: metadata(), settings: settings, name: "a.jxl")
    }

    private static func source(_ data: Data) throws -> CGImageSource {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.jpeg-xl")
        return source
    }

    /// `image` drawn into a 16-bit sRGB context, so color spaces compare by what they look like.
    private static func pixels(_ image: CGImage) throws -> [UInt16] {
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height * 4
        return Array(UnsafeBufferPointer(start: try #require(context.data).bindMemory(to: UInt16.self, capacity: count), count: count))
    }

    @Test(arguments: ExportSettings.ColorSpace.allCases, [false, true])
    func colorsComeBack(space: ExportSettings.ColorSpace, lossless: Bool) throws {
        let image = try Self.gradient(space)
        var settings = ExportSettings()
        settings.colorSpace = space
        settings.quality = 95
        settings.isLossless = lossless
        let source = try Self.source(try Self.encode(image, settings))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == Self.width && decoded.height == Self.height)
        let expected = try Self.pixels(image), actual = try Self.pixels(decoded)
        let difference = zip(expected, actual).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(expected.count)
        #expect(difference < 65535 * (lossless ? 0.002 : 0.01))
    }

    @Test func metadataAndSizeAreWritten() throws {
        var settings = ExportSettings()
        settings.resolution = 72
        let source = try Self.source(try Self.encode(try Self.gradient(.sRGB), settings))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == Self.width)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == Self.height)
        #expect((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "EOS R5")
        let metadata = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
        #expect(FileMetadata.xmpString(metadata, "dc:title") == "Morning Light")
    }

    @Test func theExifNamesTheColorSpace() throws {
        for space in ExportSettings.ColorSpace.allCases {
            var settings = ExportSettings()
            settings.colorSpace = space
            let source = try Self.source(try Self.encode(try Self.gradient(space), settings))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            // 1 is sRGB; ImageIO leaves it out for the others.
            #expect((exif?[kCGImagePropertyExifColorSpace] as? Int == 1) == (space == .sRGB))
        }
    }

    @Test func theExifBoxHasTheRealSize() throws {
        let box = [UInt8](try #require(JXLImageEncoder.exifBox(for: Self.metadata(), settings: ExportSettings(), width: 9504, height: 6336)))
        #expect(Array(box.prefix(4)) == [0, 0, 0, 0], "the offset to the TIFF data")
        #expect([[0x4D, 0x4D], [0x49, 0x49]].contains(Array(box[4..<6])))
        let bigEndian = box[4] == 0x4D
        func bytes(_ value: Int) -> [UInt8] {
            let big = (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
            return bigEndian ? big : big.reversed()
        }
        let text = Data(box)
        #expect(text.range(of: Data(bytes(9504))) != nil && text.range(of: Data(bytes(6336))) != nil)
    }

    @Test func qualityChangesTheSizeAndStaysLossy() throws {
        #expect(JXLImageEncoder.distance(quality: 100) == 0.1)
        #expect(JXLImageEncoder.distance(quality: 90) < JXLImageEncoder.distance(quality: 50))
        let image = try Self.gradient(.sRGB)
        var settings = ExportSettings()
        settings.quality = 10
        let low = try Self.encode(image, settings)
        settings.quality = 100
        #expect(try Self.encode(image, settings).count > low.count)
    }

    @Test func settingsRoundTripAndUnknownFormatsFallBack() throws {
        var settings = ExportSettings()
        settings.format = .jxl
        settings.isLossless = true
        let decoded = try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        let newer = try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"format": "future", "quality": 42}"#.utf8))
        #expect(newer.format == .jpeg && newer.quality == 42)
    }
}
