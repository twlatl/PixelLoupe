import AppKit
import CoreData

/// The right-click menu on a photo, in the grid and the filmstrip, ordered as Lightroom's is (RAW-355).
///
/// Ratings, flags, labels, keywords and Show in Finder are handled by the grid; everything else by the catalog
/// window, along the responder chain.
extension GridViewController {
    /// `clickedPhoto`: the photo the menu was opened on (Sync Settings copies from it). `windowController`: the
    /// catalog window, for callers outside the grid, which isn't in the window while Develop is showing.
    /// With `filmstripOptions` (the filmstrip's View Options submenu) it's the filmstrip's menu: Set as Reference
    /// Photo and Lock to Second Window come first, and the submenu takes View Options…'s place (RAW-354).
    func contextMenu(clickedPhoto: NSManagedObjectID? = nil, windowController: CatalogWindowController? = nil,
                     filmstripOptions: NSMenu? = nil) -> NSMenu {
        let windowController = windowController ?? view.window?.windowController as? CatalogWindowController
        let photos = editing.photos(state.selectedPhotoIDs)
        let target = clickedPhoto ?? state.selectedPhotoIDs.first
        let clicked = target.flatMap { editing.photos([$0]).first }
        let menu = NSMenu()

        /// An item the catalog window handles, for the photo clicked.
        func item(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.representedObject = target
            return item
        }
        func submenu(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            return item
        }

        let open = [item(String(localized: "Open in Loupe"), #selector(PixelLoupeActions.openInLoupe(_:))),
                    item(String(localized: "Open in Compare"), #selector(PixelLoupeActions.openInCompare(_:)))]
        let openReference = item(String(localized: "Open in Reference View"), #selector(PixelLoupeActions.openInReferenceView(_:)))
        let setReference = item(String(localized: "Set as Reference Photo"), #selector(PixelLoupeActions.setAsReferencePhoto(_:)))
        let lock = item(String(localized: "Lock to Second Window"), #selector(PixelLoupeActions.lockToSecondWindow(_:)),
                        key: "\r", modifiers: [.shift, .command])
        let sections = filmstripOptions == nil
            ? [open, [openReference, setReference], [lock]]
            : [[setReference], [lock], open, [openReference]]
        for section in sections {
            section.forEach(menu.addItem)
            menu.addItem(.separator())
        }

        let reveal = NSMenuItem(title: String(localized: "Show in Finder"), action: #selector(revealInFinder(_:)), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        // Only on a photo whose file can't be found; like Photo ▸ Locate Missing Photo…, for the photo clicked
        // rather than the first missing one selected.
        if let clickedPhoto, let photo = clicked, store.availability.isMissing(photo.id) {
            let locate = item(String(localized: "Locate Missing Photo…"), #selector(PixelLoupeActions.locateMissingPhoto(_:)))
            locate.representedObject = clickedPhoto
            locate.setAccessibilityIdentifier("contextLocateMissingPhoto")
            menu.addItem(locate)
        }
        menu.addItem(item(String(localized: "Go to Folder in Library"), #selector(PixelLoupeActions.goToFolderInLibrary(_:))))
        if let windowController, let clicked {
            menu.addItem(submenu(String(localized: "Go to Collection"), windowController.goToCollectionMenu(for: clicked)))
        }
        menu.addItem(.separator())

        // Handled by the catalog window, like the Photo menu's.
        menu.addItem(MainMenu.editInItem())
        menu.addItem(MainMenu.photoMergeItem())
        menu.addItem(MainMenu.enhanceItem())
        menu.addItem(item(String(localized: "Render to DNG"), #selector(PixelLoupeActions.renderToDNG(_:))))
        menu.addItem(.separator())

        let flags = Set(photos.map(\.photoFlag))
        let flagMenu = NSMenu(title: String(localized: "Set Flag"))
        for item in RatingFormatter.flagItems(target: self) {
            item.state = flags == [PhotoFlag(rawValue: Int16(item.tag)) ?? .unflagged] ? .on : .off
            flagMenu.addItem(item)
        }
        menu.addItem(submenu(flagMenu.title, flagMenu))

        let ratings = Set(photos.map(\.rating))
        let ratingMenu = NSMenu(title: String(localized: "Set Rating"))
        for item in RatingFormatter.ratingItems(target: self) {
            if item.action == #selector(setRatingFromMenu(_:)) { item.state = ratings == [Int16(item.tag)] ? .on : .off }
            ratingMenu.addItem(item)
        }
        menu.addItem(submenu(ratingMenu.title, ratingMenu))

        let labels = Set(photos.map(\.label))
        let labelMenu = NSMenu(title: String(localized: "Set Color Label"))
        for label in ColorLabel.allCases {
            let item = NSMenuItem(title: label.title, action: #selector(setColorLabelFromMenu(_:)), keyEquivalent: "")
            item.tag = Int(label.rawValue)
            item.target = self
            item.state = labels == [label] ? .on : .off
            if label != .none {
                item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: label.title)?
                    .withSymbolConfiguration(.init(paletteColors: [label.color]))
            }
            labelMenu.addItem(item)
        }
        menu.addItem(submenu(labelMenu.title, labelMenu))
        menu.addItem(.separator())

        // Collections and publish services.
        if let windowController {
            let name = windowController.targetCollectionName
            let title = name == nil || name == CatalogWindowController.quickCollectionName
                ? String(localized: "Add to Quick Collection and Next")
                : String(localized: "Add to “\(name ?? "")” and Next")
            menu.addItem(item(title, #selector(PixelLoupeActions.addToTargetCollectionAndNext(_:)), key: "b", modifiers: .shift))
            menu.addItem(submenu(String(localized: "Add to Collection"), windowController.addToCollectionMenu()))
            if windowController.isShowingCollection {
                menu.addItem(NSMenuItem(title: String(localized: "Remove from Collection"), action: #selector(PixelLoupeActions.removeFromCollection(_:)), keyEquivalent: ""))
            }
            let services = windowController.addToPublishServiceMenu()
            if !services.items.isEmpty {
                menu.addItem(submenu(String(localized: "Add to Publish Service"), services))
            }
            if state.filter.scope.publishServiceID != nil {
                menu.addItem(NSMenuItem(title: state.filter.scope.publishAlbumID == nil ? String(localized: "Remove from Publish Service") : String(localized: "Remove from Album"),
                                        action: #selector(PixelLoupeActions.removeFromPublishService(_:)), keyEquivalent: ""))
            }
            menu.addItem(.separator())
        }

        menu.addItem(MainMenu.stackingItem())
        menu.addItem(NSMenuItem(title: String(localized: "Create Virtual Copy"), action: #selector(PixelLoupeActions.createVirtualCopy(_:)), keyEquivalent: ""))
        if photos.count == 1, photos[0].isVirtualCopy {
            menu.addItem(NSMenuItem(title: String(localized: "Set Copy as Master"), action: #selector(PixelLoupeActions.setCopyAsMaster(_:)), keyEquivalent: ""))
        }
        menu.addItem(.separator())

        let historyMenu = NSMenu(title: String(localized: "Clear History Steps"))
        for age in HistoryAge.allCases {
            let item = NSMenuItem(title: age.title, action: #selector(PixelLoupeActions.clearHistorySteps(_:)), keyEquivalent: "")
            item.tag = age.rawValue
            historyMenu.addItem(item)
        }
        menu.addItem(submenu(historyMenu.title, historyMenu))
        menu.addItem(.separator())

        if let windowController {
            let develop = submenu(String(localized: "Develop Settings"), windowController.developSettingsMenu(clickedPhoto: clickedPhoto))
            develop.setAccessibilityIdentifier("contextDevelopSettings")
            menu.addItem(develop)
            menu.addItem(.separator())
        }

        menu.addItem(item(String(localized: "Rotate Left (CCW)"), #selector(PixelLoupeActions.rotateLeft(_:)), key: "["))
        menu.addItem(item(String(localized: "Rotate Right (CW)"), #selector(PixelLoupeActions.rotateRight(_:)), key: "]"))
        menu.addItem(.separator())

        menu.addItem(submenu(String(localized: "Metadata"), metadataMenu(for: photos, clicked: target)))
        menu.addItem(submenu(String(localized: "Export"), exportMenu()))
        menu.addItem(.separator())
        menu.addItem(item(photos.count > 1 ? String(localized: "Email Photos…") : String(localized: "Email Photo…"),
                          #selector(PixelLoupeActions.emailPhotos(_:))))
        menu.addItem(.separator())
        // Handled (and confirmed) by the catalog window, like Photo ▸ Remove Photo.
        let remove = NSMenuItem(title: String(localized: "Remove Photo…"), action: #selector(PixelLoupeActions.removePhoto(_:)), keyEquivalent: "")
        remove.setAccessibilityIdentifier("contextRemovePhoto")
        menu.addItem(remove)
        menu.addItem(.separator())
        if let filmstripOptions {
            menu.addItem(submenu(filmstripOptions.title, filmstripOptions))
        } else {
            menu.addItem(NSMenuItem(title: String(localized: "View Options…"), action: #selector(PixelLoupeActions.showViewOptions(_:)), keyEquivalent: ""))
        }
        return menu
    }

    private func metadataMenu(for photos: [Photo], clicked: NSManagedObjectID?) -> NSMenu {
        let menu = NSMenu(title: String(localized: "Metadata"))
        // Handled by the catalog window: the cursor goes to the right sidebar's Keywords field.
        menu.addItem(NSMenuItem(title: String(localized: "Add Keywords…"), action: #selector(PixelLoupeActions.addKeywords(_:)), keyEquivalent: ""))
        let tagPaths = Set(photos.flatMap(\.tagPaths)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if !tagPaths.isEmpty {
            let removeMenu = NSMenu(title: String(localized: "Remove Keyword"))
            for path in tagPaths {
                let item = NSMenuItem(title: path, action: #selector(removeTag(_:)), keyEquivalent: "")
                item.representedObject = path
                item.target = self
                removeMenu.addItem(item)
            }
            let removeItem = NSMenuItem(title: removeMenu.title, action: nil, keyEquivalent: "")
            removeItem.submenu = removeMenu
            menu.addItem(removeItem)
        }
        menu.addItem(.separator())
        let copy = NSMenuItem(title: String(localized: "Copy Metadata"), action: #selector(PixelLoupeActions.copyMetadata(_:)), keyEquivalent: "")
        copy.representedObject = clicked
        menu.addItem(copy)
        menu.addItem(NSMenuItem(title: String(localized: "Paste Metadata"), action: #selector(PixelLoupeActions.pasteMetadata(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "Read Metadata from File"), action: #selector(PixelLoupeActions.readMetadataFromFile(_:)), keyEquivalent: ""))
        return menu
    }

    /// File ▸ Export's commands.
    private func exportMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Export"))
        menu.addItem(NSMenuItem(title: String(localized: "Export…"), action: #selector(PixelLoupeActions.exportPhotos(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "Export with Previous"), action: #selector(PixelLoupeActions.exportWithPrevious(_:)), keyEquivalent: ""))
        let presets = NSMenuItem(title: String(localized: "Export with Preset"), action: nil, keyEquivalent: "")
        presets.submenu = NSMenu(title: presets.title)
        presets.submenu?.delegate = ExportPresetsMenu.shared
        ExportPresetsMenu.shared.menuNeedsUpdate(presets.submenu!)
        menu.addItem(presets)
        return menu
    }
}
