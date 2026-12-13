import Foundation
import Observation

/// Where a slideshow's photos come from.
nonisolated enum SlideshowSourceID: Hashable, Sendable {
    /// The photos the main window has selected, or its whole grid.
    case selection
    case collection(UUID)
}

/// A choice in the Photos pop-up. Collection sets are headings, indented like the collections under them.
nonisolated struct SlideshowSource: Identifiable, Equatable, Sendable {
    let id: SlideshowSourceID
    let title: String
    var depth = 0
    var isHeading = false
}

/// What the Slideshow window reads from the catalog and the main window.
struct SlideshowLibrary {
    var sources: () -> [SlideshowSource]
    /// The source's photos in order, without videos (counted), and its name.
    var photos: (SlideshowSourceID) -> (photos: [ContactSheetPhoto], videos: Int, name: String)
    /// The main window's selection, for Add Photos.
    var selection: () -> [ContactSheetPhoto]
}

/// What the Slideshow window's sidebar, filmstrip and preview show.
@Observable
final class SlideshowModel {
    var settings: SlideshowSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.remember(in: defaults)
            onSettingsChange?()
        }
    }
    private(set) var slides: [ContactSheetPhoto] = []
    /// The slide on screen.
    private(set) var index = 0
    /// The video's name: the source's until it's typed over.
    var name = ""
    private(set) var sourceID = SlideshowSourceID.selection
    private(set) var sources: [SlideshowSource] = []
    /// How many videos the source has, which a slideshow leaves out.
    private(set) var skippedVideos = 0

    @ObservationIgnored var onSettingsChange: (() -> Void)?
    @ObservationIgnored var onSlidesChange: (() -> Void)?
    @ObservationIgnored var onIndexChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let library: SlideshowLibrary

    init(library: SlideshowLibrary, defaults: UserDefaults = Defaults.store) {
        self.library = library
        self.defaults = defaults
        settings = SlideshowSettings.remembered(in: defaults)
        sources = library.sources()
        read(.selection)
    }

    var currentSlide: ContactSheetPhoto? { slides.indices.contains(index) ? slides[index] : nil }

    var duration: Double { Double(slides.count) * settings.slideDuration }

    /// Replaces the slides with another source's. The settings stay.
    func choose(_ id: SlideshowSourceID) {
        guard id != sourceID else { return }
        read(id)
        onSlidesChange?()
    }

    private func read(_ id: SlideshowSourceID) {
        let source = library.photos(id)
        sourceID = id
        slides = source.photos
        skippedVideos = source.videos
        name = source.name
        index = 0
    }

    func show(_ index: Int) {
        let index = max(0, min(index, slides.count - 1))
        guard index != self.index else { return }
        self.index = index
        onIndexChange?()
    }

    func step(by offset: Int) {
        show(SlideshowPlaylist.index(after: index, by: offset, count: slides.count))
    }

    /// Adds the main window's selected photos that aren't in the slideshow yet, at the end.
    func addSelection() {
        var present = Set(slides.map(\.id))
        let added = library.selection().filter { present.insert($0.id).inserted }
        guard !added.isEmpty else { return }
        slides += added
        onSlidesChange?()
    }

    func remove(at offsets: IndexSet) {
        let offsets = offsets.filteredIndexSet { slides.indices.contains($0) }
        guard !offsets.isEmpty else { return }
        let before = offsets.filter { $0 < index }.count
        for offset in offsets.reversed() { slides.remove(at: offset) }
        index = max(0, min(index - before, slides.count - 1))
        onSlidesChange?()
    }

    /// Moves the slides at `offsets` (in their order) to just before the one now at `destination`, or to the end.
    /// The slide on screen stays on screen.
    func move(_ offsets: IndexSet, to destination: Int) {
        let offsets = offsets.filteredIndexSet { slides.indices.contains($0) }
        let current = currentSlide?.id
        let order = CustomOrder.moved(offsets.map { slides[$0].id }, to: destination, in: slides.map(\.id))
        let sorted = CustomOrder.sorted(slides.map { (item: $0, id: $0.id) }, by: order)
        guard sorted.map(\.id) != slides.map(\.id) else { return }
        slides = sorted
        index = slides.firstIndex { $0.id == current } ?? 0
        onSlidesChange?()
    }
}

nonisolated extension SlideshowModel {
    /// "1:05".
    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
