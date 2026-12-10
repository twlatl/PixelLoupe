import AppKit
import CoreData
import OSLog

enum CatalogError: LocalizedError {
    case alreadyExists(URL)
    case notACatalog(URL)
    case unsupportedVersion(Int)
    case missingStorageLocation

    var errorDescription: String? {
        switch self {
        case .alreadyExists(let url):
            String(localized: "A catalog named “\(url.lastPathComponent)” already exists.")
        case .notACatalog(let url):
            String(localized: "“\(url.lastPathComponent)” is not a PixelLoupe catalog.")
        case .unsupportedVersion(let version):
            String(localized: "This catalog was created by a newer version of PixelLoupe (format \(version)).")
        case .missingStorageLocation:
            String(localized: "Choose a folder where imported photos will be stored.")
        }
    }
}

/// An open catalog: its package on disk, settings, Core Data stack and thumbnail cache.
///
/// Each catalog is a self-contained `.pixelloupe` package holding its own SQLite store and
/// thumbnails, so catalogs can be moved, backed up or opened independently.
final class CatalogStore: NSObject {
    let packageURL: URL
    private(set) var info: CatalogInfo
    let container: NSPersistentContainer
    let thumbnails: ThumbnailStore
    /// Stand-ins for originals that can't be read (see ``SmartPreviewStore``).
    let smartPreviews: SmartPreviewStore
    /// Large rendered previews built for the loupe (see ``StandardPreviewStore``).
    let standardPreviews: StandardPreviewStore
    /// Which photos and folders can't be found on disk (see ``FileAvailability``).
    private(set) lazy var availability = FileAvailability(store: self)
    /// Draws missing thumbnails and redraws Lightroom-seeded ones in the background.
    private(set) lazy var thumbnailMaintenance = ThumbnailMaintenance(store: self)
    /// Writes Smart Previews in the background.
    private(set) lazy var smartPreviewBuilder = SmartPreviewBuilder(store: self)
    /// Draws Standard previews in the background.
    private(set) lazy var standardPreviewBuilder = StandardPreviewBuilder(store: self)
    /// Scores photos for Assisted Culling in the background.
    private(set) lazy var cullingAnalysis = CullingAnalysis(store: self)
    /// Reads the locations of photos from before model v16 (see ``LocationBackfill``).
    private(set) lazy var locationBackfill = LocationBackfill(store: self)
    private(set) lazy var duplicateDetection = DuplicateDetection(store: self)
    private var photosSavedObserver: NSObjectProtocol?
    /// Brings back edits other apps save to files sent with Photo ▸ Edit In (see ``ExternalEditMonitor``).
    private(set) lazy var externalEdits = ExternalEditMonitor(store: self)
    /// Access to the folders the catalog's photos are in (see ``FolderAccess``).
    private(set) lazy var folderAccess = FolderAccess(store: self)
    /// Access to the package itself, when it was opened through a bookmark (Open Recent) or an open panel.
    private var packageAccess: ScopedAccess?

    static let logger = Logger(subsystem: "net.pixegen.PixelLoupe", category: "Catalog")

    /// Loaded once; multiple models describing the same entities confuse Core Data's class mapping.
    static let managedObjectModel: NSManagedObjectModel = {
        guard let url = Bundle(for: Photo.self).url(forResource: "PixelLoupe", withExtension: "momd"),
              let model = NSManagedObjectModel(contentsOf: url) else {
            fatalError("PixelLoupe.momd missing from bundle")
        }
        return model
    }()

    isolated deinit {
        if let photosSavedObserver { NotificationCenter.default.removeObserver(photosSavedObserver) }
    }

    var viewContext: NSManagedObjectContext { container.viewContext }
    var name: String { info.name }

    /// Window state saved in the package, such as which sidebar folders are expanded.
    var viewState: CatalogViewState {
        didSet {
            guard viewState != oldValue else { return }
            do {
                try viewState.save(to: packageURL)
            } catch {
                Self.logger.error("Failed to save view state: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Posted (with the store) when Catalog Settings change.
    static let settingsDidChangeNotification = Notification.Name("CatalogStoreSettingsDidChange")

    /// The catalog's settings (Catalog Settings…), saved in the package.
    var settings: CatalogSettings {
        didSet {
            guard settings != oldValue else { return }
            do {
                try settings.save(to: packageURL)
            } catch {
                Self.logger.error("Failed to save catalog settings: \(error.localizedDescription, privacy: .public)")
            }
            applyPreviewSettings()
            NotificationCenter.default.post(name: Self.settingsDidChangeNotification, object: self)
            if settings.detectsDuplicates != oldValue.detectsDuplicates {
                if settings.detectsDuplicates { duplicateDetection.start(after: .zero) } else { duplicateDetection.stop() }
            }
        }
    }

    private init(packageURL: URL, info: CatalogInfo, inMemory: Bool, packageAccess: ScopedAccess? = nil) throws {
        self.packageAccess = packageAccess
        self.packageURL = packageURL
        self.info = info
        self.viewState = CatalogViewState.load(from: packageURL)
        self.settings = CatalogSettings.load(from: packageURL)
        self.thumbnails = ThumbnailStore(directory: CatalogPackage.thumbnailsURL(in: packageURL))
        self.smartPreviews = SmartPreviewStore(directory: CatalogPackage.smartPreviewsURL(in: packageURL))
        self.standardPreviews = StandardPreviewStore(directory: CatalogPackage.standardPreviewsURL(in: packageURL))

        container = NSPersistentContainer(name: "PixelLoupe", managedObjectModel: Self.managedObjectModel)
        let description = NSPersistentStoreDescription(
            url: inMemory ? URL(filePath: "/dev/null") : CatalogPackage.databaseURL(in: packageURL)
        )
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        container.persistentStoreDescriptions = [description]
        super.init()
        thumbnails.rendersThroughDevelop = { [unowned standardPreviews] id in standardPreviews.contains(id) }
        standardPreviews.onOutdated = { [unowned self] id in standardPreviewBuilder.redraw(id) }
        applyPreviewSettings()

        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }

        // Keywords from before they had a tree get their paths.
        Tag.backfillPathKeys(in: container.viewContext)
        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergePolicy.mergeByPropertyObjectTrump
        container.viewContext.undoManager = UndoManager()
        if !inMemory { folderAccess.start() }

        NotificationCenter.default.addObserver(
            self, selector: #selector(viewContextObjectsDidChange(_:)),
            name: .NSManagedObjectContextObjectsDidChange, object: container.viewContext
        )
        // Photos added or removed by any context (imports save in the background): Duplicate Detection hashes the new
        // ones and works out which have duplicates again.
        let coordinator = container.persistentStoreCoordinator
        photosSavedObserver = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave, object: nil, queue: nil
        ) { [weak self] notification in
            guard let context = notification.object as? NSManagedObjectContext, context.persistentStoreCoordinator === coordinator
            else { return }
            let changed = [NSInsertedObjectsKey, NSDeletedObjectsKey].contains { key in
                (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is Photo } == true
            }
            guard changed else { return }
            Task { @MainActor in self?.duplicateDetection.photosDidChange() }
        }
    }

    /// Re-renders thumbnails when a photo's Develop settings change, including through undo, and marks its Standard
    /// preview stale until it's drawn again.
    @objc private func viewContextObjectsDidChange(_ notification: Notification) {
        let updated = notification.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? []
        for case let photo as Photo in updated
        where photo.changedValuesForCurrentEvent()[#keyPath(Photo.adjustmentsData)] != nil {
            if standardPreviews.invalidate(photo.id) { standardPreviewBuilder.scheduleRebuild(photo.id) }
            thumbnails.regenerate(id: photo.id, source: sourceLocation(of: photo), adjustments: photo.adjustments)
        }
    }

    /// Creates a new catalog package at `packageURL` and opens it.
    static func create(at packageURL: URL, info: CatalogInfo) throws -> CatalogStore {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: packageURL.path(percentEncoded: false)) {
            throw CatalogError.alreadyExists(packageURL)
        }
        // The folder it's created in came from a save panel; access to the package lasts while it's open.
        let packageAccess = ScopedAccess(url: packageURL.deletingLastPathComponent())
        if info.storageMode == .managed {
            guard let storageURL = info.storageURL else { throw CatalogError.missingStorageLocation }
            try fileManager.createDirectory(at: storageURL, withIntermediateDirectories: true)
        }
        try fileManager.createDirectory(at: packageURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: CatalogPackage.thumbnailsURL(in: packageURL), withIntermediateDirectories: true)
        try writeInfo(info, to: packageURL)
        logger.info("Created catalog at \(packageURL.path(percentEncoded: false), privacy: .public)")
        return try CatalogStore(packageURL: packageURL, info: info, inMemory: false, packageAccess: packageAccess)
    }

    /// Closes the catalog and deletes its package, e.g. when an import into it is cancelled. The
    /// store must not be used afterwards.
    func closeAndDelete() {
        NotificationCenter.default.removeObserver(self)
        let coordinator = container.persistentStoreCoordinator
        for store in coordinator.persistentStores { try? coordinator.remove(store) }
        try? FileManager.default.removeItem(at: packageURL)
        stopAccessing()
    }

    /// Stops access to the package and the photos' folders, as the catalog's window closes (RAW-334).
    func stopAccessing() {
        folderAccess.stop()
        packageAccess?.stop()
        packageAccess = nil
    }

    /// Changes the catalog's info and writes it to the package.
    func updateInfo(_ change: (inout CatalogInfo) -> Void) {
        var info = info
        change(&info)
        guard info != self.info else { return }
        self.info = info
        do {
            try Self.writeInfo(info, to: packageURL)
        } catch {
            Self.logger.error("Failed to save catalog info: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Opens an existing catalog package.
    /// `packageURL` may come from a bookmark (Open Recent) or an open panel: access through it starts before the package
    /// is read, and lasts until the catalog closes.
    static func open(at packageURL: URL) throws -> CatalogStore {
        let packageAccess = ScopedAccess(url: packageURL)
        let infoURL = CatalogPackage.infoURL(in: packageURL)
        guard let data = try? Data(contentsOf: infoURL) else { throw CatalogError.notACatalog(packageURL) }
        let info = try PropertyListDecoder().decode(CatalogInfo.self, from: data)
        guard info.formatVersion <= CatalogInfo.currentFormatVersion else {
            throw CatalogError.unsupportedVersion(info.formatVersion)
        }
        try FileManager.default.createDirectory(
            at: CatalogPackage.thumbnailsURL(in: packageURL), withIntermediateDirectories: true
        )
        return try CatalogStore(packageURL: packageURL, info: info, inMemory: false, packageAccess: packageAccess)
    }

    /// An in-memory catalog for tests and previews. Thumbnails go to `packageURL`.
    static func inMemory(info: CatalogInfo, packageURL: URL) throws -> CatalogStore {
        try FileManager.default.createDirectory(
            at: CatalogPackage.thumbnailsURL(in: packageURL), withIntermediateDirectories: true
        )
        return try CatalogStore(packageURL: packageURL, info: info, inMemory: true)
    }

    private static func writeInfo(_ info: CatalogInfo, to packageURL: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(info).write(to: CatalogPackage.infoURL(in: packageURL), options: .atomic)
    }

    /// Deletes cached thumbnails, Standard previews and Smart Previews of photos no longer in the catalog. Removed photos
    /// keep theirs while the app runs, so undoing a removal shows them straight away; this runs when
    /// the catalog opens, in the background.
    func pruneOrphanedPreviews() {
        let context = newBackgroundContext()
        let directory = thumbnails.directory, smartPreviews = smartPreviews.directory
        let standardPreviews = standardPreviews.directory
        context.perform {
            let request = NSFetchRequest<NSDictionary>(entityName: "Photo")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["id"]
            // Only after a successful fetch: an empty answer must never mean "delete everything".
            guard let rows = try? context.fetch(request) else { return }
            let kept = Set(rows.compactMap { $0["id"] as? UUID })
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "jpg" {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !kept.contains(id) else { continue }
                try? FileManager.default.removeItem(at: file)
            }
            SmartPreviewStore.pruneOrphans(in: smartPreviews, keeping: kept)
            StandardPreviewStore.pruneOrphans(in: standardPreviews, keeping: kept)
        }
    }

    /// Catalog Settings ▸ Metadata ▸ Automatically clear history (RAW-309): clears every photo's Develop history when
    /// it's due, as the catalog opens, in the background. It can't be undone, and isn't put on the undo stack.
    func clearHistoryIfDue(now: Date = .now) async {
        guard settings.isHistoryCleanupDue(now: now) else { return }
        let context = newBackgroundContext()
        let deleted: [NSManagedObjectID]
        do {
            deleted = try await context.perform { try DevelopHistory.clearAllHistory(in: context) }
        } catch {
            Self.logger.error("Failed to clear history: \(error.localizedDescription, privacy: .public)")
            return
        }
        let undoManager = viewContext.undoManager
        undoManager?.disableUndoRegistration()
        NSManagedObjectContext.mergeChanges(fromRemoteContextSave: [NSDeletedObjectsKey: deleted], into: [viewContext])
        undoManager?.enableUndoRegistration()
        settings.historyDidClear(at: now)
        Self.logger.info("Cleared history: \(deleted.count) steps")
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergePolicy.mergeByPropertyObjectTrump
        return context
    }

    /// Saves without registering undo, for saving just after an undo or redo. When a background context saved the same
    /// photo since the view context last merged, the merge policy resolves the conflict by changing the object, and Core
    /// Data registers that as an undo action. Registered after an undo, it would clear Redo (RAW-330).
    func saveWithoutRegisteringUndo() {
        let undoManager = viewContext.undoManager
        undoManager?.disableUndoRegistration()
        defer { undoManager?.enableUndoRegistration() }
        save()
    }

    func save() {
        guard viewContext.hasChanges else { return }
        do {
            try viewContext.save()
        } catch {
            Self.logger.error("Failed to save catalog: \(error.localizedDescription, privacy: .public)")
            NSApp?.presentError(error)
        }
    }
}
