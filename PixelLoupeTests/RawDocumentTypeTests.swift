import Foundation
import Testing
import UniformTypeIdentifiers
@testable import PixelLoupe

/// RAW-320: PixelLoupe registers as an editor for camera RAW files, so the Finder offers it in Open With.
@Suite("RAW document types")
struct RawDocumentTypeTests {
    @Test func registersAsAnAlternateEditorForCameraRawImages() throws {
        let types = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        let raw = try #require(types.first { ($0["LSItemContentTypes"] as? [String])?.contains(UTType.rawImage.identifier) == true })
        #expect(raw["CFBundleTypeRole"] as? String == "Editor")
        // Offered in Open With without taking over as the default app.
        #expect(raw["LSHandlerRank"] as? String == "Alternate")
        // Every camera's RAW type conforms to public.camera-raw-image.
        for ext in ["nef", "cr3", "arw", "raf", "dng", "orf", "rw2"] {
            #expect(UTType(filenameExtension: ext)?.conforms(to: .rawImage) == true, "\(ext)")
        }
    }

    @Test func openedPhotosAreImportedButCatalogsAreNot() {
        let urls = [
            URL(filePath: "/Volumes/Card/DCIM/DSC_0001.NEF"),
            URL(filePath: "/Users/me/Pictures/IMG_0002.CR3"),
            URL(filePath: "/Users/me/Pictures/Notes.txt"),
            URL(filePath: "/Users/me/Pictures/Photos.pixelloupe", directoryHint: .isDirectory),
        ]
        #expect(AppDelegate.photosToImport(urls).map(\.lastPathComponent) == ["DSC_0001.NEF", "IMG_0002.CR3"])
    }
}
