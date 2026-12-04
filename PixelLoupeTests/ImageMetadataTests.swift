import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PixelLoupe

@Suite("Image metadata")
struct ImageMetadataTests {
    @Test func parsesExifDateWithOffset() throws {
        let date = try #require(ImageMetadata.parseExifDate("2026:10:12 09:30:15", offset: "-04:00"))
        #expect(date == ISO8601DateFormatter().date(from: "2026-10-12T13:30:15Z"))
    }

    @Test func parsesExifDateWithoutOffsetInLocalTime() throws {
        let date = try #require(ImageMetadata.parseExifDate("2026:01:02 03:04:05", offset: nil))
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect(components == DateComponents(year: 2026, month: 1, day: 2, hour: 3, minute: 4, second: 5))
    }

    @Test(arguments: ["", "2026:10:12", "garbage", "    :  :     :  :  "])
    func rejectsMalformedDates(string: String) {
        #expect(ImageMetadata.parseExifDate(string, offset: nil) == nil)
    }

    @Test func readsMetadataFromFile() throws {
        let directory = try TemporaryDirectory()
        let url = try Fixtures.writeJPEG(
            to: directory.url.appending(path: "photo.jpg"),
            offset: "+02:00",
            keywords: ["Beach", "Sunset", "beach"]
        )
        let metadata = try #require(ImageMetadata.read(from: url))
        #expect(metadata.cameraMake == "Canon")
        #expect(metadata.cameraModel == "EOS R5")
        #expect(metadata.lensModel == "RF24-70mm F2.8 L IS USM")
        #expect(metadata.pixelWidth == 64)
        #expect(metadata.pixelHeight == 48)
        #expect(metadata.captureDate == ISO8601DateFormatter().date(from: "2026-10-12T07:30:00Z"))
        #expect(metadata.keywords == ["Beach", "Sunset"], "keywords are de-duplicated case-insensitively")
    }

    @Test func readsTheLensFromExifAuxWhenExifHasNone() {
        // Nikon NEFs: ImageIO puts the maker notes' lens name under {ExifAux}.
        let aux: [CFString: Any] = [kCGImagePropertyExifAuxDictionary: [
            kCGImagePropertyExifAuxLensModel: "AF-S Nikkor 24-120mm f/4G ED VR",
        ] as [CFString: Any]]
        #expect(ImageMetadata(properties: aux).lensModel == "AF-S Nikkor 24-120mm f/4G ED VR")
        // The standard EXIF tag wins when both are there.
        var both = aux
        both[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifLensModel: "RF24-70mm F2.8 L IS USM"] as [CFString: Any]
        #expect(ImageMetadata(properties: both).lensModel == "RF24-70mm F2.8 L IS USM")
    }

    /// A 64×48 lossless WebP (ImageIO reads WebP but can't write it, so the bytes are inline).
    static let webP = Data(base64Encoded: "UklGRiQAAABXRUJQVlA4TBcAAAAvP8ALAAdQszJ3pv8BICH8Xy9G9D/1AwA=")!

    @Test func readsWebP() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "photo.webp")
        try Self.webP.write(to: url)
        let metadata = try #require(ImageMetadata.read(from: url))
        #expect(metadata.pixelWidth == 64 && metadata.pixelHeight == 48)

        let thumbnail = directory.url.appending(path: "thumbnail.jpg")
        try ThumbnailStore.generateThumbnail(from: url, to: thumbnail)
        #expect(ImageMetadata.read(from: thumbnail)?.pixelWidth == 64)
        #expect(DevelopSource.decodedImage(contentsOf: url)?.extent.size == CGSize(width: 64, height: 48), "Develop opens it")
    }

    @Test func nonImageReturnsNil() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "notes.jpg")
        try Data("not an image".utf8).write(to: url)
        #expect(ImageMetadata.read(from: url) == nil)
    }

    @Test(arguments: ["CR3", "cr2", "NEF", "ARW", "DNG", "RAF", "ORF", "RW2"])
    func rawFormatsAreSupported(ext: String) {
        let url = URL(filePath: "/tmp/photo.\(ext)")
        #expect(SupportedImageTypes.isSupported(url))
        #expect(SupportedImageTypes.isRaw(url))
    }

    @Test(arguments: ["jpg", "JPEG", "heic", "HEIF", "tif", "tiff", "png", "webp", "WEBP"])
    func standardFormatsAreSupported(ext: String) {
        let url = URL(filePath: "/tmp/photo.\(ext)")
        #expect(SupportedImageTypes.isSupported(url))
        #expect(!SupportedImageTypes.isRaw(url))
    }

    @Test(arguments: ["txt", "xmp", "pdf", ""])
    func otherFilesAreNotSupported(ext: String) {
        #expect(!SupportedImageTypes.isSupported(URL(filePath: "/tmp/file.\(ext)")))
    }
}
