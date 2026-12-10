import AppKit

extension CatalogWindowController {
    /// In the App Sandbox, asks for the folders the catalog's photos are in that the app can't reach and has no
    /// bookmark for (a catalog made outside the sandbox, or one whose folders were moved), one open panel each
    /// (RAW-334). Not Now leaves those photos missing until the catalog is opened again.
    func requestFolderAccessIfNeeded() {
        let needs = store.folderAccess.needingAccess
        guard !needs.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = needs.count == 1
            ? String(localized: "PixelLoupe needs permission to read “\(needs[0].name)”")
            : String(localized: "PixelLoupe needs permission to read \(needs.count) folders")
        let names = needs.prefix(5).map { "• " + ($0.path as NSString).abbreviatingWithTildeInPath }
            + (needs.count > 5 ? [String(localized: "and \(needs.count - 5) more")] : [])
        alert.informativeText = String(localized: "Photos in this catalog are in folders PixelLoupe hasn’t been given yet:\n\n")
            + names.joined(separator: "\n")
            + "\n\n" + String(localized: "Choose each folder (or a folder that holds them) to give PixelLoupe access. You’ll only be asked once.")
        alert.addButton(withTitle: String(localized: "Grant Access…"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await self?.grantFolderAccess() }
        }
    }

    private func grantFolderAccess() async {
        var granted = 0
        // One panel per folder still needed: choosing a folder that holds several covers them all.
        while let need = store.folderAccess.needingAccess.first {
            let message = need.kind == .storage
                ? String(localized: "Choose “\(need.name)”, where this catalog copies imported photos, to give PixelLoupe access to it.")
                : String(localized: "Choose “\(need.name)” to give PixelLoupe access to the photos in it.")
            guard let url = await AccessRequest.folder(need.url, message: message, in: window) else { break }
            granted += store.folderAccess.grant(url)
        }
        if granted > 0 { store.availability.refresh() }
    }
}
