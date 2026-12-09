import CoreData
import Foundation
import Testing
@testable import PixelLoupe

@Suite("Security-scoped bookmarks") @MainActor
struct SecurityScopedBookmarkTests {
    @Test("A bookmark resolves to its folder, and follows it when it's renamed")
    func resolvesAndFollowsRenames() throws {
        let directory = try TemporaryDirectory()
        let folder = try directory.subdirectory("Shoot")
        let bookmark = try #require(SecurityScopedBookmark.make(for: folder))
        let resolved = try #require(SecurityScopedBookmark.resolve(bookmark))
        #expect(resolved.url.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
            == folder.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/"))

        let renamed = directory.url.appending(path: "Shoot (Renamed)", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: renamed)
        let moved = try #require(SecurityScopedBookmark.resolve(bookmark))
        #expect(moved.url.lastPathComponent == "Shoot (Renamed)")
    }

    @Test("No bookmark is made for a folder that isn't there, and junk doesn't resolve")
    func missingFolders() {
        #expect(SecurityScopedBookmark.make(for: URL(filePath: "/No Such Folder \(UUID())/Photos")) == nil)
        #expect(SecurityScopedBookmark.resolve(Data("not a bookmark".utf8)) == nil)
    }

    @Test("Access falls back to the path, and makes the first bookmark for a folder known only by its path")
    func accessFromPath() throws {
        let directory = try TemporaryDirectory()
        let (access, refreshed) = SecurityScopedBookmark.access(
            bookmark: nil, path: directory.url.path(percentEncoded: false), isDirectory: true)
        defer { access.stop() }
        let bookmark = try #require(refreshed)
        #expect(SecurityScopedBookmark.resolve(bookmark) != nil)

        // A current bookmark needs no new one.
        let (again, none) = SecurityScopedBookmark.access(bookmark: bookmark, path: "/elsewhere", isDirectory: true)
        defer { again.stop() }
        #expect(none == nil)
        #expect(again.url.lastPathComponent == directory.url.lastPathComponent)
    }

    @Test("Stopping access twice is harmless")
    func stopsOnce() {
        let access = ScopedAccess(url: URL(filePath: "/tmp"))
        access.stop()
        access.stop()
        #expect(!access.isActive)
    }

    @Test("A place is within itself and its ancestors only")
    func within() {
        let photos = URL(filePath: "/Volumes/Photo SSD/Photos/2026", directoryHint: .isDirectory)
        #expect(SecurityScopedBookmark.url(photos, isWithin: URL(filePath: "/Volumes/Photo SSD")))
        #expect(SecurityScopedBookmark.url(photos, isWithin: photos))
        #expect(SecurityScopedBookmark.url(photos, isWithin: URL(filePath: "/")))
        #expect(!SecurityScopedBookmark.url(photos, isWithin: URL(filePath: "/Volumes/Photo")))
        #expect(!SecurityScopedBookmark.url(URL(filePath: "/Volumes/Photo SSD"), isWithin: photos))
    }

    @Test("A place chosen in Settings resolves through its bookmark, or its path without one")
    func heldPlaces() throws {
        let directory = try TemporaryDirectory()
        let folder = try directory.subdirectory("Exports")
        let bookmark = try #require(SecurityScopedBookmark.make(for: folder))
        let path = folder.path(percentEncoded: false)
        #expect(SecurityScopedBookmark.url(bookmark: bookmark, path: path, isDirectory: true).lastPathComponent == "Exports")
        #expect(SecurityScopedBookmark.url(bookmark: nil, path: "/Somewhere/Else", isDirectory: true)
            == URL(filePath: "/Somewhere/Else", directoryHint: .isDirectory))
    }
}

@Suite("Folder access") @MainActor
struct FolderAccessTests {
    /// Writes a model v21 catalog (before bookmarks) with one top-level folder at `folderPath` and a photo in it.
    private func makeVersion21Catalog(at packageURL: URL, folderPath: String) throws {
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(Fixtures.referencedInfo).write(to: CatalogPackage.infoURL(in: packageURL))
        let momd = try #require(Bundle(for: Photo.self).url(forResource: "PixelLoupe", withExtension: "momd"))
        let v21 = try #require(NSManagedObjectModel(contentsOf: momd.appending(path: "PixelLoupe 21.mom")))
        #expect(v21.entitiesByName["Folder"]?.attributesByName["bookmarkData"] == nil)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: v21)
        _ = try coordinator.addPersistentStore(type: .sqlite, at: CatalogPackage.databaseURL(in: packageURL))
        let context = NSManagedObjectContext(.mainQueue)
        context.persistentStoreCoordinator = coordinator
        let folder = NSEntityDescription.insertNewObject(forEntityName: "Folder", into: context)
        folder.setValue(folderPath, forKey: "path")
        folder.setValue((folderPath as NSString).lastPathComponent, forKey: "name")
        let photo = NSEntityDescription.insertNewObject(forEntityName: "Photo", into: context)
        photo.setValue(UUID(), forKey: "id")
        photo.setValue("v21.jpg", forKey: "fileName")
        photo.setValue(Date(), forKey: "captureDate")
        photo.setValue(Date(), forKey: "importDate")
        photo.setValue(Date(), forKey: "editDate")
        photo.setValue(folder, forKey: "folder")
        try context.save()
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }

    @Test("A version 21 catalog migrates, and its top-level folders get bookmarks as it opens")
    func migratesAndBookmarks() throws {
        let directory = try TemporaryDirectory()
        let photos = try directory.subdirectory("Photos")
        let packageURL = directory.url.appending(path: "V21.pixelloupe", directoryHint: .isDirectory)
        try makeVersion21Catalog(at: packageURL, folderPath: photos.path(percentEncoded: false))

        let store = try CatalogStore.open(at: packageURL)
        defer { store.stopAccessing() }
        let folder = try #require(try store.viewContext.fetch(Folder.fetchRequest()).first)
        #expect(folder.photos.map(\.fileName) == ["v21.jpg"])
        let bookmark = try #require(folder.bookmarkData)
        #expect(SecurityScopedBookmark.resolve(bookmark)?.url.lastPathComponent == "Photos")
        #expect(store.folderAccess.needingAccess.isEmpty)

        // Saved: it's there when the catalog opens again.
        store.stopAccessing()
        let reopened = try CatalogStore.open(at: packageURL)
        defer { reopened.stopAccessing() }
        #expect(try reopened.viewContext.fetch(Folder.fetchRequest()).first?.bookmarkData != nil)
    }

    @Test("A top-level folder gets its bookmark when it's saved, and a new one when its path changes; a subfolder gets none")
    func bookmarksOnSave() throws {
        let directory = try TemporaryDirectory()
        let first = try directory.subdirectory("First")
        let second = try directory.subdirectory("Second")
        let child = try directory.subdirectory("First/Child")
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: try directory.subdirectory("Catalog.pixelloupe"))
        let context = store.viewContext

        let root = Folder(context: context)
        root.name = "First"
        root.path = first.path(percentEncoded: false)
        let sub = Folder(context: context)
        sub.name = "Child"
        sub.path = child.path(percentEncoded: false)
        sub.parent = root
        try context.save()
        let bookmark = try #require(root.bookmarkData)
        #expect(SecurityScopedBookmark.resolve(bookmark)?.url.lastPathComponent == "First")
        #expect(sub.bookmarkData == nil)

        root.path = second.path(percentEncoded: false)
        try context.save()
        #expect(root.bookmarkData.flatMap(SecurityScopedBookmark.resolve)?.url.lastPathComponent == "Second")

        // Renaming isn't a path change; the bookmark stays.
        let kept = root.bookmarkData
        root.name = "Renamed"
        try context.save()
        #expect(root.bookmarkData == kept)
    }

    @Test("In the sandbox, a folder that can't be reached is listed until it's granted")
    func needsAndGrants() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: try directory.subdirectory("Catalog.pixelloupe"))
        let missing = "/PixelLoupe Tests \(UUID().uuidString)/Photos"
        let folder = Folder(context: store.viewContext)
        folder.name = "Photos"
        folder.path = missing
        try store.viewContext.save()
        #expect(folder.bookmarkData == nil)

        store.folderAccess.start(isSandboxed: false)
        #expect(store.folderAccess.needingAccess.isEmpty)
        store.folderAccess.start(isSandboxed: true)
        #expect(store.folderAccess.needingAccess == [FolderAccess.Need(path: missing, kind: .folder)])

        // A folder elsewhere doesn't cover it; one that holds it does.
        #expect(store.folderAccess.grant(directory.url) == 0)
        #expect(store.folderAccess.grant(URL(filePath: (missing as NSString).deletingLastPathComponent)) == 1)
        #expect(store.folderAccess.needingAccess.isEmpty)
        store.stopAccessing()
    }

    @Test("A managed catalog bookmarks its storage folder")
    func storageBookmark() throws {
        let directory = try TemporaryDirectory()
        let storage = try directory.subdirectory("Storage")
        let packageURL = directory.url.appending(path: "Managed.pixelloupe", directoryHint: .isDirectory)
        let store = try CatalogStore.create(at: packageURL, info: Fixtures.managedInfo(storage: storage))
        store.stopAccessing()
        let bookmark = try #require(store.info.storageBookmark)
        #expect(SecurityScopedBookmark.resolve(bookmark)?.url.lastPathComponent == "Storage")
        // Written to the package.
        let info = try PropertyListDecoder().decode(CatalogInfo.self, from: Data(contentsOf: CatalogPackage.infoURL(in: packageURL)))
        #expect(info.storageBookmark != nil)
    }

    @Test("An info file from before bookmarks still reads")
    func oldInfo() throws {
        var old = Fixtures.managedInfo(storage: URL(filePath: "/Storage"))
        old.storageBookmark = nil
        let data = try PropertyListEncoder().encode(old)
        #expect(try PropertyListDecoder().decode(CatalogInfo.self, from: data) == old)
    }
}

@Suite("Settings with bookmarks")
struct SettingsBookmarkTests {
    @Test("Export settings from before bookmarks still read, and a chosen folder and app are bookmarked")
    func exportSettings() throws {
        var settings = ExportSettings()
        settings.folderPath = "/Users/Shared/Exports"
        settings.applicationPath = "/Applications/Preview.app"
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any] ?? [:]
        json["folderBookmark"] = nil
        json["applicationBookmark"] = nil
        let old = try JSONDecoder().decode(ExportSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.folderPath == "/Users/Shared/Exports" && old.folderBookmark == nil)
        #expect(old.folderURL == URL(filePath: "/Users/Shared/Exports", directoryHint: .isDirectory))

        let directory = try TemporaryDirectory()
        let folder = try directory.subdirectory("Chosen")
        var chosen = ExportSettings()
        chosen.setFolder(folder)
        chosen.setApplication(URL(filePath: "/System/Applications/Preview.app", directoryHint: .isDirectory))
        #expect(chosen.folderBookmark != nil && chosen.applicationBookmark != nil)
        let decoded = try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(chosen))
        #expect(decoded == chosen)
        #expect(decoded.folderURL.lastPathComponent == "Chosen")
        #expect(decoded.applicationURL?.lastPathComponent == "Preview.app")
    }

    @Test("Choosing an Edit In app bookmarks it, and clearing it drops the bookmark")
    func editorSettings() throws {
        var settings = ExternalEditorSettings()
        settings.applicationPath = "/System/Applications/Preview.app"
        #expect(settings.applicationBookmark != nil)
        let decoded = try JSONDecoder().decode(ExternalEditorSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        #expect(decoded.applicationURL?.lastPathComponent == "Preview.app")
        settings.applicationPath = nil
        #expect(settings.applicationBookmark == nil)
    }

    @Test("A chosen backup folder is reached through its bookmark")
    func backupFolder() throws {
        let directory = try TemporaryDirectory()
        let folder = try directory.subdirectory("Backups Elsewhere")
        var settings = CatalogSettings()
        settings.backupFolderPath = folder.path(percentEncoded: false)
        settings.backupFolderBookmark = SecurityScopedBookmark.make(for: folder)
        let decoded = try JSONDecoder().decode(CatalogSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.backupFolderBookmark != nil)
        let access = decoded.backupFolderAccess(forCatalogAt: directory.url.appending(path: "Test.pixelloupe"))
        defer { access.stop() }
        #expect(access.url.lastPathComponent == "Backups Elsewhere")
    }
}
