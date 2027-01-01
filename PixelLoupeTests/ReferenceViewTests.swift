import AppKit
import CoreData
import Testing
@testable import PixelLoupe

@Suite("Reference View")
@MainActor
struct ReferenceViewTests {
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

    private func find<View: NSView>(_ type: View.Type, in view: NSView?) -> View? {
        guard let view else { return nil }
        if let found = view as? View { return found }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }

    @Test("Photo ▸ Open in Reference View has a separator on each side, and View ▸ Reference View is ⇧R")
    func mainMenu() throws {
        let main = MainMenu.make()
        let photo = try #require(main.items.first { $0.submenu?.title == "Photo" }?.submenu)
        let index = try #require(photo.items.firstIndex { $0.title == "Open in Reference View" })
        #expect(photo.items[index - 2].title == "Set Color Label")
        #expect(photo.items[index - 1].isSeparatorItem && photo.items[index + 1].isSeparatorItem)
        let view = try #require(main.items.first { $0.submenu?.title == "View" }?.submenu)
        let toggle = try #require(view.items.first { $0.title == "Reference View" })
        #expect(toggle.keyEquivalent == "r" && toggle.keyEquivalentModifierMask == .shift)
    }

    @Test("The grid's context menu has Open in Reference View under Open in Compare")
    func contextMenu() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0]]
        let menu = controller.rootViewController.main.library.grid.contextMenu(clickedPhoto: order[0])
        #expect(menu.items.prefix(6).map(\.title) == ["Open in Loupe", "Open in Compare", "", "Open in Reference View", "Set as Reference Photo", ""])
        #expect(controller.validateUserInterfaceItem(try #require(menu.item(withTitle: "Open in Reference View"))))
    }

    @Test("The right-clicked photo is the Reference, and another selected photo the Active one")
    func openFromContextMenu() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0], order[1]]
        let menu = controller.rootViewController.main.library.grid.contextMenu(clickedPhoto: order[1])
        controller.openInReferenceView(menu.item(withTitle: "Open in Reference View"))
        #expect(controller.state.mode == .develop)
        #expect(controller.state.referenceView == ReferenceView(photoID: order[1]))
        #expect(controller.state.selectedPhotoIDs == [order[0]])
    }

    @Test("With one photo selected it is both Reference and Active")
    func openOnePhoto() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[2]]
        controller.openInReferenceView(nil)
        #expect(controller.state.referenceView == ReferenceView(photoID: order[2]))
        #expect(controller.state.selectedPhotoIDs == [order[2]])
    }

    @Test("⇧R opens Reference View empty, with the Active photo on the right, and closes it again")
    func toggle() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0]]
        #expect(controller.perform(.referenceView))
        #expect(controller.state.mode == .develop)
        #expect(controller.state.referenceView == ReferenceView(photoID: nil))
        controller.window?.layoutIfNeeded()
        let content = controller.window?.contentView
        let pane = try #require(find(ReferencePaneView.self, in: content))
        let matte = try #require(find(DevelopMatteView.self, in: content))
        let canvas = try #require(matte.subviews.first { $0.accessibilityIdentifier() == "developImageView" })
        #expect(!pane.isHidden)
        #expect(pane.frame.maxX < canvas.frame.minX, "side by side")

        #expect(controller.perform(.referenceView))
        controller.window?.layoutIfNeeded()
        #expect(controller.state.referenceView == nil)
        #expect(pane.isHidden)
        #expect(canvas.frame.minX == 12, "the canvas has the whole width back")
    }

    @Test("Dropping on the left sets the Reference and keeps the Active photo; on the right it changes the Active one")
    func drop() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0]]
        _ = controller.perform(.referenceView)
        controller.window?.layoutIfNeeded()
        let matte = try #require(find(DevelopMatteView.self, in: controller.window?.contentView))

        // Pressing on the filmstrip selects the photo dragged.
        controller.state.selectionBeforeDrag = [order[0]]
        controller.state.selectedPhotoIDs = [order[1]]
        matte.onDropPhoto(order[1], CGPoint(x: 20, y: 100))
        #expect(controller.state.referenceView?.photoID == order[1])
        #expect(controller.state.selectedPhotoIDs == [order[0]])

        matte.onDropPhoto(order[2], CGPoint(x: matte.bounds.maxX - 20, y: 100))
        #expect(controller.state.referenceView?.photoID == order[1])
        #expect(controller.state.selectedPhotoIDs == [order[2]])
    }

    @Test("Leaving Develop or choosing a Before/After view closes Reference View")
    func closes() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0]]
        controller.openInReferenceView(nil)
        controller.showLibrary(nil)
        #expect(controller.state.referenceView == nil)

        controller.openInReferenceView(nil)
        #expect(controller.perform(.beforeAfter(.leftRight)))
        #expect(controller.state.referenceView == nil)

        controller.openInReferenceView(nil)
        #expect(controller.state.beforeAfter == nil, "and opening it ends Before/After")
    }

    @Test("Removing the Reference photo from the catalog leaves the Reference side empty")
    func removed() throws {
        let (controller, order, directory) = try makeWindow()
        defer { controller.close(); _ = directory }
        controller.state.selectedPhotoIDs = [order[0], order[1]]
        controller.openInReferenceView(nil)
        let context = controller.store.viewContext
        context.delete(try context.existingObject(with: order[0]))
        context.processPendingChanges()
        #expect(controller.state.referenceView == ReferenceView(photoID: nil))
    }
}
