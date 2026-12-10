import AppKit
import CoreData

/// Publish services in the catalog window: Window ▸ Publishing Manager… (RAW-178), and adding photos to
/// services, Publish, its progress and its results (RAW-179).
extension CatalogWindowController {
    @objc func showPublishingManager(_ sender: Any?) {
        if let publishingManager {
            publishingManager.showWindow(nil)
            return
        }
        let controller = PublishingManagerWindowController(model: PublishingManagerModel(context: store.viewContext))
        controller.onClose = { [weak self] in self?.publishingManager = nil }
        publishingManager = controller
        controller.showWindow(nil)
    }

    /// A publish service's Edit Settings…: the Publishing Manager, with that service selected.
    @objc func editPublishService(_ sender: Any?) {
        guard let id = publishServiceID(from: sender) else { return }
        showPublishingManager(sender)
        publishingManager?.select(serviceID: id)
    }

    /// The service a menu item names, else the one the grid shows.
    private func publishServiceID(from sender: Any?) -> UUID? {
        (sender as? NSMenuItem)?.representedObject as? UUID ?? state.filter.scope.publishServiceID
    }

    // MARK: - Adding and removing photos

    /// Add to Publish Service ▸ (a service): the selected photos.
    @objc func addToPublishService(_ sender: Any?) {
        guard let id = (sender as? NSMenuItem)?.representedObject as? UUID else { return }
        PublishEditing(store: store).add(state.selectedPhotoIDs, to: id)
    }

    /// Remove from Publish Service: the selected photos, from the service the grid shows.
    /// Viewing an album, they're taken out of the album only (RAW-185).
    @objc func removeFromPublishService(_ sender: Any?) {
        if let albumID = state.filter.scope.publishAlbumID {
            PublishEditing(store: store).remove(state.selectedPhotoIDs, fromAlbum: albumID)
            return
        }
        guard let id = state.filter.scope.publishServiceID else { return }
        PublishEditing(store: store).remove(state.selectedPhotoIDs, from: id)
    }

    /// The Add to Publish Service submenu: every service.
    func addToPublishServiceMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Add to Publish Service"))
        for service in PublishService.all(in: store.viewContext) {
            let item = NSMenuItem(title: service.displayName, action: #selector(addToPublishService(_:)), keyEquivalent: "")
            item.representedObject = service.id
            menu.addItem(item)
        }
        return menu
    }

    // MARK: - The service's menu (RAW-184)

    /// Reset Export Status: once confirmed, every photo in the service is New again.
    @objc func resetPublishStatus(_ sender: Any?) {
        guard let id = publishServiceID(from: sender), let service = PublishService.with(id: id, in: store.viewContext),
              let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Reset the export status of “\(service.displayName)”?")
        alert.informativeText = service.kind == .hardDrive
            ? String(localized: "Every photo in it will be New, as if it had never been published. Nothing is removed from its folder, so the next Publish adds another copy of each photo that’s still there.")
            : String(localized: "Every photo in it will be New, as if it had never been published. Nothing is removed from \(service.kind.title), so the next Publish adds another copy of each photo that’s still there.")
        alert.addButton(withTitle: String(localized: "Reset"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            service.resetPublishStatus()
            store.viewContext.undoManager?.setActionName(String(localized: "Reset Export Status"))
            store.save()
        }
    }

    /// Mark to Republish: every published photo in the service is Modified.
    @objc func markToRepublish(_ sender: Any?) {
        guard let id = publishServiceID(from: sender), let service = PublishService.with(id: id, in: store.viewContext) else { return }
        service.markAllForRepublish()
        store.viewContext.undoManager?.setActionName(String(localized: "Mark to Republish"))
        store.save()
    }

    /// Auto Stack… on a service: shows the service, then Auto Stack on its photos (or the selected ones).
    @objc func autoStackPublishService(_ sender: Any?) {
        guard let id = publishServiceID(from: sender) else { return }
        if state.filter.scope.publishServiceID != id {
            state.filter.scope = .publishService(id: id)
        }
        rootViewController.main.inspector.showAutoStack()
    }

    /// Add Color Label to Service ▸ (a label); the item's tag is the label.
    @objc func setPublishServiceColorLabel(_ sender: NSMenuItem) {
        guard let id = publishServiceID(from: sender), let service = PublishService.with(id: id, in: store.viewContext),
              let label = ColorLabel(rawValue: Int16(sender.tag)), service.label != label else { return }
        service.label = label
        store.viewContext.undoManager?.setActionName(String(localized: "Service Color Label"))
        store.save()
    }

    /// Show in Flickr (the account's photostream), or Show in Finder (a Hard Drive service's folder).
    @objc func showPublishServiceLocation(_ sender: Any?) {
        guard let id = publishServiceID(from: sender) else { return }
        PublishService.with(id: id, in: store.viewContext)?.location().map { _ = NSWorkspace.shared.open($0) }
    }

    // MARK: - Publish

    /// Publishes a service: its new and modified photos, and (once confirmed) removes its deleted ones.
    @objc func publishNow(_ sender: Any?) {
        guard publishTask == nil, let id = publishServiceID(from: sender),
              let service = PublishService.with(id: id, in: store.viewContext) else { return }
        service.pruneUnpublishedOrphans()
        let removals = service.entries(in: .deleted).count { $0.remoteID != nil }
        guard removals > 0, let window else { return startPublish(service) }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove \(removals) photos from \(service.displayName)?")
        alert.informativeText = service.kind == .hardDrive
            ? String(localized: "Their published files are moved to the Trash. The photos stay in your catalog.")
            : String(localized: "They’re deleted from \(service.kind.title), with their comments and favorites. The photos stay in your catalog.")
        alert.addButton(withTitle: String(localized: "Publish"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.startPublish(service) }
        }
    }

    @objc func cancelPublish(_ sender: Any?) {
        publishTask?.cancel()
    }

    private func startPublish(_ service: PublishService) {
        state.publishingServiceName = service.displayName
        state.publishStatus = LibraryState.ImportStatus(completed: 0, total: 0)
        publishTask = Task { [weak self] in
            guard let self else { return }
            let result = await PublishRun.run(service, store: store) { [weak self] completed, total in
                self?.state.publishStatus = LibraryState.ImportStatus(completed: completed, total: total)
            }
            publishTask = nil
            state.publishStatus = nil
            if !result.failures.isEmpty || result.stopReason != nil, let window {
                Self.publishSummary(result, service: service.displayName).beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    /// What went wrong in a Publish.
    static func publishSummary(_ result: PublishRun.Result, service: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let reason = result.stopReason {
            alert.messageText = String(localized: "Publishing to \(service) stopped.")
            alert.informativeText = reason + (result.published > 0 ? "\n\n" + String(localized: "\(result.published) published before it stopped.") : "")
            return alert
        }
        let failed = result.failures.count
        alert.messageText = String(localized: "\(failed) photos couldn’t be published to \(service).")
        let listed = result.failures.prefix(10).joined(separator: "\n")
        alert.informativeText = listed + (failed > 10 ? "\n" + String(localized: "…and \(failed - 10) more.") : "")
            + "\n\n" + String(localized: "They’re marked in the grid, and the next Publish tries them again.")
        return alert
    }

    /// Enabling for the publishing items; nil for other items.
    func validatePublishItem(_ item: any NSValidatedUserInterfaceItem) -> Bool? {
        switch item.action {
        case #selector(publishNow(_:)):
            guard publishTask == nil, let id = publishServiceID(from: item),
                  let service = PublishService.with(id: id, in: store.viewContext) else { return false }
            return PublishGroups(service: service, photoIDs: service.publishedPhotos.compactMap { $0.photo?.objectID },
                                 context: store.viewContext).hasWork
        case #selector(resetPublishStatus(_:)):
            guard publishTask == nil, window?.attachedSheet == nil, let id = publishServiceID(from: item),
                  let service = PublishService.with(id: id, in: store.viewContext) else { return false }
            return !service.publishedPhotos.isEmpty
        case #selector(markToRepublish(_:)):
            guard publishTask == nil, let id = publishServiceID(from: item) else { return false }
            return PublishService.with(id: id, in: store.viewContext)?.hasPublishedPhotos ?? false
        case #selector(autoStackPublishService(_:)):
            return publishServiceID(from: item) != nil && window?.attachedSheet == nil
        case #selector(setPublishServiceColorLabel(_:)):
            return publishServiceID(from: item) != nil
        case #selector(showPublishServiceLocation(_:)):
            guard let id = publishServiceID(from: item) else { return false }
            return PublishService.with(id: id, in: store.viewContext)?.location() != nil
        case #selector(cancelPublish(_:)):
            return publishTask != nil
        case #selector(editPublishService(_:)):
            return publishServiceID(from: item) != nil
        case #selector(addToPublishService(_:)):
            return !state.selectedPhotoIDs.isEmpty
        case #selector(removeFromPublishService(_:)):
            // A smart album's photos are its rules' to choose.
            if case .publishAlbum(_, _, .some) = state.filter.scope { return false }
            return state.filter.scope.publishServiceID != nil && !state.selectedPhotoIDs.isEmpty
        default:
            return nil
        }
    }
}
