import CoreData
import Foundation
import Testing
@testable import PixelLoupe

@Suite("XMP sidecars")
struct XMPSidecarTests {
    private func writeSidecar(to url: URL) throws {
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
          xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/"
          xmp:Rating="4" photoshop:City="Oakland" exif:GPSLatitude="37,48.0000N" exif:GPSLongitude="122,16.2000W">
          <dc:subject><rdf:Bag><rdf:li>Harbor</rdf:li><rdf:li>Dusk</rdf:li></rdf:Bag></dc:subject>
          <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Cranes</rdf:li></rdf:Alt></dc:title>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        try Data(xmp.utf8).write(to: url)
    }

    @Test func importReadsAndCopiesTheSidecar() async throws {
        let directory = try TemporaryDirectory()
        let source = try directory.subdirectory("Card")
        let storage = try directory.subdirectory("Storage")
        try Fixtures.writeJPEG(to: source.appending(path: "IMG_0001.jpg"), keywords: ["Beach"])
        try writeSidecar(to: source.appending(path: "IMG_0001.xmp"))

        let store = try CatalogStore.inMemory(info: Fixtures.managedInfo(storage: storage), packageURL: directory.url.appending(path: "Test.pixelloupe"))
        let summary = try await ImportService(store: store).importPhotos(from: [source])
        #expect(summary.imported == 1)

        let photo = try #require(try store.viewContext.fetch(Photo.fetchRequest()).first)
        #expect(photo.tagNames.sorted() == ["Dusk", "Harbor"])
        #expect(photo.rating == 4)
        #expect(photo.titleText == "Cranes")
        #expect(photo.metadata[.city] == "Oakland")
        #expect(abs((photo.location?.latitude ?? 0) - 37.8) < 0.00001)
        #expect(abs((photo.location?.longitude ?? 0) + 122.27) < 0.00001)
        let copied = URL(filePath: photo.filePath).deletingPathExtension().appendingPathExtension("xmp")
        #expect(FileManager.default.fileExists(atPath: copied.path(percentEncoded: false)))
    }

    @Test func theSharedNameBelongsToTheRaw() throws {
        let directory = try TemporaryDirectory()
        let jpeg = directory.url.appending(path: "IMG_1.jpg")
        try writeSidecar(to: directory.url.appending(path: "IMG_1.xmp"))
        #expect(XMPSidecar.url(for: jpeg)?.lastPathComponent == "IMG_1.xmp")
        #expect(XMPSidecar.url(for: jpeg, sharesNameWithRaw: true) == nil)
        try writeSidecar(to: directory.url.appending(path: "IMG_1.jpg.xmp"))
        #expect(XMPSidecar.url(for: jpeg)?.lastPathComponent == "IMG_1.jpg.xmp")
    }

    @Test func gpsCoordinates() {
        #expect(XMPSidecar.coordinate("37,48.0000N") == 37.8)
        #expect(abs((XMPSidecar.coordinate("122,16,12W") ?? 0) + 122.27) < 0.00001)
        #expect(XMPSidecar.coordinate("37.8") == nil)
    }
}
