import CoreData
import CoreGraphics
import Foundation

enum AppMode: Int, CaseIterable {
    case library
    case develop
    /// Photos with a location, as pins on a map (RAW-165).
    case map

    var title: String {
        switch self {
        case .library: String(localized: "Library")
        case .develop: String(localized: "Develop")
        case .map: String(localized: "Map")
        }
    }

    /// Whether the right column shows the Library's inspector (Library and Map) rather than Develop's panel.
    var showsLibraryInspector: Bool { self != .develop }
}

enum DevelopTool {
    case adjust
    /// Lighting effects (RAW-212): Rim Light's colored lights behind the subject (RAW-203).
    case lighting
    case crop
    case mask
    /// Remove, Heal and Clone painted or detected (RAW-260).
    case remove
    case retouch
    case history
}

/// How the Library shows the selected photo.
enum PhotoPresentation {
    case grid
    /// Enlarged to fill the grid area (Return or double-click).
    case loupe
    /// Black, full-screen view on the window's display (F).
    case fullScreen
    /// Two photos side by side (C), in Library or Develop.
    case compare
    /// Every selected photo side by side (N), to pick the best; the active one is first in the selection.
    case survey
}

/// UI state shared by the views of a catalog window.
final class LibraryState {
    enum Change {
        case filter
        /// The Library Filter bar was shown or hidden (\).
        case filterBar
        /// The Library Filter's Metadata columns were resized.
        case metadataBrowserHeight
        case selection
        case thumbnailSize
        /// The Thumbnails slider's stops changed with the grid's width.
        case thumbnailSizeStops
        case mode
        case photoCount
        case importStatus
        case presentation
        case loupe
        case photoOrder
        case filmstrip
        case compare
        case developTool
        /// Develop's Before/After view (View ▸ Before/After).
        case beforeAfter
        /// The pointer moved over a filmstrip photo the Navigator should show.
        case navigatorHover
        /// Develop's Reference View was opened or closed, or its Reference photo changed.
        case referenceView
        /// The zoom (Navigator, click-to-zoom, Z): Fit or Fill, the zoom ratio, zoomed or not, where.
        case zoom
        /// The part of the photo the enlarged view or Develop shows, for the Navigator's rectangle.
        case zoomVisibleRect
        /// The photo as a preset being hovered would make it, for the Navigator.
        case navigatorPreview
        /// The photo under the pointer in the grid or filmstrip.
        case hover
        /// Whether the grid and filmstrip report the photo under the pointer.
        case hoverTracking
        /// Show Focus Points was turned on or off (RAW-308).
        case focusPoints
    }

    struct ImportStatus: Equatable {
        var completed: Int
        var total: Int
    }

    /// The slider's least size is the smallest a cell may be; cells grow from there to fill the row.
    static let thumbnailSizeRange: ClosedRange<Double> = 185...400
    static let thumbnailSizeKey = "ThumbnailSize"
    /// Where the thumbnail size is saved: the main window's, or the secondary window's own.
    private let thumbnailSizeKey: String

    var filter = LibraryFilter() {
        didSet { if filter != oldValue { notify(.filter) } }
    }

    /// Selected photos in grid order, except that the active photo (the first) stays first when the grid re-fetches.
    /// Setting it changes what the source remembers (see ``showSelection(_:)``).
    var selectedPhotoIDs: [NSManagedObjectID] = [] {
        didSet {
            if !isShowingSelection { selectionMemory?.remember(selectedPhotoIDs, for: filter.scope) }
            if selectedPhotoIDs != oldValue { notify(.selection) }
        }
    }

    /// Remembers each source's selection (RAW-259); nil in windows that don't (a secondary window's grid).
    var selectionMemory: SelectionMemory?
    private var isShowingSelection = false

    /// Selects the part of the source's selection the grid can show (a filter or a collapsed stack hides the rest),
    /// leaving what the source remembers as it was, so the rest comes back when it's shown again.
    func showSelection(_ ids: [NSManagedObjectID]) {
        isShowingSelection = true
        defer { isShowingSelection = false }
        selectedPhotoIDs = ids
    }

    var thumbnailSize: Double {
        didSet {
            let clamped = thumbnailSize.clamped(to: Self.thumbnailSizeRange)
            if clamped != thumbnailSize { thumbnailSize = clamped; return }
            guard thumbnailSize != oldValue else { return }
            Defaults.store.set(thumbnailSize, forKey: thumbnailSizeKey)
            notify(.thumbnailSize)
        }
    }

    /// The thumbnail sizes the slider steps between, one per column count the grid can have at its width (RAW-337).
    var thumbnailSizeStops: [Double] = [] {
        didSet { if thumbnailSizeStops != oldValue { notify(.thumbnailSizeStops) } }
    }

    /// Moves the thumbnail size `steps` stops larger (or smaller, if negative): a column fewer or more per step.
    func stepThumbnailSize(by steps: Int) {
        guard let current = GridSizing.stop(for: thumbnailSize, in: thumbnailSizeStops),
              let index = thumbnailSizeStops.firstIndex(of: current) else {
            thumbnailSize += Double(steps) * 40   // no grid laid out to step through
            return
        }
        thumbnailSize = thumbnailSizeStops[min(max(index + steps, 0), thumbnailSizeStops.count - 1)]
    }

    var mode: AppMode = .library {
        didSet {
            guard mode != oldValue else { return }
            // Leaving Develop closes Reference View, as in Lightroom with its Reference photo unlocked.
            if mode != .develop { referenceView = nil }
            notify(.mode)
        }
    }

    /// Develop's Reference View (`nil`: closed).
    var referenceView: ReferenceView? {
        didSet { if referenceView != oldValue { notify(.referenceView) } }
    }

    /// The photo under the pointer in the filmstrip, for the Navigator to show (nil: the active photo).
    var navigatorHoverPhotoID: NSManagedObjectID? {
        didSet { if navigatorHoverPhotoID != oldValue { notify(.navigatorHover) } }
    }

    /// The photo chosen with Set as Reference Photo, which Reference View opens with.
    var referencePhotoID: NSManagedObjectID?

    /// The photos selected when a drag began in the filmstrip: pressing on a photo selects it, so dropping it as the
    /// Reference photo puts the Active photo back.
    var selectionBeforeDrag: [NSManagedObjectID]?

    /// The Develop sidebar's tool: Adjust (the RAW tools) or Crop & Straighten.
    var developTool: DevelopTool = .adjust {
        didSet { if developTool != oldValue { notify(.developTool) } }
    }

    /// How Develop shows the photo before its edits (`nil`: just the edited photo). Kept from photo
    /// to photo, as in Lightroom.
    var beforeAfter: BeforeAfterView? {
        didSet { if beforeAfter != oldValue { notify(.beforeAfter) } }
    }

    /// Whether the Develop loupe is showing.
    var isLoupeVisible = false {
        didSet { if isLoupeVisible != oldValue { notify(.loupe) } }
    }

    /// The Select (left) and Candidate (right) photos while comparing.
    var comparePhotos: (select: NSManagedObjectID, candidate: NSManagedObjectID)? {
        didSet { notify(.compare) }
    }

    /// Which Compare pane is active (0 = Select, 1 = Candidate). The active photo is first in
    /// `selectedPhotoIDs`, so ratings and Develop edits apply to it.
    var activeCompareIndex = 0 {
        didSet { if activeCompareIndex != oldValue { notify(.compare) } }
    }

    var presentation: PhotoPresentation = .grid {
        didSet { if presentation != oldValue { notify(.presentation) } }
    }

    /// Photos in the grid, in display order; used to step through photos when enlarged.
    var photoOrder: [NSManagedObjectID] = [] {
        didSet {
            photoCount = photoOrder.count
            if photoOrder != oldValue { notify(.photoOrder) }
        }
    }

    private static let filmstripVisibleKey = "FilmstripVisible"

    /// Whether the filmstrip along the bottom of the window is showing (F6).
    var isFilmstripVisible = Defaults.store.object(forKey: LibraryState.filmstripVisibleKey) as? Bool ?? true {
        didSet {
            guard isFilmstripVisible != oldValue else { return }
            Defaults.store.set(isFilmstripVisible, forKey: Self.filmstripVisibleKey)
            notify(.filmstrip)
        }
    }

    private static let showsFocusPointsKey = "ShowsFocusPoints"

    /// Whether the photo on show has the camera's focus points drawn over it in red (the filmstrip's Show Focus
    /// Points checkbox, RAW-308).
    var showsFocusPoints = Defaults.store.bool(forKey: LibraryState.showsFocusPointsKey) {
        didSet {
            guard showsFocusPoints != oldValue else { return }
            Defaults.store.set(showsFocusPoints, forKey: Self.showsFocusPointsKey)
            notify(.focusPoints)
        }
    }

    /// Whether the Library Filter bar is showing above the grid (\ in Library). Hiding it keeps its
    /// filters, as in Lightroom; the filmstrip says when photos are filtered out.
    var isFilterBarVisible = true {
        didSet { if isFilterBarVisible != oldValue { notify(.filterBar) } }
    }

    static let metadataBrowserHeightRange: ClosedRange<Double> = 80...480

    /// The height of the Library Filter's Metadata columns (drag their bottom edge), saved with the
    /// catalog. Not part of the filter, so resizing doesn't refetch the grid.
    var metadataBrowserHeight: Double = 160 {
        didSet {
            let clamped = metadataBrowserHeight.clamped(to: Self.metadataBrowserHeightRange)
            if clamped != metadataBrowserHeight { metadataBrowserHeight = clamped; return }
            if metadataBrowserHeight != oldValue { notify(.metadataBrowserHeight) }
        }
    }

    /// Number of photos currently shown in the grid.
    private(set) var photoCount = 0 {
        didSet { if photoCount != oldValue { notify(.photoCount) } }
    }

    /// Number of photos in the grid's source (folder, collection…) before the filter bar's criteria,
    /// for the filmstrip's "42 of 310 photos". Set by the grid.
    var scopePhotoCount = 0 {
        didSet { if scopePhotoCount != oldValue { notify(.photoCount) } }
    }

    /// Selects the photo `offset` places from the current one in grid order. Returns false at either end.
    @discardableResult
    func stepSelection(by offset: Int) -> Bool {
        guard let current = selectedPhotoIDs.first,
              let index = photoOrder.firstIndex(of: current),
              photoOrder.indices.contains(index + offset) else { return false }
        selectedPhotoIDs = [photoOrder[index + offset]]
        return true
    }

    /// How the enlarged Library view and Develop show the photo. Shared, so the Navigator, a click on
    /// the photo and Z all act on the same zoom, and it carries over from photo to photo and between
    /// the modules (as in Lightroom).
    var zoom = PhotoZoom() {
        didSet { if zoom != oldValue { notify(.zoom) } }
    }

    /// The part of the photo the view on screen shows, in unit photo coordinates (origin bottom-left);
    /// `nil` when it shows all of it. Set by that view after it lays out, zooms or pans.
    var zoomVisibleRect: CGRect? {
        didSet { if zoomVisibleRect != oldValue { notify(.zoomVisibleRect) } }
    }

    /// Develop's preview of a preset under the pointer, shown in the Navigator in place of the photo's
    /// thumbnail (`nil` shows the thumbnail).
    var navigatorPreview: CGImage? {
        didSet { if navigatorPreview !== oldValue { notify(.navigatorPreview) } }
    }

    /// The photo under the pointer in the grid or filmstrip (nil when it's over neither), which the
    /// secondary window's Loupe – Live shows.
    var hoveredPhotoID: NSManagedObjectID? {
        didSet { if hoveredPhotoID != oldValue { notify(.hover) } }
    }

    /// Set while something needs `hoveredPhotoID` (Loupe – Live), so the grid and filmstrip only
    /// track the pointer then.
    var tracksHover = false {
        didSet {
            guard tracksHover != oldValue else { return }
            if !tracksHover { hoveredPhotoID = nil }
            notify(.hoverTracking)
        }
    }

    var importStatus: ImportStatus? {
        didSet { if importStatus != oldValue { notify(.importStatus) } }
    }

    /// The import under way, which Previous Import shows from its start, before its first photo is in.
    var importingID: UUID?

    /// File ▸ Export's progress, shown like import's.
    var exportStatus: ImportStatus? {
        didSet { if exportStatus != oldValue { notify(.importStatus) } }
    }

    /// Publish's progress (RAW-179), shown like import's.
    var publishStatus: ImportStatus? {
        didSet { if publishStatus != oldValue { notify(.importStatus) } }
    }

    /// The service `publishStatus` is for.
    var publishingServiceName = ""

    /// Photo ▸ Photo Merge's progress, in percent, shown like import's.
    var mergeStatus: ImportStatus? {
        didSet { if mergeStatus != oldValue { notify(.importStatus) } }
    }

    /// Which kind of merge `mergeStatus` is for.
    var mergeKind = PhotoMergeKind.hdr

    /// A note about the merge that just finished (a panorama that left photos out), shown where the
    /// progress was for a few seconds.
    var mergeMessage: String? {
        didSet { if mergeMessage != oldValue { notify(.importStatus) } }
    }

    /// Photo ▸ Edit In's progress writing copies, shown like import's.
    var editInStatus: ImportStatus? {
        didSet { if editInStatus != oldValue { notify(.importStatus) } }
    }

    /// Library ▸ Previews ▸ Build Smart Previews' progress, shown like import's when nothing else is.
    var smartPreviewStatus: ImportStatus? {
        didSet { if smartPreviewStatus != oldValue { notify(.importStatus) } }
    }

    /// Duplicate Detection's progress hashing originals (RAW-292), shown under the grid when nothing else is.
    var duplicateStatus: ImportStatus? {
        didSet { if duplicateStatus != oldValue { notify(.importStatus) } }
    }

    /// Progress of building Standard previews (RAW-84), shown under the grid.
    var standardPreviewStatus: ImportStatus? {
        didSet { if standardPreviewStatus != oldValue { notify(.importStatus) } }
    }

    /// Progress of drawing missing thumbnails in the background (see ``ThumbnailMaintenance``), shown under the grid
    /// when nothing else is.
    var thumbnailStatus: ImportStatus? {
        didSet { if thumbnailStatus != oldValue { notify(.importStatus) } }
    }

    /// The editor Edit In is preparing photos for, for the progress label.
    var editInApplicationName = ""

    private var observers: [(owner: () -> AnyObject?, handler: (Change) -> Void)] = []

    init(thumbnailSizeKey: String = LibraryState.thumbnailSizeKey) {
        self.thumbnailSizeKey = thumbnailSizeKey
        let stored = Defaults.store.double(forKey: thumbnailSizeKey)
        thumbnailSize = stored > 0 ? stored.clamped(to: Self.thumbnailSizeRange) : 200
    }

    /// Calls `handler` on every change for as long as `owner` is alive.
    func addObserver(_ owner: AnyObject, handler: @escaping (Change) -> Void) {
        observers.append(({ [weak owner] in owner }, handler))
    }

    private func notify(_ change: Change) {
        observers.removeAll { $0.owner() == nil }
        for observer in observers { observer.handler(change) }
    }
}

nonisolated extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
