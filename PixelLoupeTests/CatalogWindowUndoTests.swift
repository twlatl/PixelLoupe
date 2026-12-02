import AppKit
import Foundation
import Testing
@testable import PixelLoupe

@MainActor
@Suite("⌘Z in the catalog window (RAW-194)", .serialized)
struct CatalogWindowUndoTests {
    @Test("The window undoes with the catalog's undo manager, from the start")
    func windowUsesTheCatalogsUndoManager() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }
        let window = try #require(controller.window)
        #expect(window.undoManager === store.viewContext.undoManager)
        #expect(window.firstResponder?.undoManager === store.viewContext.undoManager)
    }

    @Test("⌘Z (Undo up the responder chain) undoes an edit made in the window")
    func commandZUndoesAnEdit() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        let photo = Photo(context: store.viewContext)
        photo.id = UUID()
        photo.fileName = "IMG.jpg"
        photo.filePath = directory.url.appending(path: photo.fileName).path(percentEncoded: false)
        photo.fileType = "JPG"
        photo.pixelWidth = 600
        photo.pixelHeight = 400
        photo.captureDate = Date()
        photo.importDate = Date()
        photo.editDate = Date()
        try store.viewContext.save()
        let undo = try #require(store.viewContext.undoManager)
        undo.removeAllActions()
        // One user action as one undo group, as AppKit closes a group at the end of each event.
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true }

        let controller = CatalogWindowController(store: store)
        controller.showWindow(nil)
        defer { controller.close() }
        let window = try #require(controller.window)
        controller.state.selectedPhotoIDs = [photo.objectID]

        undo.beginUndoGrouping()
        #expect(controller.perform(.rating(3)))
        undo.endUndoGrouping()
        #expect(photo.rating == 3)

        #expect(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)
        #expect(photo.rating == 0, "undone")
    }

    @Test("Saving after ⌘Z doesn't register undo when a background save conflicts, so Redo still works (RAW-330)")
    func undoSavesWithoutRegisteringUndoOnAConflict() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        let photo = Photo(context: store.viewContext)
        photo.id = UUID()
        photo.fileName = "IMG.jpg"
        photo.filePath = directory.url.appending(path: photo.fileName).path(percentEncoded: false)
        photo.fileType = "JPG"
        photo.pixelWidth = 600
        photo.pixelHeight = 400
        photo.captureDate = Date()
        photo.importDate = Date()
        photo.editDate = Date()
        try store.viewContext.save()
        let undo = try #require(store.viewContext.undoManager)
        undo.removeAllActions()
        // No group is open between actions, as in `CatalogWindowMaskUndoTests`: registering undo then throws.
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true }

        let controller = CatalogWindowController(store: store)
        controller.showWindow(nil)
        defer { controller.close() }
        let window = try #require(controller.window)
        controller.state.selectedPhotoIDs = [photo.objectID]

        undo.beginUndoGrouping()
        #expect(controller.perform(.rating(3)))
        undo.endUndoGrouping()
        store.save()

        // A background context changes the same photo, as thumbnail and preview work does. The view context merges
        // that on a later turn of the run loop, so the save after ⌘Z meets an optimistic-locking conflict.
        let id = photo.objectID
        let background = store.newBackgroundContext()
        try background.performAndWait {
            let other = try #require(background.existingObject(with: id) as? Photo)
            other.flag = 1
            try background.save()
        }

        #expect(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)
        #expect(photo.rating == 0, "undone")
        #expect(!store.viewContext.hasChanges, "and saved")
        #expect(photo.flag == 1, "keeping the background change")
        #expect(undo.canRedo, "Redo isn't cleared by the save")

        #expect(window.firstResponder?.tryToPerform(Selector(("redo:")), with: nil) == true)
        #expect(photo.rating == 3, "redone")
    }
}
