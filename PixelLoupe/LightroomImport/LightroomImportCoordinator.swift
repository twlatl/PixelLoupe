import AppKit
import OSLog
import UniformTypeIdentifiers

// The catalog is used from one task at a time (see its documentation); it is handed between the
// summary task, the import task and the main actor, never used by two at once.
extension LightroomCatalog: @unchecked Sendable {}

/// Runs File ▸ Import Lightroom Catalog…: choose the `.lrcat`, read it (offering a snapshot if
/// Lightroom has it open), show what it holds, create the new catalog and import into it with
/// progress and Cancel, then hand the new catalog and the report to `completion`.
final class LightroomImportCoordinator {
    private let parentWindow: NSWindow?
    private let completion: (CatalogStore?, LightroomImportReport?) -> Void
    private let phases: [@Sendable () -> any LightroomImportPhase]

    private var sheet: LightroomImportSheetController?
    private var progressController: LightroomImportProgressController?
    private var summaryTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    private var catalog: LightroomCatalog?

    private static let logger = Logger(subsystem: "net.pixegen.PixelLoupe", category: "LightroomImport")

    /// `completion` is called once with the new catalog and its report, or with `nil`s if the
    /// import was cancelled or failed.
    init(
        parentWindow: NSWindow?,
        phases: [@Sendable () -> any LightroomImportPhase] = LightroomImporter.defaultPhases,
        completion: @escaping (CatalogStore?, LightroomImportReport?) -> Void
    ) {
        self.parentWindow = parentWindow
        self.phases = phases
        self.completion = completion
    }

    /// Where the open panel starts: `~/Pictures/Lightroom`, where Lightroom keeps catalogs by default.
    static var defaultDirectory: URL? {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        let lightroom = pictures?.appending(path: "Lightroom", directoryHint: .isDirectory)
        if let lightroom, FileManager.default.fileExists(atPath: lightroom.path(percentEncoded: false)) { return lightroom }
        return pictures
    }

    static let catalogType = UTType(filenameExtension: "lrcat") ?? .database

    /// Launch argument (`-PixelLoupeLightroomCatalog <path>`) that skips the open panel, used by UI tests.
    private static let testCatalogKey = "PixelLoupeLightroomCatalog"

    func start() {
        if let path = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[Self.testCatalogKey] as? String {
            open(URL(filePath: path), access: .direct)
            return
        }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Lightroom Catalog")
        panel.message = String(localized: "Choose a Lightroom Classic catalog.")
        panel.prompt = String(localized: "Choose")
        panel.allowedContentTypes = [Self.catalogType]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = Self.defaultDirectory
        guard panel.runModal() == .OK, let url = panel.url else {
            completion(nil, nil)
            return
        }
        open(url, access: .direct)
    }

    // MARK: - Reading the catalog

    @concurrent
    private static func openCatalog(_ url: URL, access: LightroomCatalogAccess) async throws -> LightroomCatalog {
        try LightroomCatalog(url: url, access: access)
    }

    @concurrent
    private static func readSummary(_ catalog: LightroomCatalog) async throws -> LightroomCatalogSummary {
        try catalog.summary()
    }

    @concurrent
    private static func rootFolderPaths(_ catalog: LightroomCatalog) async -> [String] {
        ((try? catalog.rootFolders()) ?? []).map(\.absolutePath).filter { !$0.isEmpty }
    }

    /// Lightroom's root folders the app can't read yet: in the App Sandbox, until the user gives them (RAW-334).
    @concurrent
    private static func unreadableRoots(_ paths: [String]) async -> [String] {
        paths.filter { !AccessRequest.canRead(URL(filePath: $0, directoryHint: .isDirectory)) && FolderAccess.isMounted($0) }
    }

    @concurrent
    private static func countMissingFiles(_ catalog: LightroomCatalog) async throws -> Int {
        try catalog.countMissingFiles()
    }

    private func open(_ url: URL, access: LightroomCatalogAccess) {
        Task {
            do {
                let catalog = try await Self.openCatalog(url, access: access)
                self.catalog = catalog
                // Before the summary counts missing files, which it can't see in folders it can't read.
                await requestAccessToRootFolders(of: catalog)
                showSummary(of: catalog, from: url)
            } catch LightroomCatalogError.openInLightroom {
                offerSnapshot(of: url)
            } catch {
                report(error)
                completion(nil, nil)
            }
        }
    }

    /// Asks for the root folders of the catalog's photos that the app can't read, so the import finds them and the new
    /// catalog's folders keep bookmarks to them. Outside the sandbox every folder can be read and nothing is asked.
    private func requestAccessToRootFolders(of catalog: LightroomCatalog) async {
        var roots = await Self.unreadableRoots(await Self.rootFolderPaths(catalog))
        guard !roots.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = roots.count == 1
            ? String(localized: "Give PixelLoupe access to “\(FileManager.default.displayName(atPath: roots[0]))”?")
            : String(localized: "Give PixelLoupe access to the \(roots.count) folders this catalog’s photos are in?")
        alert.informativeText = String(localized: "Lightroom keeps the photos in this catalog in folders PixelLoupe hasn’t been given yet. Choose each folder (or a folder that holds them) so the photos can be imported. Photos in folders you skip are imported as missing.")
        alert.addButton(withTitle: String(localized: "Choose Folders…"))
        alert.addButton(withTitle: String(localized: "Skip"))
        let response: NSApplication.ModalResponse
        if let parentWindow, parentWindow.attachedSheet == nil {
            response = await alert.beginSheetModal(for: parentWindow)
        } else {
            response = alert.runModal()
        }
        guard response == .alertFirstButtonReturn else { return }
        while let root = roots.first {
            let url = URL(filePath: root, directoryHint: .isDirectory)
            let message = String(localized: "Choose “\(FileManager.default.displayName(atPath: root))” to import the Lightroom photos in it.")
            guard let granted = await AccessRequest.folder(url, message: message, in: parentWindow) else { break }
            // Access from the panel lasts while the app runs; the new catalog's folders get their bookmarks as they're saved.
            roots.removeAll { SecurityScopedBookmark.url(URL(filePath: $0), isWithin: granted) }
        }
    }

    private func offerSnapshot(of url: URL) {
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(url.lastPathComponent)” is open in Lightroom Classic")
        alert.informativeText = String(localized: "Quit Lightroom Classic and try again, or import a snapshot: a copy of the catalog as Lightroom has it right now. Lightroom’s own files are not changed.")
        alert.addButton(withTitle: String(localized: "Import Snapshot"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let proceed = { [self] (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn {
                open(url, access: .snapshot)
            } else {
                completion(nil, nil)
            }
        }
        if let parentWindow {
            alert.beginSheetModal(for: parentWindow, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    private func showSummary(of catalog: LightroomCatalog, from url: URL) {
        let sheet = LightroomImportSheetController(sourceURL: url) { [weak self] request in
            guard let self else { return }
            self.sheet = nil
            if let request {
                self.beginImport(request, sourceURL: url)
            } else {
                self.abandon()
            }
        }
        self.sheet = sheet
        sheet.present(over: parentWindow)

        summaryTask = Task {
            do {
                var summary = try await Self.readSummary(catalog)
                sheet.show(summary)
                summary.missingFiles = try await Self.countMissingFiles(catalog)
                sheet.show(summary)
                self.summary = summary
            } catch is CancellationError {
            } catch {
                report(error)
            }
        }
    }

    private var summary: LightroomCatalogSummary?

    /// Stops the background summary so the catalog isn't read from two tasks.
    private func stopSummary() async {
        summaryTask?.cancel()
        await summaryTask?.value
        summaryTask = nil
    }

    private func abandon() {
        Task {
            await stopSummary()
            catalog?.close()
            catalog = nil
            completion(nil, nil)
        }
    }

    // MARK: - Importing

    private func beginImport(_ request: LightroomImportRequest, sourceURL: URL) {
        importTask = Task { [self] in
            await stopSummary()
            guard let catalog else { return }
            let store: CatalogStore
            do {
                store = try CatalogStore.create(at: request.packageURL, info: request.info)
            } catch {
                report(error)
                catalog.close()
                self.catalog = nil
                completion(nil, nil)
                return
            }

            var summary = self.summary
            if summary == nil { summary = try? catalog.summary() }
            let progress = LightroomImportProgressController(catalogName: sourceURL.deletingPathExtension().lastPathComponent)
            progress.onCancel = { [weak self] in self?.importTask?.cancel() }
            progressController = progress
            progress.present(over: parentWindow)

            do {
                let result = try await LightroomImporter.run(
                    catalog: catalog, sourceName: sourceURL.lastPathComponent, summary: summary ?? LightroomCatalogSummary(),
                    into: store.newBackgroundContext(), packageURL: request.packageURL,
                    phases: request.importsHistory ? phases + [{ LightroomHistoryPhase() }] : phases,
                    progress: { value in Task { @MainActor in progress.update(value) } })
                progress.dismiss()
                progressController = nil
                catalog.close()
                self.catalog = nil
                // Lightroom's own smart collections (Five Stars, Past Month…) came across, so PixelLoupe's
                // starter set would only duplicate them.
                store.viewState.createdDefaultCollections = true
                Self.queuePreviews(request, in: store)
                completion(store, result)
            } catch {
                progress.dismiss()
                progressController = nil
                store.closeAndDelete()
                catalog.close()
                self.catalog = nil
                if !(error is CancellationError) {
                    Self.logger.error("Lightroom import failed: \(error.localizedDescription, privacy: .public)")
                    report(error)
                }
                completion(nil, nil)
            }
        }
    }

    /// Build Previews and Build Smart Previews from the sheet: every imported photo is queued, and the builders
    /// start once the catalog window opens, with progress under the grid.
    static func queuePreviews(_ request: LightroomImportRequest, in store: CatalogStore) {
        guard request.previews == .standard || request.buildsSmartPreviews else { return }
        let fetch = Photo.fetchRequest()
        fetch.fetchBatchSize = 500
        guard let photos = try? store.viewContext.fetch(fetch), !photos.isEmpty else { return }
        if request.buildsSmartPreviews { store.smartPreviewBuilder.build(photos) }
        if request.previews == .standard { store.standardPreviewBuilder.build(photos) }
    }

    private func report(_ error: Error) {
        let alert = NSAlert(error: error)
        if let parentWindow, parentWindow.attachedSheet == nil {
            alert.beginSheetModal(for: parentWindow)
        } else {
            alert.runModal()
        }
    }
}
