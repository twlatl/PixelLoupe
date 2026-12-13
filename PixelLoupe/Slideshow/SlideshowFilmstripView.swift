import AppKit
import SwiftUI

/// The Slideshow window's slides in order. Click one to show it, drag to reorder, ⌫ to remove, and Add Photos at
/// the end adds the main window's selection.
final class SlideshowFilmstripView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate {
    private static let dragType = NSPasteboard.PasteboardType("net.pixegen.PixelLoupe.slideshow-slide")

    private let model: SlideshowModel
    private let thumbnails: ThumbnailStore
    private let collectionView = StripCollectionView()
    private var dragged = IndexSet()
    /// Off while the video is written: the slides can be looked through but not changed.
    var isEnabled = true

    private final class StripCollectionView: NSCollectionView {
        var onDelete: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.specialKey == .delete || event.specialKey == .deleteForward {
                onDelete?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    init(model: SlideshowModel, thumbnails: ThumbnailStore) {
        self.model = model
        self.thumbnails = thumbnails
        super.init(frame: .zero)

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = SlideshowFilmstripItem.size
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(SlideshowFilmstripItem.self, forItemWithIdentifier: SlideshowFilmstripItem.identifier)
        collectionView.registerForDraggedTypes([Self.dragType])
        collectionView.setDraggingSourceOperationMask(.move, forLocal: true)
        collectionView.setAccessibilityIdentifier("slideshowFilmstrip")
        collectionView.setAccessibilityLabel(String(localized: "Slides"))
        collectionView.onDelete = { [weak self] in self?.removeSelected(nil) }
        let menu = NSMenu()
        menu.delegate = self
        collectionView.menu = menu

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let addButton = NSHostingView(rootView: SlideshowAddPhotosTile(model: model))
        for view in [scrollView, addButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            addButton.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: 8),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            addButton.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 96),
            addButton.heightAnchor.constraint(equalToConstant: SlideshowFilmstripItem.size.height),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The slides or their settings changed.
    func reload() {
        collectionView.reloadData()
        showCurrent()
    }

    /// Selects the slide on screen and scrolls to it.
    func showCurrent() {
        guard model.slides.indices.contains(model.index) else { return }
        let path = IndexPath(item: model.index, section: 0)
        guard !collectionView.selectionIndexPaths.contains(path) else { return }
        collectionView.selectionIndexPaths = [path]
        collectionView.animator().scrollToItems(at: [path], scrollPosition: .nearestVerticalEdge)
    }

    @objc private func removeSelected(_ sender: Any?) {
        guard isEnabled else { return }
        model.remove(at: IndexSet(collectionView.selectionIndexPaths.map(\.item)))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard isEnabled, let window = collectionView.window else { return }
        let point = collectionView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard let path = collectionView.indexPathForItem(at: point) else { return }
        if !collectionView.selectionIndexPaths.contains(path) {
            collectionView.selectionIndexPaths = [path]
            model.show(path.item)
        }
        let item = menu.addItem(withTitle: String(localized: "Remove from Slideshow"), action: #selector(removeSelected(_:)),
                                keyEquivalent: "")
        item.target = self
    }

    // MARK: Data

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        model.slides.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: SlideshowFilmstripItem.identifier, for: indexPath)
        if let item = item as? SlideshowFilmstripItem, model.slides.indices.contains(indexPath.item) {
            let next: String? = indexPath.item == model.slides.count - 1 ? nil
                : model.settings.transitionMode == .kenBurns ? "arrow.up.left.and.arrow.down.right" : "arrow.right"
            item.show(model.slides[indexPath.item], number: indexPath.item + 1, seconds: model.slideDuration,
                      transitionSymbol: next, thumbnails: thumbnails)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if let path = indexPaths.min() { model.show(path.item) }
    }

    // MARK: Reordering

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        let item = NSPasteboardItem()
        item.setString(String(indexPath.item), forType: Self.dragType)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        dragged = IndexSet(indexPaths.map(\.item))
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard isEnabled, draggingInfo.draggingSource as? NSCollectionView === collectionView else { return [] }
        dropOperation.pointee = .before
        return .move
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        model.move(dragged, to: indexPath.item)
        dragged = []
        return true
    }
}

/// The tile after the last slide, which adds the main window's selection.
private struct SlideshowAddPhotosTile: View {
    var model: SlideshowModel

    var body: some View {
        Button {
            model.addSelection()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus.circle").font(.title).accessibilityHidden(true)
                Text("Add Photos").font(.subheadline)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isExporting)
        .help("Add the photos selected in the main window")
        .accessibilityIdentifier("slideshowAddPhotos")
    }
}

/// A slide in the strip: its thumbnail, number and seconds.
final class SlideshowFilmstripItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("SlideshowFilmstripItem")
    /// The card, and after it room for the transition's symbol.
    static let size = NSSize(width: 148, height: 100)
    private static let symbolWidth: CGFloat = 20

    private let card = NSView()
    private let transition = NSImageView()

    private let thumbnail = NSImageView()
    private let numberLabel = NSTextField(labelWithString: "")
    private let secondsLabel = NSTextField(labelWithString: "")
    private var shownID: UUID?
    private var loading: Task<Void, Never>?

    override func loadView() {
        let view = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        transition.contentTintColor = .tertiaryLabelColor
        for subview in [card, transition] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.symbolWidth),
            card.topAnchor.constraint(equalTo: view.topAnchor),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            transition.centerXAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.symbolWidth / 2 + 4),
            transition.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        for label in [numberLabel, secondsLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            label.textColor = .secondaryLabelColor
        }
        for subview in [thumbnail, numberLabel, secondsLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            thumbnail.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            thumbnail.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            thumbnail.bottomAnchor.constraint(equalTo: numberLabel.topAnchor, constant: -4),
            numberLabel.leadingAnchor.constraint(equalTo: thumbnail.leadingAnchor),
            numberLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            secondsLabel.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor),
            secondsLabel.bottomAnchor.constraint(equalTo: numberLabel.bottomAnchor),
        ])
        self.view = view
        updateBackground()
    }

    func show(_ photo: ContactSheetPhoto, number: Int, seconds: Double, transitionSymbol: String?, thumbnails: ThumbnailStore) {
        transition.image = transitionSymbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        numberLabel.stringValue = "\(number)"
        secondsLabel.stringValue = String(localized: "\(seconds, specifier: "%.1f") s")
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel(String(localized: "Slide \(number), \(photo.title ?? photo.fileName)"))
        let id = photo.id
        guard id != shownID else { return }
        shownID = id
        loading?.cancel()
        thumbnail.image = nil
        func set(_ image: CGImage) { thumbnail.image = NSImage(cgImage: image, size: .zero) }
        if let image = thumbnails.cachedImage(for: id) {
            set(image)
        } else {
            loading = Task { [weak self] in
                guard let image = await thumbnails.image(for: id), self?.shownID == id else { return }
                set(image)
            }
        }
    }

    override var isSelected: Bool {
        didSet { updateBackground() }
    }

    private func updateBackground() {
        guard isViewLoaded else { return }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = (isSelected ? NSColor.unemphasizedSelectedContentBackgroundColor
                                                      : .quaternarySystemFill).cgColor
            card.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
        }
        card.layer?.borderWidth = isSelected ? 2 : 0
    }
}
