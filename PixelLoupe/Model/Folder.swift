import CoreData

/// A folder on disk containing photos in the catalog. Folders form a tree mirroring the file system.
@objc(Folder)
nonisolated final class Folder: NSManagedObject {
    @NSManaged var name: String
    @NSManaged var path: String
    @NSManaged var parent: Folder?
    @NSManaged var children: Set<Folder>
    @NSManaged var photos: Set<Photo>
    /// Marked with a star in the Folders list (model v14).
    @NSManaged var isFavorite: Bool
    /// The folder's color label (model v14): see ``ColorLabel``. 0 is none.
    @NSManaged var colorLabel: Int16
    /// A security-scoped bookmark to the folder (model v22, RAW-334), kept for top-level folders: those are the ones the
    /// user gives PixelLoupe access to, and access reaches everything inside them. ``FolderAccess`` starts access through
    /// it when the catalog opens.
    @NSManaged var bookmarkData: Data?

    @nonobjc class func fetchRequest() -> NSFetchRequest<Folder> {
        NSFetchRequest<Folder>(entityName: "Folder")
    }

    /// A top-level folder gets its bookmark as it's saved, and a new one when its path changes, while the app can still
    /// reach it: just after it was added (from an open panel, a drop or an import) or relinked.
    override func willSave() {
        super.willSave()
        // Saved through an older model (as tests that migrate do), the folder has no bookmark to keep.
        guard entity.attributesByName[#keyPath(Folder.bookmarkData)] != nil else { return }
        let changes = changedValues()
        // Once per save: setting the bookmark calls this again, and a new bookmark's bytes needn't match the last.
        guard !isDeleted, parent == nil, !path.isEmpty, changes[#keyPath(Folder.bookmarkData)] == nil,
              bookmarkData == nil || changes[#keyPath(Folder.path)] != nil else { return }
        let bookmark = SecurityScopedBookmark.make(for: URL(filePath: path, directoryHint: .isDirectory))
        if bookmark != nil || bookmarkData != nil { bookmarkData = bookmark }
    }

    var label: ColorLabel {
        get { ColorLabel(rawValue: colorLabel) ?? .none }
        set { colorLabel = newValue.rawValue }
    }

    var sortedChildren: [Folder] {
        children.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
