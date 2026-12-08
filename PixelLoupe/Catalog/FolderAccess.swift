import CoreData
import Foundation
import OSLog

/// Access to the places a catalog's photos are (RAW-334): its top-level folders, through the bookmarks they keep
/// (``Folder/bookmarkData``), a managed catalog's storage folder (``CatalogInfo/storageBookmark``) and the backup folder
/// chosen in Catalog Settings (``CatalogSettings/backupFolderBookmark``). Started when the
/// catalog opens and stopped when it closes. A stale bookmark is replaced, and a folder known only by its path (every
/// folder in a catalog from before model v22) gets its first bookmark, while the app can reach it.
///
/// In the App Sandbox, a folder with no bookmark that can't be reached is listed in ``needingAccess`` so the window can
/// ask for it; ``grant(_:)`` takes the folder the user chose.
final class FolderAccess {
    /// A place the app can't reach and has no bookmark for.
    struct Need: Equatable {
        enum Kind: Equatable { case folder, storage }
        var path: String
        var kind: Kind
        var name: String { FileManager.default.displayName(atPath: path) }
        var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    }

    private unowned let store: CatalogStore
    private var accesses: [ScopedAccess] = []
    private(set) var needingAccess: [Need] = []

    /// Whether the app runs in the App Sandbox, where a folder can't be reached until the user has given it.
    nonisolated static let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    init(store: CatalogStore) {
        self.store = store
    }

    /// Paths access has started for, for tests.
    var accessedPaths: [String] { accesses.filter(\.isActive).map { $0.url.path(percentEncoded: false) } }

    /// Starts access to the storage folder and every top-level folder, refreshing bookmarks as needed.
    func start(isSandboxed: Bool = FolderAccess.isSandboxed) {
        stop()
        var needs: [Need] = []

        if store.info.storageMode == .managed, let path = store.info.storagePath {
            let (access, refreshed) = SecurityScopedBookmark.access(
                bookmark: store.info.storageBookmark, path: path, isDirectory: true)
            accesses.append(access)
            if let refreshed {
                store.updateInfo { $0.storageBookmark = refreshed }
            } else if store.info.storageBookmark == nil, isSandboxed, Self.isMounted(path) {
                needs.append(Need(path: path, kind: .storage))
            }
        }

        // A backup folder chosen in Catalog Settings (the default one is beside the catalog).
        accesses.append(store.settings.backupFolderAccess(forCatalogAt: store.packageURL))

        let context = store.viewContext
        let request = Folder.fetchRequest()
        request.predicate = NSPredicate(format: "parent == nil")
        let roots = (try? context.fetch(request)) ?? []
        var refreshedAny = false
        for folder in roots where !folder.path.isEmpty {
            let (access, refreshed) = SecurityScopedBookmark.access(
                bookmark: folder.bookmarkData, path: folder.path, isDirectory: true)
            accesses.append(access)
            if let refreshed {
                setBookmark(refreshed, of: folder)
                refreshedAny = true
            } else if folder.bookmarkData.flatMap(SecurityScopedBookmark.resolve) == nil, isSandboxed, Self.isMounted(folder.path) {
                needs.append(Need(path: folder.path, kind: .folder))
            }
        }
        if refreshedAny { store.saveWithoutRegisteringUndo() }
        needingAccess = needs
        CatalogStore.logger.info("Started access to \(self.accesses.count(where: \.isActive)) of \(roots.count) folders; \(needs.count) need access")
    }

    func stop() {
        for access in accesses { access.stop() }
        accesses = []
    }

    /// Takes a folder the user gave the app (from ``AccessRequest``): every top-level folder in it, and the storage
    /// folder if it's there, gets a bookmark and access. Returns how many of the places in ``needingAccess`` it covered.
    @discardableResult
    func grant(_ url: URL) -> Int {
        let covered = needingAccess.filter { SecurityScopedBookmark.url($0.url, isWithin: url) }
        guard !covered.isEmpty else { return 0 }
        // The chosen folder's own access lasts as long as the catalog is open.
        accesses.append(ScopedAccess(url: url))
        let request = Folder.fetchRequest()
        request.predicate = NSPredicate(format: "parent == nil")
        let roots = (try? store.viewContext.fetch(request)) ?? []
        var changed = false
        for need in covered {
            let bookmark = SecurityScopedBookmark.make(for: need.url)
            switch need.kind {
            case .storage:
                if let bookmark { store.updateInfo { $0.storageBookmark = bookmark } }
            case .folder:
                for folder in roots where folder.path == need.path {
                    setBookmark(bookmark, of: folder)
                    changed = true
                }
            }
        }
        if changed { store.saveWithoutRegisteringUndo() }
        needingAccess.removeAll { covered.contains($0) }
        return covered.count
    }

    private func setBookmark(_ bookmark: Data?, of folder: Folder) {
        let undoManager = store.viewContext.undoManager
        undoManager?.disableUndoRegistration()
        folder.bookmarkData = bookmark
        undoManager?.enableUndoRegistration()
    }

    /// Whether the volume `path` is on is mounted, so a folder that can't be reached is a matter of permission rather
    /// than a drive that isn't connected.
    nonisolated static func isMounted(_ path: String) -> Bool {
        let components = URL(filePath: path).standardizedFileURL.pathComponents
        guard components.count > 2, components[1] == "Volumes" else { return true }
        let volume = "/Volumes/" + components[2]
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return mounted.contains { $0.path(percentEncoded: false).trimmingSuffix("/") == volume }
    }
}
