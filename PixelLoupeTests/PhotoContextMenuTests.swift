import AppKit
import CoreData
import Testing
@testable import PixelLoupe

@Suite("Photo context menu")
@MainActor
struct PhotoContextMenuTests {
    private func makeWindow() throws -> (CatalogWindowController, [NSManagedObjectID], TemporaryDirectory) {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        for index in 0..<3 {
            let photo = Photo(context: store.viewContext)
            photo.id = UUID()
            photo.fileName = "IMG_\(index).jpg"
            photo.filePath = directory.url.appending(path: photo.fileName).path
            photo.fileType = "JPG"
            photo.captureDate = Date(timeIntervalSince1970: Double(index) * 60)
            photo.importDate = Date()
            photo.editDate = Date()
        }
        try store.viewContext.save()
        let controller = CatalogWindowController(store: store)
        controller.showWindow(nil)
        controller.window?.layoutIfNeeded()
        return (controller, controller.state.photoOrder, directory)
    }

    private func photo(_ id: NSManagedObjectID, in controller: CatalogWindowController) throws -> Photo {
        try #require(controller.store.viewContext.existingObject(with: id) as? Photo)
    }

    @Test("The items follow Lightroom's order")
    func order() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0]]
        let titles = controller.rootViewController.main.library.grid.contextMenu(clickedPhoto: order[0]).items.map(\.title)
        let expected = [
            "Open in Loupe", "Open in Compare", "Open in Reference View", "Set as Reference Photo", "Lock to Second Window",
            "Show in Finder", "Go to Folder in Library", "Go to Collection", "Render to DNG", "Set Flag", "Set Rating",
            "Set Color Label", "Add to Quick Collection and Next", "Stacking", "Create Virtual Copy", "Clear History Steps", "Develop Settings",
            "Rotate Left (CCW)", "Rotate Right (CW)", "Metadata", "Export", "Email Photo…", "Remove Photo…", "View Options…",
        ]
        #expect(titles.filter(expected.contains) == expected)
    }

    @Test("The filmstrip's menu starts with the reference photo and ends with its View Options")
    func filmstripMenu() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        let filmstrip = controller.rootViewController.filmstrip
        filmstrip.view.layoutSubtreeIfNeeded()
        let menu = try #require(filmstrip.contextMenu(at: IndexPath(item: 1, section: 0)))
        #expect(menu.items.prefix(4).map { $0.isSeparatorItem ? "-" : $0.title }
            == ["Set as Reference Photo", "-", "Lock to Second Window", "-"])
        #expect(controller.state.selectedPhotoIDs == [order[1]])
        let options = try #require(menu.items.last?.submenu)
        #expect(options.items.filter { !$0.isSeparatorItem }.map(\.title) == [
            "Show Badges", "Ignore Clicks on Badges", "Show Ratings and Picks", "Show Stack Counts",
            "Show Image Info Tooltips", "Show Index Number", "Show Photos in Navigator on Mouse-Over",
        ])
    }

    @Test("The filmstrip's options turn off stars, badge clicks and the other marks")
    func filmstripCellOptions() {
        var options = FilmstripViewOptions()
        #expect(!options.cellOptions.showsBadges && options.cellOptions.showsRating && !options.cellOptions.clicksMarks)
        options.showsRatingsAndPicks = false
        options.ignoresBadgeClicks = true
        #expect(!options.cellOptions.showsRating && !options.cellOptions.showsFlags && !options.cellOptions.clicksBadges)
    }

    @Test("The filmstrip's tooltip gives the exposure and ISO, then the focal length and lens")
    func imageInfo() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        let photo = try photo(order[0], in: controller)
        #expect(PhotoGridItem.imageInfo(for: photo).isEmpty)
        photo.shutterSpeed = 3
        photo.aperture = 11
        photo.iso = 50
        photo.focalLength = 20
        photo.lensModel = "20.0 mm f/1.8"
        #expect(PhotoGridItem.imageInfo(for: photo) == "3 sec at ƒ / 11, ISO 50\n20 mm (20.0 mm f/1.8)")
    }

    @Test("⇧B makes a Quick Collection the target, adds the photo and moves to the next")
    func addToQuickCollectionAndNext() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0]]
        #expect(controller.perform(.addToTargetCollectionAndNext))
        #expect(controller.targetCollectionName == "Quick Collection")
        #expect(try photo(order[0], in: controller).collections.map(\.name) == ["Quick Collection"])
        #expect(controller.state.selectedPhotoIDs == [order[1]])
    }

    @Test("Set as Reference Photo in Library is what Reference View opens with")
    func setAsReferencePhoto() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[2]]
        controller.setAsReferencePhoto(nil)
        #expect(controller.state.mode == .library)
        controller.state.selectedPhotoIDs = [order[0]]
        #expect(controller.perform(.referenceView))
        #expect(controller.state.referenceView == ReferenceView(photoID: order[2]))
    }

    @Test("Copy and Paste Metadata carry the fields and keywords")
    func copyAndPasteMetadata() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        let source = try photo(order[0], in: controller)
        source.metadata = PhotoMetadata(values: [MetadataField.ID.headline.rawValue: "Harbour"])
        source.tags.insert(Tag.findOrCreate(named: "Ireland", in: controller.store.viewContext))
        controller.state.selectedPhotoIDs = [order[0]]
        controller.copyMetadata(nil)
        controller.state.selectedPhotoIDs = [order[1]]
        controller.pasteMetadata(nil)
        let pasted = try photo(order[1], in: controller)
        #expect(pasted.metadata[.headline] == "Harbour")
        #expect(pasted.tags.map(\.name) == ["Ireland"])
    }

    @Test("Clear History Steps removes only the steps older than the age chosen")
    func clearOldHistory() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        let photo = try photo(order[0], in: controller)
        DevelopHistory.record(PhotoAdjustments(), name: "Old", for: photo, date: Date(timeIntervalSinceNow: -40 * 86400))
        var adjustments = PhotoAdjustments()
        adjustments.light.exposure = 1
        DevelopHistory.record(adjustments, name: "New", for: photo)
        controller.state.selectedPhotoIDs = [order[0]]
        let item = NSMenuItem()
        item.tag = HistoryAge.month.rawValue
        controller.clearHistorySteps(item)
        #expect(DevelopHistory.steps(for: photo).map(\.name) == ["New"])
    }

    @Test("A rendered DNG reopens with the pixels it was rendered from")
    func renderedDNG() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "A-Render.dng")
        let pixels = [Float16](repeating: 0.18, count: 64 * 64 * 3)
        var metadata = DNGMetadata()
        metadata.privateData = RenderedDNG.privateData
        metadata.isRendered = true
        try LinearDNGWriter.write(LinearDNGImage(width: 64, height: 64, pixels: pixels), metadata: metadata, to: url)
        #expect(RenderedDNG.isRendered(url))
        let source = try #require(DevelopSource(url: url))
        let image = source.image(with: PhotoAdjustments(), scale: 1)
        var pixel = [Float](repeating: 0, count: 4)
        PhotoRenderer.context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 32, y: 32, width: 1, height: 1),
                                     format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020))
        #expect(abs(pixel[1] - 0.18) < 0.005)
    }
}
