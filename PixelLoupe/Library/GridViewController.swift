import AppKit
import CoreData

/// The Library photo grid.
///
/// Backed by an `NSFetchedResultsController` whose diffable snapshots drive an
/// `NSCollectionViewDiffableDataSource`, so imports, filter changes and re-sorting animate
/// without reloading the whole grid. Rows are batch-faulted to keep memory flat for large catalogs.
final class GridViewController: NSViewController, NSCollectionViewDelegate, NSFetchedResultsControllerDelegate,
                                NSMenuItemValidation, PhotoCollectionViewDelegate, PhotoGridCellActions {
    private let store: CatalogStore
    private let state: LibraryState
    private let collectionView = PhotoCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private var dataSource: NSCollectionViewDiffableDataSource<String, NSManagedObjectID>!
    private var fetchedResultsController: NSFetchedResultsController<Photo>!
    private var isRefetching = false
    /// A publish service's photos grouped by state, while the grid shows one (RAW-179).
    private(set) var publishGroups: PublishGroups?
    /// The publish groups collapsed to their heading (for this window, until it closes).
    private(set) var collapsedPublishGroups: Set<PublishedPhoto.State> = []
    private var publishRegroupScheduled = false
    /// Called with the publish groups each time they change (nil when the grid leaves a publish service).
    var onPublishGroupsChange: ((PublishGroups?) -> Void)?
    private var editing: PhotoEditing { PhotoEditing(store: store) }

    init(store: CatalogStore, state: LibraryState) {
        self.store = store
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var preferredFirstResponder: NSResponder? { collectionView }

    override func loadView() {
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        // Photos drag onto collections in the sidebar.
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: true)
        // …and out of the app, as JPEGs (the Desktop, Finder, Mail…).
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.delegate = self
        collectionView.photoDelegate = self
        collectionView.register(PhotoGridItem.self, forItemWithIdentifier: PhotoGridItem.identifier)
        collectionView.setAccessibilityIdentifier("photoGrid")

        let scrollView = GridScrollView()
        scrollView.onWidthWillChange = { [weak self] in self?.holdSelectionPosition() }
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        // The grid floats on the matte, which follows the theme and the Matte Color setting.
        let matte = MatteView()
        matte.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: matte.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: matte.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: matte.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: matte.bottomAnchor),
        ])
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(gridWidthDidChange(_:)),
                                               name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        matte.onMatteChange = { [weak self] in self?.refreshCellColors() }
        view = matte
    }

    /// Where the active photo sat in view before the grid's width began changing (RAW-341).
    private var heldPosition: (photoID: NSManagedObjectID, offset: CGFloat, wasWhollyVisible: Bool)?
    private var hasAppeared = false
    /// The source the grid last showed, to tell switching to another from re-fetching this one (RAW-259).
    private var shownScope: LibraryFilter.Scope?
    /// Keeps the photo the catalog opened with centred while the window settles (RAW-258).
    private lazy var restoredSelectionPin = RestoredSelectionPin(collectionView: collectionView, axis: .vertical) { [weak self] in
        self?.dataSource.indexPath(for: $0)
    }

    /// Centres the photo the catalog opened with; it stays pinned while the window settles.
    override func viewDidAppear() {
        super.viewDidAppear()
        guard !hasAppeared else { return }
        hasAppeared = true
        view.layoutSubtreeIfNeeded()
        restoredSelectionPin.centre()
        restoredSelectionPin.settle()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        updateItemSize()

        let thumbnails = store.thumbnails
        let context = store.viewContext
        let availability = store.availability
        dataSource = NSCollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, objectID in
            let item = collectionView.makeItem(withIdentifier: PhotoGridItem.identifier, for: indexPath)
            if let item = item as? PhotoGridItem, let photo = try? context.existingObject(with: objectID) as? Photo {
                item.configure(with: photo, thumbnails: thumbnails, isMissing: availability.isMissing(photo.id),
                               publishError: self?.publishGroups?.errors[objectID],
                               options: ViewOptions.shared.grid, index: self?.indexNumber(at: indexPath))
                item.cellView.actions = self
            }
            return item
        }
        collectionView.register(PublishSectionHeaderView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: PublishSectionHeaderView.identifier)
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: PublishSectionHeaderView.identifier, for: indexPath)
            let header = view as? PublishSectionHeaderView ?? PublishSectionHeaderView()
            self?.configure(header, section: indexPath.section)
            return header
        }

        let request = Photo.fetchRequest()
        request.fetchBatchSize = 300
        request.predicate = state.filter.predicate
        request.sortDescriptors = state.filter.sortDescriptors
        fetchedResultsController = NSFetchedResultsController(
            fetchRequest: request, managedObjectContext: context, sectionNameKeyPath: nil, cacheName: nil
        )
        fetchedResultsController.delegate = self
        shownScope = state.filter.scope
        refetch()
        restoredSelectionPin.pin(state.selectedPhotoIDs.first)

        state.addObserver(self) { [weak self] change in
            switch change {
            case .filter:
                self?.restoredSelectionPin.release()
                self?.refetch()
            case .thumbnailSize: self?.updateItemSize()
            case .selection:
                if self?.state.selectedPhotoIDs.first != self?.restoredSelectionPin.photoID { self?.restoredSelectionPin.release() }
                self?.followSelection()
            case .presentation: if self?.state.presentation == .grid { self?.scrollToSelection() }
            case .hoverTracking: self?.updateHoverTracking()
            default: break
            }
        }
        collectionView.registerForDraggedTypes([.pixelLoupePhotos])
        updateHoverTracking()
        NotificationCenter.default.addObserver(
            self, selector: #selector(viewOptionsDidChange(_:)),
            name: ViewOptions.didChangeNotification, object: ViewOptions.shared
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(contextObjectsDidChange(_:)),
            name: .NSManagedObjectContextObjectsDidChange, object: context
        )
        // Duplicate Detection marks photos with batch updates, which the fetched results don't see.
        NotificationCenter.default.addObserver(
            self, selector: #selector(duplicatesDidChange(_:)), name: DuplicateDetection.didMarkNotification, object: store
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(thumbnailDidUpdate(_:)),
            name: ThumbnailStore.didUpdateNotification, object: store.thumbnails
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(availabilityDidChange(_:)),
            name: FileAvailability.didChangeNotification, object: store.availability
        )
    }

    /// Reports the photo under the pointer while ``LibraryState/tracksHover`` is on.
    private func updateHoverTracking() {
        collectionView.onHover = state.tracksHover ? { [weak self] indexPath in
            guard let self else { return }
            state.hoveredPhotoID = indexPath.flatMap { self.dataSource.itemIdentifier(for: $0) }
        } : nil
    }

    /// Repaints cells after a theme or Matte Color change.
    private func refreshCellColors() {
        for item in collectionView.visibleItems() {
            item.view.needsDisplay = true
        }
    }

    /// Shows a re-rendered thumbnail after its photo is edited in Develop.
    @objc private func thumbnailDidUpdate(_ notification: Notification) {
        guard let id = notification.userInfo?["id"] as? UUID else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let objectID = dataSource.itemIdentifier(for: indexPath),
                  let photo = try? store.viewContext.existingObject(with: objectID) as? Photo,
                  photo.id == id,
                  let item = collectionView.item(at: indexPath) as? PhotoGridItem else { continue }
            configure(item, with: photo, at: indexPath, reloadThumbnail: true)
        }
    }

    // MARK: - Fetching

    @objc private func duplicatesDidChange(_ notification: Notification) {
        if state.filter.scope == .duplicates { refetch() }
    }

    private func refetch() {
        fetchedResultsController.fetchRequest.predicate = state.filter.predicate
        fetchedResultsController.fetchRequest.sortDescriptors = state.filter.sortDescriptors
        isRefetching = true
        defer { isRefetching = false }
        do {
            try fetchedResultsController.performFetch()
        } catch {
            NSApp.presentError(error)
        }
        apply(snapshot(of: customOrdered(fetchedResultsController.fetchedObjects?.map(\.objectID) ?? [])), animated: false)
    }

    /// The grid's photos in one section, or for a publish service, in a section for each of its groups.
    private func snapshot(of ids: [NSManagedObjectID]) -> NSDiffableDataSourceSnapshot<String, NSManagedObjectID> {
        var snapshot = NSDiffableDataSourceSnapshot<String, NSManagedObjectID>()
        guard let serviceID = state.filter.scope.publishServiceID,
              let service = PublishService.with(id: serviceID, in: store.viewContext) else {
            publishGroups = nil
            onPublishGroupsChange?(nil)
            layout.headerReferenceSize = .zero
            snapshot.appendSections([""])
            snapshot.appendItems(ids)
            return snapshot
        }
        let groups = PublishGroups(service: service, photoIDs: ids, context: store.viewContext)
        publishGroups = groups
        onPublishGroupsChange?(groups)
        layout.headerReferenceSize = NSSize(width: 0, height: PublishSectionHeaderView.height)
        for state in PublishedPhoto.State.allCases where groups.count(of: state) > 0 {
            let section = Self.section(for: state)
            snapshot.appendSections([section])
            if !collapsedPublishGroups.contains(state) {
                snapshot.appendItems(groups.groups.first { $0.state == state }?.photoIDs ?? [], toSection: section)
            }
        }
        return snapshot
    }

    /// Shows a publish group's heading: its title, count and whether it's collapsed.
    private func configure(_ header: PublishSectionHeaderView, section index: Int) {
        guard let section = dataSource.snapshot().sectionIdentifiers.dropFirst(index).first,
              let state = Self.publishState(forSection: section), let groups = publishGroups else { return }
        let orphans = state == .deleted && groups.deletedFromCatalog > 0
            ? String(localized: "\(groups.deletedFromCatalog.formatted()) no longer in the catalog") : nil
        header.show(state, count: groups.count(of: state), isCollapsed: collapsedPublishGroups.contains(state), note: orphans)
        header.onToggle = { [weak self] in self?.togglePublishGroup(state) }
    }

    /// Brings the visible headings' counts and the photos' error badges up to date after a regroup.
    /// (Not with the snapshot's `reloadSections`: reloading a group that's only now appearing, as Published
    /// does after the first Publish, makes the collection view throw.)
    private func refreshPublishDecorations() {
        guard publishGroups != nil else { return }
        let kind = NSCollectionView.elementKindSectionHeader
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
            guard let header = collectionView.supplementaryView(forElementKind: kind, at: indexPath) as? PublishSectionHeaderView else { continue }
            configure(header, section: indexPath.section)
        }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath),
                  let item = collectionView.item(at: indexPath) as? PhotoGridItem else { continue }
            item.cellView.setPublishError(publishGroups?.errors[id])
        }
    }

    private static func section(for state: PublishedPhoto.State) -> String { "publish.\(state)" }

    private static func publishState(forSection section: String) -> PublishedPhoto.State? {
        PublishedPhoto.State.allCases.first { Self.section(for: $0) == section }
    }

    /// Collapses or expands a publish group.
    func togglePublishGroup(_ state: PublishedPhoto.State) {
        if collapsedPublishGroups.contains(state) { collapsedPublishGroups.remove(state) } else { collapsedPublishGroups.insert(state) }
        regroupPublishService()
    }

    /// Regroups a publish service's photos after their states changed (an edit, a Publish).
    func regroupPublishService() {
        guard state.filter.scope.publishServiceID != nil else { return }
        apply(snapshot(of: customOrdered(fetchedResultsController.fetchedObjects?.map(\.objectID) ?? [])), animated: true)
    }

    func controller(
        _ controller: NSFetchedResultsController<any NSFetchRequestResult>,
        didChangeContentWith snapshot: NSDiffableDataSourceSnapshotReference
    ) {
        guard !isRefetching else { return }
        var snapshot = snapshot as NSDiffableDataSourceSnapshot<String, NSManagedObjectID>
        if state.filter.scope.publishServiceID != nil {
            apply(self.snapshot(of: snapshot.itemIdentifiers), animated: true)
            return
        }
        if state.filter.sortKey == .customOrder {
            let items = customOrdered(snapshot.itemIdentifiers)
            snapshot.deleteItems(snapshot.itemIdentifiers)
            snapshot.appendItems(items)
        }
        apply(snapshot, animated: true)
    }

    // MARK: - Custom order

    /// The collection whose custom order the grid is showing, if that's the sort.
    private var customOrderCollection: PhotoCollection? {
        guard state.filter.sortKey == .customOrder, let id = state.filter.scope.membersCollectionID else { return nil }
        return PhotoCollection.with(id: id, in: store.viewContext)
    }

    /// `ids` in the collection's custom order (reversed when sorting descending). Elsewhere, as given.
    private func customOrdered(_ ids: [NSManagedObjectID]) -> [NSManagedObjectID] {
        guard let collection = customOrderCollection else { return ids }
        // Work from the ascending (capture time) order, so unlisted photos fall in a fixed place and
        // descending is exactly the reverse.
        let ascending = state.filter.ascending ? ids : ids.reversed()
        let photos = ascending.compactMap { id in (try? store.viewContext.existingObject(with: id) as? Photo).map { (item: id, id: $0.id) } }
        let sorted = CustomOrder.sorted(photos, by: collection.customOrder)
        return state.filter.ascending ? sorted : sorted.reversed()
    }

    /// The photos being dragged within the grid, for reordering.
    private var draggedIndexPaths: Set<IndexPath> = []

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        draggedIndexPaths = indexPaths
    }

    func collectionView(
        _ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        // Only dragging within the grid, in a collection sorted by Custom Order.
        guard customOrderCollection != nil, draggingInfo.draggingSource as? NSCollectionView === collectionView else { return [] }
        proposedDropOperation.pointee = .before
        return .move
    }

    func collectionView(
        _ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath,
        dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        guard let collection = customOrderCollection else { return false }
        let ids = state.photoOrder
        let current = ids.compactMap { try? store.viewContext.existingObject(with: $0) as? Photo }.map(\.id)
        guard current.count == ids.count else { return false }
        // Display order may be reversed: work in the order the grid shows, then store ascending.
        let moving = draggedIndexPaths.map(\.item).sorted().filter { $0 < current.count }.map { current[$0] }
        guard !moving.isEmpty else { return false }
        var shown = CustomOrder.moved(moving, to: indexPath.item, in: current)
        if !state.filter.ascending { shown.reverse() }
        editing.performUndoable(String(localized: "Reorder Photos")) { collection.customOrder = shown }
        draggedIndexPaths = []
        refetch()
        return true
    }

    /// The source's photo count before the filter bar's criteria: the photos shown when nothing
    /// filters, or a count query (no objects fetched) when something does.
    private func updateScopePhotoCount(shown: Int) {
        guard state.filter.isFiltering else {
            state.scopePhotoCount = shown
            return
        }
        let request = Photo.fetchRequest()
        request.predicate = state.filter.scopePredicate
        state.scopePhotoCount = (try? store.viewContext.count(for: request)) ?? shown
    }

    private func apply(_ snapshot: NSDiffableDataSourceSnapshot<String, NSManagedObjectID>, animated: Bool) {
        let live = state.selectedPhotoIDs
        let isNewSource = shownScope.map { !Self.isSameSource($0, state.filter.scope) } ?? false
        shownScope = state.filter.scope
        dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)
        refreshPublishDecorations()
        refreshIndexNumbers()
        updateScopePhotoCount(shown: snapshot.numberOfItems)
        state.photoOrder = snapshot.itemIdentifiers

        // Which photos to select (RAW-259): in another source, the selection carries over if any of it is there,
        // else the photos that source remembers. Re-fetching the same source (a re-sort, a filter, an edit) shows
        // what it remembers, so photos a filter or a collapsed stack hid come back when they're shown again.
        let remembered = state.selectionMemory?.selection(for: state.filter.scope)
        let carriesOver = isNewSource && live.contains { dataSource.indexPath(for: $0) != nil }
        let wanted = carriesOver ? live : isNewSource ? remembered ?? [] : remembered ?? live
        let selection = shown(wanted)
        collectionView.selectionIndexPaths = Set(selection.compactMap { dataSource.indexPath(for: $0) })
        // Only a selection carried over is new for the source; otherwise it's what the source already remembers.
        syncSelection(keepingActive: selection.first, remembering: carriesOver)
        if isNewSource {
            restoredSelectionPin.pin(state.selectedPhotoIDs.first)
            restoredSelectionPin.settle()
        }
    }

    /// Whether two scopes are the same source: a smart collection whose rules changed still is.
    private static func isSameSource(_ a: LibraryFilter.Scope, _ b: LibraryFilter.Scope) -> Bool {
        if let source = SelectionSource(a) { source == SelectionSource(b) } else { a == b }
    }

    /// `ids` as the grid can show them, in order and without repeats: a photo hidden in a collapsed stack becomes
    /// the stack's top photo, and photos the grid doesn't have (filtered out, or not in the source) are left out.
    private func shown(_ ids: [NSManagedObjectID]) -> [NSManagedObjectID] {
        var result: [NSManagedObjectID] = []
        var seen = Set<NSManagedObjectID>()
        for id in ids {
            var shownID = id
            if dataSource.indexPath(for: id) == nil, let photo = try? store.viewContext.existingObject(with: id) as? Photo,
               photo.isHiddenInStack, let top = photo.stack?.topPhoto {
                shownID = top.objectID
            }
            guard dataSource.indexPath(for: shownID) != nil, seen.insert(shownID).inserted else { continue }
            result.append(shownID)
        }
        return result
    }

    /// Refreshes visible cells for photos whose rating, flag or tags changed (including via undo
    /// and merges from background contexts).
    @objc private func contextObjectsDidChange(_ notification: Notification) {
        if state.filter.scope.publishServiceID != nil, !publishRegroupScheduled,
           [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey, NSRefreshedObjectsKey].contains(where: { key in
               (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is PublishedPhoto || $0 is PublishService || $0 is Photo } ?? false
           }) {
            // A Publish changes many photos' states at once: regroup once, after them.
            publishRegroupScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.publishRegroupScheduled = false
                self?.regroupPublishService()
            }
        }
        var changed = Set<NSManagedObjectID>()
        for key in [NSUpdatedObjectsKey, NSRefreshedObjectsKey] {
            for object in notification.userInfo?[key] as? Set<NSManagedObject> ?? [] {
                if object is Photo {
                    changed.insert(object.objectID)
                } else if let stack = object as? PhotoStack, !stack.isDeleted {
                    // A stack's count badge is on its top photo, which the change may not have touched.
                    stack.photos.forEach { changed.insert($0.objectID) }
                }
            }
        }
        guard !changed.isEmpty else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath), changed.contains(id),
                  let item = collectionView.item(at: indexPath) as? PhotoGridItem,
                  let photo = try? store.viewContext.existingObject(with: id) as? Photo else { continue }
            configure(item, with: photo, at: indexPath)
        }
    }

    /// Shows or clears the missing badges after the files' availability changed.
    @objc private func availabilityDidChange(_ notification: Notification) {
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath),
                  let photo = try? store.viewContext.existingObject(with: id) as? Photo,
                  let item = collectionView.item(at: indexPath) as? PhotoGridItem else { continue }
            configure(item, with: photo, at: indexPath)
        }
    }

    // MARK: - View Options

    private func configure(_ item: PhotoGridItem, with photo: Photo, at indexPath: IndexPath, reloadThumbnail: Bool = false) {
        item.configure(with: photo, thumbnails: store.thumbnails, isMissing: store.availability.isMissing(photo.id),
                       reloadThumbnail: reloadThumbnail, publishError: publishGroups?.errors[photo.objectID],
                       options: ViewOptions.shared.grid, index: indexNumber(at: indexPath))
        item.cellView.actions = self
    }

    // MARK: - Clickable items

    /// A click on a cell's flag, stars, color label or rotate button applies to the whole selection when the
    /// cell is part of it, as in Lightroom, and otherwise to its photo alone.
    func photoCell(_ cell: PhotoGridCellView, perform action: PhotoGridCellAction) {
        guard let id = cell.photoObjectID, let photo = try? store.viewContext.existingObject(with: id) as? Photo else { return }
        let ids = state.selectedPhotoIDs.contains(id) ? state.selectedPhotoIDs : [id]
        switch action {
        case .toggleFlag:
            editing.setFlag(photo.photoFlag == .unflagged ? .picked : .unflagged, for: ids)
        case .setRating(let rating):
            editing.setRating(rating, for: ids)
        case .setColorLabel(let label):
            editing.setColorLabel(label, for: ids)
        case .rotate(let change):
            editing.apply(change, to: ids)
        case .showBadge(let badge):
            state.selectedPhotoIDs = [id]
            let windows = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? CatalogWindowController }
            windows.first?.showBadge(badge, of: photo, from: cell)
        }
    }

    /// The photo's place among those the grid shows, from 1, counting through a publish service's groups.
    private func indexNumber(at indexPath: IndexPath) -> Int {
        (0..<indexPath.section).reduce(indexPath.item + 1) { $0 + collectionView.numberOfItems(inSection: $1) }
    }

    /// Photos arriving, leaving or moving renumber the cells that stay.
    private func refreshIndexNumbers() {
        guard ViewOptions.shared.grid.showsIndex else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            (collectionView.item(at: indexPath) as? PhotoGridItem)?.cellView.setIndex(indexNumber(at: indexPath))
        }
    }

    /// View Options changed: resize the cells, keeping the active photo where it was, and redraw them.
    @objc private func viewOptionsDidChange(_ notification: Notification) {
        holdSelectionPosition()
        updateItemSize()
        restoreSelectionPosition()
        heldPosition = nil
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: indexPath),
                  let photo = try? store.viewContext.existingObject(with: id) as? Photo,
                  let item = collectionView.item(at: indexPath) as? PhotoGridItem else { continue }
            configure(item, with: photo, at: indexPath)
        }
    }

    // MARK: - Layout

    /// Sizes the cells to fill each row exactly, so the gaps between them stay at the layout's spacing (RAW-337).
    private func updateItemSize() {
        let minimum = state.thumbnailSize.rounded()
        let insets = layout.sectionInset
        let available = (collectionView.enclosingScrollView?.contentView.bounds.width ?? 0) - insets.left - insets.right
        // Until the grid is laid out it has no width; the slider's size stands in rather than a sliver-wide column.
        let width = available > 0 ? GridSizing(
            availableWidth: available,
            minimumCellWidth: minimum,
            spacing: layout.minimumInteritemSpacing,
            scale: view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        ).cellWidth : minimum
        if available > 0 {
            state.thumbnailSizeStops = GridSizing.sizeStops(availableWidth: available, spacing: layout.minimumInteritemSpacing,
                                                            in: LibraryState.thumbnailSizeRange)
        }
        let size = NSSize(width: width, height: width + ViewOptions.shared.grid.extraHeight)
        guard size != layout.itemSize else { return }
        layout.itemSize = size
        layout.invalidateLayout()
    }

    /// The row width follows the window, the sidebars and the scroller, and the cells follow the row.
    @objc private func gridWidthDidChange(_ notification: Notification) {
        updateItemSize()
        guard heldPosition != nil else { return }
        restoreSelectionPosition()
        // And once the layout pass this resize is part of has finished.
        DispatchQueue.main.async { [weak self] in
            self?.restoreSelectionPosition()
            self?.heldPosition = nil
        }
    }

    /// Notes where the active photo is, if it's in view, so it can be put back there after the reflow (RAW-341).
    /// The catalog's restored photo has its own pin, which centres it instead.
    private func holdSelectionPosition() {
        guard heldPosition == nil, restoredSelectionPin.photoID == nil,
              let photoID = state.selectedPhotoIDs.first, let indexPath = dataSource?.indexPath(for: photoID),
              let clipView = collectionView.enclosingScrollView?.contentView,
              let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame else { return }
        let visible = visibleArea(of: clipView)
        guard frame.maxY > visible.minY, frame.minY < visible.maxY else { return }
        heldPosition = (photoID, frame.minY - clipView.bounds.minY,
                        frame.minY >= visible.minY && frame.maxY <= visible.maxY)
    }

    /// Scrolls so the held photo is as far down the view as it was before, and still whole if it was.
    private func restoreSelectionPosition() {
        guard let held = heldPosition, let indexPath = dataSource.indexPath(for: held.photoID),
              let scrollView = collectionView.enclosingScrollView else { return }
        // The reflow first, so the item's frame and the grid's height are the new ones.
        collectionView.layoutSubtreeIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame else { return }
        let clipView = scrollView.contentView
        var bounds = clipView.bounds
        bounds.origin.y = frame.minY - held.offset
        if held.wasWhollyVisible {
            // Cells change size with the width, so one near the bottom could otherwise end up cut off.
            let visible = visibleArea(of: clipView)
            let inset = visible.minY - clipView.bounds.minY
            bounds.origin.y = max(bounds.origin.y, frame.maxY - visible.height - inset)
            bounds.origin.y = min(bounds.origin.y, frame.minY - inset)
        }
        let origin = clipView.constrainBoundsRect(bounds).origin
        guard origin != clipView.bounds.origin else { return }
        clipView.scroll(to: origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    /// The part of the clip view not covered by the toolbar or other insets.
    private func visibleArea(of clipView: NSClipView) -> NSRect {
        let insets = clipView.contentInsets
        var area = clipView.bounds
        area.origin.y += insets.top
        area.size.height -= insets.top + insets.bottom
        return area
    }

    // MARK: - Selection

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        true
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        dataSource.itemIdentifier(for: indexPath).map { PhotoDrag.pasteboardWriter(for: $0, store: store) }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        syncSelection()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        syncSelection()
    }

    /// Records the grid's selection in grid order, except that `active`, if still selected, stays first (so the
    /// active photo survives a re-fetch, such as the one restoring a catalog's selection). Unless `remembering`,
    /// the source keeps remembering the selection it had (the grid is only showing part of it).
    private func syncSelection(keepingActive active: NSManagedObjectID? = nil, remembering: Bool = true) {
        var ids = collectionView.selectionIndexPaths.sorted().compactMap { dataSource.itemIdentifier(for: $0) }
        if let active, let index = ids.firstIndex(of: active), index > 0 {
            ids.remove(at: index)
            ids.insert(active, at: 0)
        }
        if remembering { state.selectedPhotoIDs = ids } else { state.showSelection(ids) }
    }

    /// Mirrors selection changes made elsewhere, such as stepping through photos while enlarged.
    private func followSelection() {
        let indexPaths = Set(state.selectedPhotoIDs.compactMap { dataSource.indexPath(for: $0) })
        guard indexPaths != collectionView.selectionIndexPaths else { return }
        collectionView.selectionIndexPaths = indexPaths
        scrollToSelection()
    }

    private func scrollToSelection() {
        guard let first = state.selectedPhotoIDs.first, let indexPath = dataSource.indexPath(for: first) else { return }
        collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
    }

    private var selectedPhotos: [Photo] {
        state.selectedPhotoIDs.compactMap { try? store.viewContext.existingObject(with: $0) as? Photo }
    }

    // MARK: - PhotoCollectionViewDelegate

    func collectionView(_ collectionView: PhotoCollectionView, menuForItemAt indexPath: IndexPath) -> NSMenu? {
        if !collectionView.selectionIndexPaths.contains(indexPath) {
            collectionView.selectionIndexPaths = [indexPath]
            syncSelection()
        }
        return contextMenu(clickedPhoto: dataSource.itemIdentifier(for: indexPath))
    }

    /// Double-click enlarges the photo to fill the grid area, like Return. It opens at the fit choice (Fit or Fill),
    /// not zoomed in from the last photo (RAW-327); the zoom ratio and where it was are kept for the next click or Z.
    func collectionView(_ collectionView: PhotoCollectionView, didDoubleClickItemAt indexPath: IndexPath) {
        collectionView.selectionIndexPaths = [indexPath]
        syncSelection()
        state.zoom.isZoomed = false
        state.presentation = .loupe
    }

    // MARK: - Editing

    /// `clickedPhoto`: the photo the menu was opened on (Sync Settings copies from it).
    func contextMenu(clickedPhoto: NSManagedObjectID? = nil) -> NSMenu {
        let photos = selectedPhotos
        let menu = NSMenu()

        // Handled by the catalog window, like Photo ▸ Open in Reference View, but for the photo clicked.
        let reference = NSMenuItem(title: String(localized: "Open in Reference View"), action: #selector(PixelLoupeActions.openInReferenceView(_:)), keyEquivalent: "")
        reference.representedObject = clickedPhoto
        menu.addItem(reference)
        menu.addItem(.separator())

        let ratings = Set(photos.map(\.rating))
        let ratingMenu = NSMenu(title: String(localized: "Rating"))
        for item in RatingFormatter.ratingItems(target: self) {
            if item.action == #selector(setRatingFromMenu(_:)) { item.state = ratings == [Int16(item.tag)] ? .on : .off }
            ratingMenu.addItem(item)
        }
        let ratingItem = NSMenuItem(title: String(localized: "Rating"), action: nil, keyEquivalent: "")
        ratingItem.submenu = ratingMenu
        menu.addItem(ratingItem)

        let flags = Set(photos.map(\.photoFlag))
        let labels = Set(photos.map(\.label))
        let labelMenu = NSMenu(title: String(localized: "Color Label"))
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
        let labelItem = NSMenuItem(title: String(localized: "Color Label"), action: nil, keyEquivalent: "")
        labelItem.submenu = labelMenu
        menu.addItem(labelItem)

        menu.addItem(.separator())
        for item in RatingFormatter.flagItems(target: self) {
            item.state = flags == [PhotoFlag(rawValue: Int16(item.tag)) ?? .unflagged] ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Create Virtual Copy"), action: #selector(PixelLoupeActions.createVirtualCopy(_:)), keyEquivalent: ""))
        if photos.count == 1, photos[0].isVirtualCopy {
            menu.addItem(NSMenuItem(title: String(localized: "Set Copy as Master"), action: #selector(PixelLoupeActions.setCopyAsMaster(_:)), keyEquivalent: ""))
        }
        // Handled by the catalog window, like Photo ▸ Photo Merge.
        menu.addItem(MainMenu.enhanceItem())
        menu.addItem(MainMenu.photoMergeItem())
        menu.addItem(MainMenu.editInItem())
        menu.addItem(.separator())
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
            let removeItem = NSMenuItem(title: String(localized: "Remove Keyword"), action: nil, keyEquivalent: "")
            removeItem.submenu = removeMenu
            menu.addItem(removeItem)
        }

        menu.addItem(.separator())
        // Collections, handled by the catalog window.
        if let windowController = view.window?.windowController as? CatalogWindowController {
            let add = NSMenuItem(title: String(localized: "Add to Collection"), action: nil, keyEquivalent: "")
            add.submenu = windowController.addToCollectionMenu()
            menu.addItem(add)
            if windowController.isShowingCollection {
                menu.addItem(NSMenuItem(title: String(localized: "Remove from Collection"), action: #selector(PixelLoupeActions.removeFromCollection(_:)), keyEquivalent: ""))
            }
            let services = windowController.addToPublishServiceMenu()
            if !services.items.isEmpty {
                let publish = NSMenuItem(title: String(localized: "Add to Publish Service"), action: nil, keyEquivalent: "")
                publish.submenu = services
                menu.addItem(publish)
            }
            if state.filter.scope.publishServiceID != nil {
                menu.addItem(NSMenuItem(title: state.filter.scope.publishAlbumID == nil ? String(localized: "Remove from Publish Service") : String(localized: "Remove from Album"), action: #selector(PixelLoupeActions.removeFromPublishService(_:)),
                                        keyEquivalent: ""))
            }
            let develop = NSMenuItem(title: String(localized: "Develop Settings"), action: nil, keyEquivalent: "")
            develop.submenu = windowController.developSettingsMenu(clickedPhoto: clickedPhoto)
            develop.setAccessibilityIdentifier("contextDevelopSettings")
            menu.addItem(develop)
        }

        menu.addItem(.separator())
        // Handled (and confirmed) by the catalog window, like Photo ▸ Remove Photo.
        let remove = NSMenuItem(title: String(localized: "Remove Photo…"), action: #selector(PixelLoupeActions.removePhoto(_:)), keyEquivalent: "")
        remove.setAccessibilityIdentifier("contextRemovePhoto")
        menu.addItem(remove)
        let reveal = NSMenuItem(title: String(localized: "Show in Finder"), action: #selector(revealInFinder(_:)), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        // Only on a photo whose file can't be found; handled by the catalog window, like Photo ▸ Locate
        // Missing Photo…, for the photo clicked rather than the first missing one selected.
        if let clickedPhoto, let photo = try? store.viewContext.existingObject(with: clickedPhoto) as? Photo,
           store.availability.isMissing(photo.id) {
            let locate = NSMenuItem(title: String(localized: "Locate Missing Photo…"), action: #selector(PixelLoupeActions.locateMissingPhoto(_:)), keyEquivalent: "")
            locate.representedObject = clickedPhoto
            locate.setAccessibilityIdentifier("contextLocateMissingPhoto")
            menu.addItem(locate)
        }
        return menu
    }

    @objc func setRatingFromMenu(_ sender: NSMenuItem) {
        editing.setRating(sender.tag, for: state.selectedPhotoIDs)
    }

    @objc func setColorLabelFromMenu(_ sender: NSMenuItem) {
        editing.setColorLabel(ColorLabel(rawValue: Int16(sender.tag)) ?? .none, for: state.selectedPhotoIDs)
    }

    @objc func decreaseRating(_ sender: Any?) {
        editing.adjustRating(by: -1, for: state.selectedPhotoIDs)
    }

    @objc func increaseRating(_ sender: Any?) {
        editing.adjustRating(by: 1, for: state.selectedPhotoIDs)
    }

    @objc func setFlagFromMenu(_ sender: NSMenuItem) {
        editing.setFlag(PhotoFlag(rawValue: Int16(sender.tag)) ?? .unflagged, for: state.selectedPhotoIDs)
    }

    @objc private func removeTag(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        edit(actionName: String(localized: "Remove Keyword")) { photo in
            for tag in photo.tags where tag.displayPath == path { photo.tags.remove(tag) }
        }
    }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(selectedPhotos.map(\.fileURL))
    }

    private func edit(actionName: String, _ change: (Photo) -> Void) {
        editing.edit(state.selectedPhotoIDs, actionName: actionName, change)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(setRatingFromMenu(_:)), #selector(setFlagFromMenu(_:)), #selector(decreaseRating(_:)),
             #selector(increaseRating(_:)), #selector(revealInFinder(_:)):
            return !state.selectedPhotoIDs.isEmpty
        default:
            return true
        }
    }
}
