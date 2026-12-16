import CoreImage
import Foundation

/// The Slideshow window's rendered photos: only the ones around the slide on screen are kept, rendered with their
/// edits one at a time off the main thread.
final class SlideshowPhotoCache {
    private struct Entry {
        let image: CIImage
        /// The middle of the faces in it, in fractions from the bottom left.
        let focus: CGPoint?
        let edge: CGFloat
    }

    private var entries: [UUID: Entry] = [:]
    private var loading: [UUID: (task: Task<Void, Never>, edge: CGFloat)] = [:]
    /// Photos that couldn't be read, not asked for again.
    private var failed: Set<UUID> = []
    /// Called when a photo has been rendered.
    var onLoad: (() -> Void)?

    private static let queue = RenderQueue(label: "net.pixegen.PixelLoupe.render.slideshow")

    func image(for id: UUID) -> CIImage? { entries[id]?.image }

    func focus(for id: UUID) -> CGPoint? { entries[id]?.focus }

    /// Keeps the photos in `wanted` (most urgent first), rendering those missing or too small for their long edge,
    /// and forgets the rest.
    func load(_ wanted: [(photo: ContactSheetPhoto, edge: CGFloat)]) {
        let ids = Set(wanted.map(\.photo.id))
        entries = entries.filter { ids.contains($0.key) }
        for (id, job) in loading where !ids.contains(id) {
            job.task.cancel()
            loading[id] = nil
        }
        for (photo, edge) in wanted {
            let id = photo.id
            // A little too small (the window grew by a few points) is near enough.
            let enough = edge * 0.9
            if failed.contains(id) || (entries[id]?.edge ?? 0) >= enough || (loading[id]?.edge ?? 0) >= enough { continue }
            loading[id]?.task.cancel()
            let task = Task { [weak self] in
                let rendered = try? await Self.queue.run {
                    Self.render(photo, edge: edge).map { (image: $0, focus: Self.focus(in: $0)) }
                }
                guard let self, !Task.isCancelled else { return }
                loading[id] = nil
                if let rendered = rendered ?? nil {
                    entries[id] = Entry(image: CIImage(cgImage: rendered.image), focus: rendered.focus, edge: edge)
                } else {
                    failed.insert(id)
                }
                onLoad?()
            }
            loading[id] = (task, edge)
        }
    }

    func cancel() {
        for job in loading.values { job.task.cancel() }
        loading = [:]
    }

    /// The middle of all the faces in `image`, in fractions from the bottom left; nil when there are none. The same
    /// on-device detector as the Lighting tool's. Blocks: call it off the main thread.
    nonisolated static func focus(in image: CGImage) -> CGPoint? {
        guard let faces = FaceStore.detectWithVision(image), let first = faces.first else { return nil }
        let all = faces.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
        return CGPoint(x: all.midX, y: all.midY)
    }

    /// The photo with its edits, `edge` pixels on its long edge (never enlarged), from its Smart Preview when the
    /// original can't be read. Blocks: call it off the main thread.
    nonisolated static func render(_ photo: ContactSheetPhoto, edge: CGFloat) -> CGImage? {
        let item = ExportItem(source: photo.source.original, adjustments: photo.adjustments, metadata: PhotoMetadata(),
                              keywords: [], rating: photo.rating, captureDate: photo.captureDate,
                              smartPreview: photo.source.smartPreview)
        let settings = WebGalleryWriter.exportSettings(quality: 90, longEdge: edge)
        return try? PhotoExporter.render(item, settings: settings, watermark: nil).image
    }
}
