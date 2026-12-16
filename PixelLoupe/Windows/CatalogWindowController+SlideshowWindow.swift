import AppKit
import CoreData

/// RAW-339: Window ▸ Slideshow (⌃⌥⌘S), a window that makes a video slideshow of the current photos or of a
/// collection. Several can be open.
extension CatalogWindowController {
    @objc func showSlideshow(_ sender: Any?) {
        let controller = SlideshowWindowController(library: slideshowLibrary, thumbnails: store.thumbnails)
        controller.onClose = { [weak self, weak controller] in
            self?.slideshowWindowControllers.removeAll { $0 === controller }
        }
        slideshowWindowControllers.append(controller)
        controller.showWindow(nil)
    }

    var slideshowLibrary: SlideshowLibrary {
        SlideshowLibrary(
            sources: { [weak self] in self?.slideshowSources ?? [] },
            photos: { [weak self] in self?.slideshowPhotos($0) ?? ([], 0, "") },
            selection: { [weak self] in
                guard let self else { return [] }
                return ContactSheetPhoto.photos(state.selectedPhotoIDs, in: store)
            }
        )
    }

    /// Current Selection, then every collection and smart collection under its sets, by name.
    var slideshowSources: [SlideshowSource] {
        let request = PhotoCollection.fetchRequest()
        let all = (try? store.viewContext.fetch(request)) ?? []
        var result = [SlideshowSource(id: .selection, title: String(localized: "Current Selection"))]
        func add(_ collections: [PhotoCollection], depth: Int) {
            for collection in collections.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                result.append(SlideshowSource(id: .collection(collection.id), title: collection.name, depth: depth,
                                              isHeading: collection.kind == .set))
                add(Array(collection.children), depth: depth + 1)
            }
        }
        add(all.filter { $0.parent == nil }, depth: 0)
        return result
    }

    func slideshowPhotos(_ source: SlideshowSourceID) -> (photos: [ContactSheetPhoto], videos: Int, name: String) {
        let ids: [NSManagedObjectID]
        let name: String
        switch source {
        case .selection:
            ids = contactSheetPhotoIDs ?? []
            name = contactSheetSourceName
        case .collection(let id):
            guard let collection = PhotoCollection.with(id: id, in: store.viewContext) else { return ([], 0, "") }
            ids = slideshowPhotoIDs(in: collection)
            name = collection.name
        }
        let photos = ContactSheetPhoto.photos(ids, in: store)
        return (photos, ids.count - photos.count, name)
    }

    /// The collection's photos in the grid's sort order, or its own order when that's the sort.
    private func slideshowPhotoIDs(in collection: PhotoCollection) -> [NSManagedObjectID] {
        let request = Photo.fetchRequest()
        request.predicate = collection.content.predicate
        request.sortDescriptors = state.filter.sortDescriptors
        let photos = (try? store.viewContext.fetch(request)) ?? []
        guard state.filter.sortKey == .customOrder, collection.kind == .collection else { return photos.map(\.objectID) }
        // As the grid does it: from ascending order, so descending is exactly the reverse.
        let ascending = state.filter.ascending ? photos : photos.reversed()
        let ordered = CustomOrder.sorted(ascending.map { (item: $0.objectID, id: $0.id) }, by: collection.customOrder)
        return state.filter.ascending ? ordered : ordered.reversed()
    }
}
