import AppKit
import CoreData
import Testing
@testable import PixelLoupe

/// RAW-341: hiding or showing the sidebars keeps the selected photo in view.
@Suite("Grid position across sidebar toggles")
@MainActor
struct GridScrollPositionTests {
    private struct Grid {
        let directory: TemporaryDirectory
        let controller: CatalogWindowController
        let window: NSWindow
        let collectionView: NSCollectionView
        var clipView: NSClipView { collectionView.enclosingScrollView!.contentView }

        var visible: NSRect {
            var area = clipView.bounds
            area.origin.y += clipView.contentInsets.top
            area.size.height -= clipView.contentInsets.top + clipView.contentInsets.bottom
            return area
        }

        func frame(ofItem index: Int) throws -> NSRect {
            collectionView.layoutSubtreeIfNeeded()
            return try #require(collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame)
        }

        /// Scrolls so the item's top is `offset` below the top of the visible area.
        func scroll(item index: Int, to offset: CGFloat) throws {
            let y = try frame(ofItem: index).minY - offset - clipView.contentInsets.top
            clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: y))
            collectionView.enclosingScrollView?.reflectScrolledClipView(clipView)
        }
    }

    private func grid(of count: Int) throws -> Grid {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        for index in 0..<count {
            let photo = Photo(context: store.viewContext)
            photo.id = UUID()
            photo.fileName = "IMG_\(index).jpg"
            photo.filePath = directory.url.appending(path: photo.fileName).path(percentEncoded: false)
            photo.fileType = "JPG"
            photo.captureDate = Date(timeIntervalSince1970: Double(index))
            photo.importDate = Date()
            photo.editDate = Date()
        }
        try store.viewContext.save()
        let controller = CatalogWindowController(store: store)
        // Not the controller's own window, which macOS would shrink to fit CI's small screen: with less room, a
        // photo low in view can't stay both whole and at its height.
        let window = TestWindow(contentViewController: controller.rootViewController)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1500, height: 900))
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        let collectionView = try #require(window.contentView?.descendants
            .first { $0.accessibilityIdentifier() == "photoGrid" } as? NSCollectionView)
        return Grid(directory: directory, controller: controller, window: window, collectionView: collectionView)
    }

    private func toggleSidebars(in grid: Grid) async throws {
        #expect(grid.controller.perform(.toggleSidebars))
        grid.window.layoutIfNeeded()
        // The grid looks once more after the layout pass.
        try await Task.sleep(for: .milliseconds(50))
    }

    @Test(arguments: [CGFloat(0), 200, 380])
    func theSelectedPhotoStaysWhereItWas(offset: CGFloat) async throws {
        let key = "LibraryInspectorVisible"
        let saved = Defaults.store.object(forKey: key)
        defer { Defaults.store.set(saved, forKey: key) }
        Defaults.store.set(true, forKey: key)

        let grid = try grid(of: 400)
        defer { grid.window.close(); grid.controller.close(); _ = grid.directory }
        let index = 200
        grid.controller.state.selectedPhotoIDs = [grid.controller.state.photoOrder[index]]
        try grid.scroll(item: index, to: offset)
        let width = grid.clipView.bounds.width
        let start = try grid.frame(ofItem: index).minY - grid.visible.minY

        try await toggleSidebars(in: grid)
        #expect(grid.clipView.bounds.width > width, "the grid got wider")
        var frame = try grid.frame(ofItem: index)
        #expect(grid.visible.contains(frame), "still wholly in view with the sidebars hidden")

        try await toggleSidebars(in: grid)
        frame = try grid.frame(ofItem: index)
        #expect(grid.visible.contains(frame), "and with them shown again")
        #expect(abs((frame.minY - grid.visible.minY) - start) <= 1, "at the height it started at")
    }

    @Test func aGridScrolledAwayFromTheSelectionIsNotPulledBack() async throws {
        let key = "LibraryInspectorVisible"
        let saved = Defaults.store.object(forKey: key)
        defer { Defaults.store.set(saved, forKey: key) }
        Defaults.store.set(true, forKey: key)

        let grid = try grid(of: 400)
        defer { grid.window.close(); grid.controller.close(); _ = grid.directory }
        grid.controller.state.selectedPhotoIDs = [grid.controller.state.photoOrder[0]]
        try grid.scroll(item: 100, to: 0)
        let origin = grid.clipView.bounds.origin

        try await toggleSidebars(in: grid)
        #expect(grid.clipView.bounds.origin == origin)
    }
}
