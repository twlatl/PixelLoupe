import AppKit
import CoreData

/// Develop's Reference View (RAW-353), as Lightroom's: a Reference photo held still on the left, beside the Active
/// photo being developed on the right.
struct ReferenceView: Equatable {
    /// The Reference photo; `nil` until one is dragged in from the filmstrip.
    var photoID: NSManagedObjectID?
}

/// Reference View's left side. The photo can be zoomed and panned (on its own, apart from the Active photo) and
/// nothing else; drop a photo from the filmstrip or grid on it to replace it.
final class ReferencePaneView: NSView {
    private let store: CatalogStore
    private let viewer: PhotoViewer
    private let prompt = NSTextField(wrappingLabelWithString: String(localized: "Drag & drop a photo from the Filmstrip to set the Reference Photo."))
    private let title = NSTextField(labelWithString: String(localized: "Reference"))
    private let closeButton = NSButton()

    private(set) var photoID: NSManagedObjectID?
    var onClose: () -> Void = {}

    init(store: CatalogStore) {
        self.store = store
        viewer = PhotoViewer(store: store, inset: 0)
        super.init(frame: .zero)
        viewer.zoom = PhotoZoom()
        viewer.onZoomChange = { [weak viewer] zoom in viewer?.zoom = zoom }
        // Locate… acts on the Active photo, so it isn't offered here.
        viewer.showsLocateButton = false
        viewer.setAccessibilityIdentifier("referencePhoto")

        prompt.textColor = .secondaryLabelColor
        prompt.alignment = .center
        prompt.setAccessibilityIdentifier("referencePrompt")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .secondaryLabelColor
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = String(localized: "Close Reference View (⇧R)")
        closeButton.setAccessibilityLabel(String(localized: "Close Reference View"))
        closeButton.setAccessibilityIdentifier("referenceClose")
        closeButton.target = self
        closeButton.action = #selector(close(_:))

        for view in [viewer, prompt, title, closeButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            closeButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            closeButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewer.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            viewer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewer.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewer.bottomAnchor.constraint(equalTo: bottomAnchor),
            prompt.centerYAnchor.constraint(equalTo: viewer.centerYAnchor),
            prompt.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            prompt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
        ])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ id: NSManagedObjectID?) {
        if id != photoID {
            photoID = id
            viewer.zoom = PhotoZoom()
        }
        viewer.show(id)
        prompt.isHidden = id != nil
    }

    @objc private func close(_ sender: Any?) {
        onClose()
    }
}

/// Develop's matte, which in Reference View takes photos dragged from the filmstrip: dropped left of the Active
/// photo's canvas they become the Reference photo, otherwise the Active photo.
final class DevelopMatteView: MatteView {
    /// Whether drops are taken (only in Reference View).
    var acceptsPhotos = false
    /// A photo dropped at this point (view coordinates).
    var onDropPhoto: (NSManagedObjectID, CGPoint) -> Void = { _, _ in }
    private let store: CatalogStore

    init(store: CatalogStore) {
        self.store = store
        super.init(frame: .zero)
        registerForDraggedTypes([.pixelLoupePhotos])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func operation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        acceptsPhotos && !PhotoDrag.objectIDs(from: sender.draggingPasteboard, store: store).isEmpty ? .copy : []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(sender) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard acceptsPhotos, let id = PhotoDrag.objectIDs(from: sender.draggingPasteboard, store: store).first else { return false }
        onDropPhoto(id, convert(sender.draggingLocation, from: nil))
        return true
    }
}
