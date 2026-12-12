import CoreData
import Foundation

/// Photo ▸ Enhance, the catalog side (RAW-317): what can be enhanced, where the result goes, and adding it.
extension PhotoEditing {
    /// One photo to enhance, as the run needs it off the main thread.
    struct EnhanceJob: Sendable {
        var id: NSManagedObjectID
        var url: URL
        var adjustments: PhotoAdjustments
        var width: Int
        var height: Int
        /// Why it can't be enhanced at any size, or nil.
        var problem: SuperResolution.Problem?

        /// Why it can't be made `size`, or nil.
        func problem(at size: SuperResolution.Size) -> SuperResolution.Problem? {
            problem ?? (size.fits(width: width, height: height) ? nil : .tooLarge(url.lastPathComponent))
        }
    }

    func enhanceJobs(_ ids: [NSManagedObjectID]) -> [EnhanceJob] {
        photos(ids).map { photo in
            let url = photo.fileURL
            let width = Int(photo.pixelWidth), height = Int(photo.pixelHeight)
            let isResult = photo.enhancedSourceID != nil || SuperResolutionInfo.read(from: url) != nil
            let problem = FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false))
                ? SuperResolution.problem(url: url, width: width, height: height, isResult: isResult)
                : .offline(url.lastPathComponent)
            return EnhanceJob(id: photo.objectID, url: url, adjustments: photo.adjustments, width: width, height: height, problem: problem)
        }
    }

    /// Beside the original: `IMG_0001-Enhanced-SR.dng`, then `-Enhanced-SR-2`… when that name is taken.
    func enhanceDestination(for url: URL) -> URL? {
        guard let fileExtension = SuperResolution.fileExtension(for: url) else { return nil }
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + "-" + SuperResolution.suffix
        var candidate = folder.appending(path: "\(base).\(fileExtension)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(path: "\(base)-\(number).\(fileExtension)")
            number += 1
        }
        return candidate
    }

    /// Adds the upscaled photo to the catalog, stacked on its original, with the original's rating, label, keywords,
    /// metadata and Develop settings. Like an import, this isn't undoable.
    @discardableResult
    func addEnhancedPhoto(_ output: SuperResolution.Output, at url: URL, source id: NSManagedObjectID) -> NSManagedObjectID? {
        guard let source = photos([id]).first else { return nil }
        let added = addExternalEdits([
            ExternalEditOutput(
                job: ExternalEditJob(sourceID: id, item: ExportItem(source, includesDevelopSettings: false), mode: .copy, url: url),
                id: UUID(), pixelWidth: output.width, pixelHeight: output.height, orientation: 1, fileSize: output.fileSize
            ),
        ], stacksWithOriginal: true, collectionID: nil)
        guard let newID = added.first, let photo = photos([newID]).first else { return nil }
        let context = store.viewContext
        context.processPendingChanges()
        context.undoManager?.disableUndoRegistration()
        photo.enhancedSourceID = source.id
        if !output.adjustments.isDefault { photo.adjustments = output.adjustments }
        context.processPendingChanges()
        context.undoManager?.enableUndoRegistration()
        store.save()
        // Always rendered through Develop: the engine's own thumbnail of the DNG wouldn't have the original's settings.
        store.thumbnails.regenerate(id: photo.id, source: PhotoSourceLocation(original: url), adjustments: output.adjustments)
        return newID
    }
}
