import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PixelLoupe

/// 16-bit RGB files without alpha (RAW-325): Core Image drew part of a large one twice when it scaled it down
/// without caching intermediates, as Library's loupe, Compare and export render.
struct SixteenBitImageTests {
    /// Writes a 16-bit RGB TIFF with no alpha: red ramps down the rows, green across the columns, and a blue
    /// checkerboard, so rows drawn from the wrong place show.
    static func writeTIFF(width: Int, height: Int, orientation: CGImagePropertyOrientation = .up) throws -> URL {
        var pixels = [UInt16](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                pixels[i] = UInt16(y * 65535 / (height - 1))
                pixels[i + 1] = UInt16(x * 65535 / (width - 1))
                pixels[i + 2] = (x / 97 + y / 97) % 2 == 0 ? 0 : 40000
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) } as CFData
        let provider = try #require(CGDataProvider(data: data))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: width * 6,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SixteenBitImageTests-\(UUID().uuidString).tif")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    static func pixels(of image: CIImage, context: CIContext) -> [UInt8] {
        let extent = image.extent.integral
        var pixels = [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)
        context.render(image, toBitmap: &pixels, rowBytes: Int(extent.width) * 4, bounds: extent, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return pixels
    }

    /// The size of the photo RAW-325 was reported on, the smallest found to show it.
    @Test func scaledDownRendersMatchWithoutCachedIntermediates() throws {
        let url = try Self.writeTIFF(width: 3440, height: 5206)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(DevelopSource(url: url))
        #expect(!source.isRaw)
        #expect(source.nativeSize == CGSize(width: 3440, height: 5206))

        let caching = CIContext(options: [.cacheIntermediates: true])
        for maxPixels in [800.0, 1570.0] {
            let image = source.image(with: PhotoAdjustments(), scale: source.scale(toFit: maxPixels))
            let expected = Self.pixels(of: image, context: caching)
            // Each render can go wrong differently, so a few of them.
            for _ in 0..<3 {
                let rendered = Self.pixels(of: image, context: PhotoRenderer.context)
                let error = zip(rendered, expected).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(expected.count)
                #expect(error < 1, "mean difference \(error) at \(maxPixels) px")
            }
        }
    }

    @Test func appliesTheFilesOrientation() throws {
        let url = try Self.writeTIFF(width: 300, height: 200, orientation: .right)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(DevelopSource(url: url))
        #expect(source.nativeSize == CGSize(width: 200, height: 300))
        #expect(source.image(with: PhotoAdjustments(), scale: 1).extent == CGRect(x: 0, y: 0, width: 200, height: 300))
    }

    @Test func keepsSixteenBitPrecision() throws {
        let url = try Self.writeTIFF(width: 64, height: 1024)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try #require(DevelopSource(url: url)).baseImage(with: PhotoAdjustments(), scale: 1)
        // 1024 rows of red ramp: more distinct levels than 8 bits can hold.
        var pixels = [Float](repeating: 0, count: 64 * 1024 * 4)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 64 * 16, bounds: image.extent, format: .RGBAf,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let reds = Set((0..<1024).map { pixels[$0 * 64 * 4] })
        #expect(reds.count > 512)
    }
}
