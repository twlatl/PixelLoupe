import CoreData
import CoreImage
import Foundation
import Testing
@testable import PixelLoupe

/// Doubles a tile by repeating each pixel: what the model does, without the model.
private struct Repeating: TileUpscaling {
    var tileSide = 32

    func upscale(_ input: UnsafeMutableBufferPointer<Float>, into output: UnsafeMutableBufferPointer<Float>) -> Bool {
        let out = tileSide * 2
        for c in 0..<3 {
            for y in 0..<out {
                for x in 0..<out { output[c * out * out + y * out + x] = input[c * tileSide * tileSide + (y / 2) * tileSide + x / 2] }
            }
        }
        return true
    }
}

@Suite("Super Resolution")
struct SuperResolutionTests {
    @Test func limitsAndKinds() {
        let raw = URL(filePath: "/tmp/a.cr2")
        #expect(SuperResolution.problem(url: raw, width: 6000, height: 4000, isResult: false) == nil)
        #expect(SuperResolution.problem(url: raw, width: 7008, height: 4672, isResult: false, size: .quadruple) == .tooLarge("a.cr2"), "131 MP")
        #expect(SuperResolution.problem(url: raw, width: 7008, height: 4672, isResult: false) == nil, "65 MP at 2×")
        #expect(SuperResolution.problem(url: raw, width: 9504, height: 6336, isResult: false) == nil, "120 MP at 2×")
        #expect(SuperResolution.problem(url: raw, width: 24_000, height: 100, isResult: false) == .tooLarge("a.cr2"), "long edge")
        #expect(SuperResolution.Size.double.dimensions(width: 5760, height: 3840).width == 8146)
        #expect(SuperResolution.Size.quadruple.dimensions(width: 5760, height: 3840).width == 11_520)
        #expect(SuperResolution.problem(url: raw, width: 100, height: 100, isResult: true) == .alreadyEnhanced("a.cr2"))
        #expect(SuperResolution.fileExtension(for: raw) == "dng")
        #expect(SuperResolution.fileExtension(for: URL(filePath: "/tmp/a.JPG")) == "jpg")
        #expect(SuperResolution.fileExtension(for: URL(filePath: "/tmp/a.tiff")) == "tif")
        #expect(SuperResolution.fileExtension(for: URL(filePath: "/tmp/a.heic")) == nil)
    }

    @Test func tilesJoinWithoutSeams() throws {
        let width = 90, height = 50
        let pixels = (0..<(width * height * 3)).map { Float16($0 % (width * 3)) / Float16(width * 3) }
        let big = try #require(SuperResolver.run(pixels: pixels, width: width, height: height, peak: 1, upscaler: Repeating()))
        #expect(big.count == pixels.count * 4)
        // Averaged back down, the result is the input.
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] { sum += Float(big[((2 * y + dy) * width * 2 + 2 * x + dx) * 3]) }
                #expect(abs(sum / 4 - Float(pixels[(y * width + x) * 3])) < 0.02)
            }
        }
    }

    @Test func highlightsAreStoredAsAFractionOfThePeak() throws {
        let pixels = [Float16](repeating: 2, count: 40 * 40 * 3)
        let big = try #require(SuperResolver.run(pixels: pixels, width: 40, height: 40, peak: 4, upscaler: Repeating()))
        #expect(abs(Float(big[0]) - 0.5) < 0.01)
    }

    @Test func scalingDownKeepsTheColors() throws {
        let pixels = (0..<(40 * 20 * 3)).map { Float16($0 % 3) / 4 }
        let small = try #require(SuperResolution.scaled(pixels, width: 40, height: 20, to: (width: 28, height: 14)))
        #expect(small.count == 28 * 14 * 3)
        for c in 0..<3 { #expect(abs(Float(small[(7 * 28 + 14) * 3 + c]) - Float(c) / 4) < 0.01) }
    }

    @Test func cancelling() {
        let pixels = [Float16](repeating: 0, count: 40 * 40 * 3)
        #expect(SuperResolver.run(pixels: pixels, width: 40, height: 40, peak: 1, upscaler: Repeating(), isCancelled: { true }) == nil)
    }

    @Test func theDNGRecordsTheOriginalsRendering() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "a-Enhanced-SR.dng")
        let info = SuperResolutionInfo(shadowBias: 3, localToneMapAmount: 0).scaled(peak: 2)
        #expect(info.shadowBias == 1.5)
        var metadata = DNGMetadata()
        metadata.privateData = try info.dngPrivateData()
        try LinearDNGWriter.write(LinearDNGImage(width: 4, height: 4, pixels: [Float16](repeating: 0.5, count: 48), headroom: 1),
                                  metadata: metadata, to: url)
        #expect(SuperResolutionInfo.read(from: url) == info)
    }

    @Test func theDNGCanBeCompressed() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "c.dng")
        let image = LinearDNGImage(width: 300, height: 260, pixels: [Float16](repeating: 0.25, count: 300 * 260 * 3), headroom: 0)
        try LinearDNGWriter.write(image, metadata: DNGMetadata(), to: url, jpegXL: SuperResolution.compression)
        let file = try #require(TIFFFile(contentsOf: url))
        #expect(file.integers(try #require(file.ifd0[259])) == [52546], "JPEG XL")
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        #expect(try #require(size) < 100_000)
    }

    @Test func theNewPhotoDropsWhatsInItsPixels() {
        var edited = PhotoAdjustments()
        edited.light.exposure = 1
        edited.whiteBalance.temperature = 4500
        edited.lens.enableProfileCorrections = true
        let raw = SuperResolution.resultAdjustments(edited, isRaw: true, builtInLensApplied: true)
        #expect(raw.light.exposure == 1)
        #expect(raw.whiteBalance == PhotoAdjustments().whiteBalance)
        #expect(!raw.lens.enableProfileCorrections)
        #expect(SuperResolution.resultAdjustments(edited, isRaw: false, builtInLensApplied: false) == edited)
    }
}

@Suite("Super Resolution in the catalog")
struct SuperResolutionCatalogTests {
    @Test func theResultIsStackedOnItsOriginal() async throws {
        let directory = try TemporaryDirectory()
        let folder = try directory.subdirectory("Source")
        try Fixtures.writeJPEG(to: folder.appending(path: "a.jpg"), width: 60, height: 40)
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "T.pixelloupe"))
        _ = try await ImportService(store: store).importPhotos(from: [folder])
        let source = try #require(try store.viewContext.fetch(Photo.fetchRequest()).first)
        source.rating = 4
        let editing = PhotoEditing(store: store)

        let job = try #require(editing.enhanceJobs([source.objectID]).first)
        #expect(job.problem == nil)
        let destination = try #require(editing.enhanceDestination(for: job.url))
        #expect(destination.lastPathComponent == "a-Enhanced-SR.jpg")
        let output = try await SuperResolution.run(source: job.url, adjustments: job.adjustments, destination: destination, upscaler: Repeating())
        #expect(output.width == 85 && output.height == 57, "2× the pixels")

        let id = try #require(editing.addEnhancedPhoto(output, at: destination, source: job.id))
        let photo = try #require(try store.viewContext.existingObject(with: id) as? Photo)
        #expect(photo.enhancedSourceID == source.id)
        #expect(photo.rating == 4)
        #expect(photo.stack?.orderedPhotos == [photo, source])
        #expect(editing.enhanceJobs([id]).first?.problem == .alreadyEnhanced("a-Enhanced-SR.jpg"))
        #expect(editing.enhanceDestination(for: job.url)?.lastPathComponent == "a-Enhanced-SR-2.jpg")
    }
}
