import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The small copy of a photo a provider is shown (RAW-340), made from its catalog thumbnail, so the
/// original is never read or sent and no camera or location metadata goes with it.
nonisolated enum AIThumbnail {
    /// A JPEG of the image at `url` no longer than `maxPixelSize`, or `nil` if it can't be read.
    static func jpeg(of url: URL, maxPixelSize: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
