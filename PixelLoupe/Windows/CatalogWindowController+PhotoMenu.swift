import AppKit
import CoreData

/// Develop Settings' age choices for Clear History Steps; each menu item's tag is the raw value.
enum HistoryAge: Int, CaseIterable {
    case week, month, year, all

    var title: String {
        switch self {
        case .week: String(localized: "Older Than 1 Week")
        case .month: String(localized: "Older Than 1 Month")
        case .year: String(localized: "Older Than 1 Year")
        case .all: String(localized: "All")
        }
    }

    /// Steps recorded before this go.
    func cutoff(now: Date = .now) -> Date {
        let component: Calendar.Component = switch self {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        case .all: .era
        }
        return self == .all ? .distantFuture : Calendar.current.date(byAdding: component, value: -1, to: now) ?? now
    }
}

/// Copy Metadata's contents, for Paste Metadata.
struct MetadataClipboard {
    static var content: MetadataClipboard?

    var fields: [String: String]
    var keywords: [String]

    /// Where a photo was taken stays its own.
    private static let excluded: Set<MetadataField.ID> = [.gps, .altitude, .direction, .label]

    init(_ photo: Photo) {
        var metadata = photo.metadata
        for id in Self.excluded { metadata[id] = nil }
        var fields = metadata.values
        // What the file says, where nothing has been typed over it.
        for (id, value) in [(MetadataField.ID.title, photo.titleText), (.caption, photo.captionText),
                            (.creator, photo.creatorText), (.copyright, photo.copyrightText)] where fields[id.rawValue] == nil {
            fields[id.rawValue] = value
        }
        self.fields = fields
        keywords = photo.tagPaths
    }
}

/// The photo context menu's commands (RAW-355).
extension CatalogWindowController {
    static let quickCollectionName = String(localized: "Quick Collection")

    /// The photo the menu was opened on, else the active one.
    private func menuPhoto(_ sender: Any?) -> NSManagedObjectID? {
        (sender as? NSMenuItem)?.representedObject as? NSManagedObjectID ?? state.selectedPhotoIDs.first
    }

    /// Makes `id` the active photo, keeping the rest of the selection.
    private func activate(_ id: NSManagedObjectID) {
        state.selectedPhotoIDs = [id] + state.selectedPhotoIDs.filter { $0 != id }
    }

    @objc func openInLoupe(_ sender: Any?) {
        guard let id = menuPhoto(sender) else { return }
        if state.mode != .library { switchTo(.library) }
        activate(id)
        state.zoom.isZoomed = false
        state.presentation = .loupe
    }

    @objc func openInCompare(_ sender: Any?) {
        guard let id = menuPhoto(sender) else { return }
        if state.mode != .library { switchTo(.library) }
        state.presentation = .grid
        activate(id)
        _ = perform(.compare)
    }

    // MARK: - Reference photo

    /// The Set as Reference Photo choice, if it's still in the catalog.
    var referencePhotoID: NSManagedObjectID? {
        state.referencePhotoID.flatMap { editing.photos([$0]).first?.objectID }
    }

    /// In Develop the photo is shown as the Reference straight away; from Library it's kept for Reference View.
    @objc func setAsReferencePhoto(_ sender: Any?) {
        guard let id = menuPhoto(sender) else { return }
        state.referencePhotoID = id
        guard state.mode == .develop else { return }
        if state.referenceView != nil {
            state.referenceView?.photoID = id
        } else {
            showReferenceView(ReferenceView(photoID: id))
        }
    }

    // MARK: - Second window

    /// The secondary window's Loupe – Locked, on the photo clicked.
    @objc func lockToSecondWindow(_ sender: Any?) {
        guard let id = menuPhoto(sender), hasSecondaryDisplay else { return }
        if secondaryWindowController?.view != .lockedLoupe { setSecondaryView(.lockedLoupe) }
        secondaryWindowController?.lock(id)
    }

    // MARK: - Going to the photo's folder or collection

    @objc func goToFolderInLibrary(_ sender: Any?) {
        guard let id = menuPhoto(sender), let path = editing.photos([id]).first?.folder?.path else { return }
        show(id, in: .folder(path: path))
    }

    /// The collections holding `photo`, by path.
    func goToCollectionMenu(for photo: Photo) -> NSMenu {
        let menu = NSMenu(title: String(localized: "Go to Collection"))
        let collections = photo.collections.filter { $0.kind == .collection }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if collections.isEmpty {
            let none = NSMenuItem(title: String(localized: "No Collections"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for collection in collections {
            let item = NSMenuItem(title: collection.path, action: #selector(goToCollection(_:)), keyEquivalent: "")
            item.representedObject = (photo.objectID, collection.id)
            menu.addItem(item)
        }
        return menu
    }

    @objc func goToCollection(_ sender: Any?) {
        guard let (photo, id) = (sender as? NSMenuItem)?.representedObject as? (NSManagedObjectID, UUID),
              let collection = collectionEditing.collection(id) else { return }
        show(photo, in: .collection(id: collection.id, content: collection.content))
    }

    private func show(_ id: NSManagedObjectID, in scope: LibraryFilter.Scope) {
        if state.mode != .library { switchTo(.library) }
        state.presentation = .grid
        state.filter.scope = scope
        state.selectedPhotoIDs = [id]
    }

    // MARK: - Quick Collection

    /// The target collection B and ⇧B add to. With none, Quick Collection (made if there isn't one) becomes it.
    func ensureTargetCollection() -> UUID? {
        if targetCollectionName != nil { return store.viewState.targetCollectionID }
        let existing = collectionEditing.collections().first { $0.path == Self.quickCollectionName }
        let id = existing?.id ?? collectionEditing.create(.collection, named: Self.quickCollectionName, in: nil).id
        store.viewState.targetCollectionID = id
        rootViewController.main.sidebar.reload()
        return id
    }

    /// ⇧B, as in Lightroom: adds the selection (never removes it) and moves to the next photo.
    @objc func addToTargetCollectionAndNext(_ sender: Any?) {
        let selection = state.selectedPhotoIDs
        guard !selection.isEmpty, let id = ensureTargetCollection() else { return }
        // Before adding: in the target collection's own view the order changes.
        let next = state.photoOrder.lastIndex { selection.contains($0) }.map { $0 + 1 }
        let nextID = next.flatMap { state.photoOrder.indices.contains($0) ? state.photoOrder[$0] : nil }
        if collectionEditing.collection(id) != nil {
            collectionEditing.add(selection, to: id)
        } else if PublishService.with(id: id, in: store.viewContext) != nil {
            PublishEditing(store: store).add(selection, to: id)
        } else {
            PublishEditing(store: store).add(selection, toAlbum: id)
        }
        if let nextID { state.selectedPhotoIDs = [nextID] }
    }

    // MARK: - History

    @objc func clearHistorySteps(_ sender: NSMenuItem) {
        guard let age = HistoryAge(rawValue: sender.tag) else { return }
        let cutoff = age.cutoff()
        let steps = editing.photos(state.selectedPhotoIDs).flatMap(\.historySteps).filter { $0.date < cutoff }
        guard !steps.isEmpty else { return }
        editing.performUndoable(String(localized: "Clear History")) {
            steps.forEach(store.viewContext.delete)
        }
    }

    // MARK: - Metadata

    @objc func copyMetadata(_ sender: Any?) {
        guard let id = menuPhoto(sender), let photo = editing.photos([id]).first else { return }
        MetadataClipboard.content = MetadataClipboard(photo)
    }

    /// Fills the selected photos with the copied fields and adds its keywords.
    @objc func pasteMetadata(_ sender: Any?) {
        guard let content = MetadataClipboard.content else { return }
        var tags: [Tag] = []
        editing.edit(state.selectedPhotoIDs, actionName: String(localized: "Paste Metadata")) { photo in
            if tags.isEmpty {
                tags = content.keywords.compactMap { Tag.findOrCreate(path: $0.components(separatedBy: Tag.pathSeparator), in: store.viewContext) }
            }
            var metadata = photo.metadata
            for (key, value) in content.fields { metadata.values[key] = value }
            photo.metadata = metadata
            photo.tags.formUnion(tags)
        }
    }

    /// Takes the title, caption, creator, copyright, rating, keywords and location from each file and its XMP
    /// sidecar, over what the catalog has. Nothing the file leaves out is cleared.
    @objc func readMetadataFromFile(_ sender: Any?) {
        let files = editing.photos(state.selectedPhotoIDs).map { ($0.objectID, $0.fileURL) }
        guard !files.isEmpty else { return }
        metadataReadTask = Task { [weak self] in
            let read = await Self.readMetadata(files)
            guard let self else { return }
            apply(read)
        }
    }

    @concurrent
    nonisolated private static func readMetadata(_ files: [(NSManagedObjectID, URL)]) async -> [NSManagedObjectID: (ImageMetadata, XMPSidecar?)] {
        var result: [NSManagedObjectID: (ImageMetadata, XMPSidecar?)] = [:]
        for (id, url) in files {
            guard var metadata = await ImageMetadata.readMedia(from: url) else { continue }
            let sidecar = XMPSidecar.read(for: url)
            if let keywords = sidecar?.keywords { metadata.keywords = keywords }
            if let sidecar, sidecar.hasRating { metadata.rating = sidecar.rating }
            result[id] = (metadata, sidecar)
        }
        return result
    }

    private func apply(_ read: [NSManagedObjectID: (ImageMetadata, XMPSidecar?)]) {
        editing.edit(Array(read.keys), actionName: String(localized: "Read Metadata from File")) { photo in
            guard let (file, sidecar) = read[photo.objectID] else { return }
            var metadata = photo.metadata
            for (id, value) in [(MetadataField.ID.title, file.title), (.caption, file.caption),
                                (.creator, file.creator), (.copyright, file.copyright)] where value != nil {
                metadata[id] = nil
            }
            photo.metadata = metadata
            if let title = file.title { photo.titleText = title }
            if let caption = file.caption { photo.captionText = caption }
            if let creator = file.creator { photo.creatorText = creator }
            if let copyright = file.copyright { photo.copyrightText = copyright }
            sidecar?.apply(to: photo)
            if let rating = file.rating {
                if rating < 0 { photo.flag = PhotoFlag.rejected.rawValue } else { photo.rating = Int16(min(rating, 5)) }
            }
            for keyword in file.keywords { photo.tags.insert(Tag.findOrCreate(named: keyword, in: store.viewContext)) }
        }
    }

    // MARK: - Render to DNG

    /// The selected photos Render to DNG can read: not videos, and with their originals.
    var renderablePhotos: [Photo] {
        editing.photos(state.selectedPhotoIDs).filter { !$0.isVideo && !store.availability.isMissing($0.id) }
    }

    /// Bakes each selected photo's edits into a new DNG beside it (`IMG_0001-Render.dng`) and adds it to the catalog.
    @objc func renderToDNG(_ sender: Any?) {
        let photos = renderablePhotos
        guard mergeTask == nil, !photos.isEmpty else { return }
        let ids = photos.map(\.objectID)
        let thumbnails = store.thumbnails.directory
        let selectionAtStart = state.selectedPhotoIDs
        state.mergeMessage = nil
        state.mergeKind = .renderDNG
        state.mergeStatus = LibraryState.ImportStatus(completed: 0, total: ids.count)
        mergeTask = Task { [weak self] in
            var added: [NSManagedObjectID] = []
            var failure: Error?
            for (index, id) in ids.enumerated() {
                guard let self, !Task.isCancelled, let photo = editing.photos([id]).first else { break }
                guard let destination = editing.mergeDestination(for: [id], kind: .renderDNG) else { continue }
                let source = photo.fileURL
                let adjustments = photo.adjustments
                let metadata = DNGMetadata(
                    make: photo.cameraMake, model: photo.cameraModel, lensModel: photo.lensModel, captureDate: photo.captureDate,
                    exposureTime: photo.shutterSpeed, aperture: photo.aperture, iso: Int(photo.iso), focalLength: photo.focalLength
                )
                do {
                    let output = try await Self.render(source: source, adjustments: adjustments, metadata: metadata,
                                                       to: destination, thumbnails: thumbnails)
                    if let new = addRendered(output, from: id) { added.append(new) }
                } catch is CancellationError {
                    break
                } catch {
                    failure = error
                }
                state.mergeStatus = LibraryState.ImportStatus(completed: index + 1, total: ids.count)
            }
            guard let self else { return }
            mergeTask = nil
            state.mergeStatus = nil
            if !added.isEmpty, state.selectedPhotoIDs == selectionAtStart { state.selectedPhotoIDs = added }
            guard let failure, let window else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "A photo couldn’t be rendered to DNG.")
            alert.informativeText = failure.localizedDescription
            alert.beginSheetModal(for: window, completionHandler: nil)
        }
    }

    private static func render(source: URL, adjustments: PhotoAdjustments, metadata: DNGMetadata, to destination: URL,
                               thumbnails: URL) async throws -> PhotoMergeOutput {
        let result = try await RenderQueue.fullSize.run {
            Result { try RenderedDNG.write(source: source, adjustments: adjustments, metadata: metadata, to: destination) }
        }
        let size = try result.get()
        let id = UUID()
        await Task.detached {
            try? ThumbnailStore.generateThumbnail(from: destination, to: ThumbnailStore.url(for: id, in: thumbnails))
        }.value
        let fileSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        var newAdjustments = PhotoAdjustments()
        newAdjustments.hdr.isEnabled = adjustments.hdr.isEnabled
        return PhotoMergeOutput(id: id, url: destination, referenceURL: source, stackOrder: [], pixelWidth: size.width,
                                pixelHeight: size.height, fileSize: fileSize, adjustments: newAdjustments)
    }

    /// Catalogs a rendered DNG with its source's rating, flag, label and metadata. Like a merge, not undoable.
    private func addRendered(_ output: PhotoMergeOutput, from sourceID: NSManagedObjectID) -> NSManagedObjectID? {
        guard let id = editing.addMergedPhoto(output, sources: [sourceID], createsStack: false),
              let photo = editing.photos([id]).first, let source = editing.photos([sourceID]).first else { return nil }
        let undo = store.viewContext.undoManager
        store.viewContext.processPendingChanges()
        undo?.disableUndoRegistration()
        photo.rating = source.rating
        photo.flag = source.flag
        photo.colorLabel = source.colorLabel
        photo.metadata = source.metadata
        photo.titleText = source.titleText
        photo.captionText = source.captionText
        photo.creatorText = source.creatorText
        photo.copyrightText = source.copyrightText
        store.viewContext.processPendingChanges()
        undo?.enableUndoRegistration()
        store.save()
        return id
    }

    // MARK: - Email

    /// A new message with the selected photos attached as JPEGs, 2,048 pixels on the long edge.
    @objc func emailPhotos(_ sender: Any?) {
        let items = selectedExportItems
        guard exportTask == nil, !items.isEmpty else { return }
        var settings = ExportSettings()
        settings.format = .jpeg
        settings.quality = 80
        settings.resizes = true
        settings.resizeMode = .longEdge
        settings.edge = 2048
        let folder = FileManager.default.temporaryDirectory.appending(path: "PixelLoupe-Email-\(UUID().uuidString)", directoryHint: .isDirectory)
        state.exportStatus = LibraryState.ImportStatus(completed: 0, total: items.count)
        exportTask = Task { [weak self] in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let plan = ExportPlan(items: items, settings: settings, folder: folder).resolving(.uniqueName)
            let result = await PhotoExporter.run(plan, settings: settings, watermark: nil) { completed, total in
                self?.state.exportStatus = LibraryState.ImportStatus(completed: completed, total: total)
            }
            guard let self else { return }
            exportTask = nil
            state.exportStatus = nil
            guard !Task.isCancelled else { return }
            if !result.exported.isEmpty, let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: result.exported) {
                service.perform(withItems: result.exported)
            } else if let window {
                let alert = NSAlert()
                alert.messageText = String(localized: "The photos couldn’t be emailed.")
                alert.informativeText = result.failures.first ?? String(localized: "Set up an account in Mail, then try again.")
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }
}
