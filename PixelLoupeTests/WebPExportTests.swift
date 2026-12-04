import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PixelLoupe

/// WebP exports (GH-209), read back through ImageIO.
@Suite("WebP export")
struct WebPExportTests {
    private static let width = 300, height = 200

    /// An 8-bit gradient, as the exporter renders it.
    private static func gradient(_ space: ExportSettings.ColorSpace, width: Int = width, height: Int = height) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space.cgColorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let samples = try #require(context.data).bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * context.bytesPerRow + x * 4
                samples[i] = UInt8(x * 255 / max(1, width - 1))
                samples[i + 1] = UInt8(y * 255 / max(1, height - 1))
                samples[i + 2] = UInt8((x + y) * 255 / max(1, width + height - 2))
                samples[i + 3] = 255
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
        settings.format = .webp
        return try PhotoExporter.encode(image, metadata: metadata(), settings: settings, name: "a.webp")
    }

    private static func source(_ data: Data) throws -> CGImageSource {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "org.webmproject.webp")
        return source
    }

    /// `image` drawn into an 8-bit sRGB context, so color spaces compare by what they look like.
    private static func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let count = image.width * image.height * 4
        return Array(UnsafeBufferPointer(start: try #require(context.data).bindMemory(to: UInt8.self, capacity: count), count: count))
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
        // Lossless keeps every sample; the comparison's own color conversion may round by one.
        #expect(difference < 255 * (lossless ? 0.002 : 0.015))
    }

    @Test func theProfileIsEmbedded() throws {
        var settings = ExportSettings()
        settings.colorSpace = .displayP3
        let source = try Self.source(try Self.encode(try Self.gradient(.displayP3), settings))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.colorSpace?.name == CGColorSpace.displayP3)
    }

    @Test func metadataIsWritten() throws {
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

    @Test func theExifHasTheRealSize() throws {
        let tiff = [UInt8](try #require(ExportExif.tiff(for: Self.metadata(), settings: ExportSettings(), width: 9504, height: 6336)))
        #expect([[0x4D, 0x4D], [0x49, 0x49]].contains(Array(tiff.prefix(2))), "TIFF data, as WebP's EXIF chunk holds it")
        let bigEndian = tiff[0] == 0x4D
        func bytes(_ value: Int) -> [UInt8] {
            let big = (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
            return bigEndian ? big : big.reversed()
        }
        let text = Data(tiff)
        #expect(text.range(of: Data(bytes(9504))) != nil && text.range(of: Data(bytes(6336))) != nil)
    }

    @Test func qualityChangesTheSize() throws {
        let image = try Self.gradient(.sRGB)
        var settings = ExportSettings()
        settings.quality = 10
        let low = try Self.encode(image, settings)
        settings.quality = 100
        #expect(try Self.encode(image, settings).count > low.count)
    }

    @Test func tooLargeForWebPIsReported() throws {
        let image = try Self.gradient(.sRGB, width: WebPImageEncoder.maximumDimension + 1, height: 1)
        #expect(throws: PhotoExporter.ExportError.self) { try Self.encode(image, ExportSettings()) }
        do {
            _ = try Self.encode(image, ExportSettings())
        } catch {
            #expect(error.localizedDescription.contains("larger than WebP allows"))
        }
    }

    @Test func settingsRoundTrip() throws {
        var settings = ExportSettings()
        settings.format = .webp
        settings.isLossless = true
        let decoded = try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        #expect(ExportSettings.Format.webp.fileExtension == "webp" && ExportSettings.Format.webp.title == "WebP")
    }
}
