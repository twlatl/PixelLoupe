import AppKit
import CoreData

/// Photo ▸ Enhance… (⌃⌥I, as in Lightroom; RAW-317): a confirmation with Super Resolution, then each selected photo is
/// upscaled in turn, in the background, with progress and Cancel in the Library's bottom bar, as the merges have.
extension CatalogWindowController {
    @objc func enhancePhotos(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil else { return }
        let order = state.photoOrder
        let ids = editing.photos(state.selectedPhotoIDs).map(\.objectID)
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        let jobs = editing.enhanceJobs(ids)
        guard !jobs.isEmpty else {
            NSSound.beep()
            return
        }
        let dialog = EnhanceDialog(jobs: jobs)
        dialog.alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Defaults.store.set(dialog.size.rawValue, forKey: SuperResolution.Size.defaultsKey)
            self?.startEnhance(jobs.filter { $0.problem(at: dialog.size) == nil }, size: dialog.size)
        }
    }

    /// The Develop panel's Enhance button: the photo shown, at the size chosen there.
    @objc func enhanceFromPanel(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil, let id = state.selectedPhotoIDs.first,
              let job = editing.enhanceJobs([id]).first else { return }
        var size = SuperResolution.Size.last
        if job.problem(at: size) != nil { size = .double }
        guard job.problem(at: size) == nil else {
            NSSound.beep()
            return
        }
        startEnhance([job], size: size)
    }

    /// The Develop panel's Compare with Original.
    @objc func compareWithOriginal(_ sender: Any?) {
        _ = perform(.beforeAfter(.original))
    }

    /// Enhances `jobs` one after another, adding each to the catalog as it's done.
    private func startEnhance(_ jobs: [PhotoEditing.EnhanceJob], size: SuperResolution.Size) {
        guard mergeTask == nil, !jobs.isEmpty else { return }
        let selectionAtStart = state.selectedPhotoIDs
        let state = state
        state.mergeMessage = nil
        state.mergeKind = .superResolution
        state.mergeStatus = LibraryState.ImportStatus(completed: 0, total: 100)
        let model = SuperResolutionModel.shared
        mergeTask = Task { [weak self] in
            var added: [NSManagedObjectID] = []
            var failure: Error?
            do {
                try await Self.waitForModel(model)
                for (index, job) in jobs.enumerated() {
                    try Task.checkCancellation()
                    guard let destination = self?.editing.enhanceDestination(for: job.url) else { continue }
                    let output = try await SuperResolution.run(source: job.url, adjustments: job.adjustments, destination: destination, size: size) { fraction in
                        Task { @MainActor in
                            // Not after it has finished.
                            guard state.mergeStatus != nil else { return }
                            let total = (Double(index) + fraction) / Double(jobs.count)
                            state.mergeStatus = LibraryState.ImportStatus(completed: Int(total * 100), total: 100)
                        }
                    }
                    guard let self else {
                        // The window closed after the file was written: don't leave it behind uncataloged.
                        try? FileManager.default.removeItem(at: destination)
                        return
                    }
                    if let id = editing.addEnhancedPhoto(output, at: destination, source: job.id) { added.append(id) }
                }
            } catch is CancellationError {
            } catch {
                failure = error
            }
            model.unload()
            guard let self else { return }
            mergeTask = nil
            state.mergeStatus = nil
            // Lightroom selects the result, unless the selection has moved on meanwhile.
            if !added.isEmpty, state.selectedPhotoIDs == selectionAtStart { state.selectedPhotoIDs = added }
            if let failure, let window {
                let alert = NSAlert()
                alert.messageText = String(localized: "The photo couldn’t be enhanced.")
                alert.informativeText = failure.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    /// Downloads the model if it isn't here, and waits for it.
    private static func waitForModel(_ model: SuperResolutionModel) async throws {
        model.download()
        while !model.isAvailable {
            if case .failed(let message) = model.state {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSLocalizedDescriptionKey: message])
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}

/// Lightroom's Enhance dialog, as an alert: the size, what will be made, what's left out and why, and the model's
/// download.
final class EnhanceDialog: NSObject {
    let alert = NSAlert()
    let sizes = NSSegmentedControl(labels: SuperResolution.Size.allCases.map { "\($0.rawValue)×" }, trackingMode: .selectOne,
                                   target: nil, action: nil)
    private let jobs: [PhotoEditing.EnhanceJob]
    private let model: SuperResolutionModel
    private let enhance: NSButton

    var size: SuperResolution.Size { SuperResolution.Size.allCases[max(sizes.selectedSegment, 0)] }

    init(jobs: [PhotoEditing.EnhanceJob], model: SuperResolutionModel = .shared) {
        self.jobs = jobs
        self.model = model
        alert.messageText = String(localized: "Enhance with Super Resolution")
        enhance = alert.addButton(withTitle: String(localized: "Enhance"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        super.init()
        // One photo's segments say its megapixels.
        let only = jobs.count == 1 ? jobs.first : nil
        var chosen = SuperResolution.Size.last
        if !jobs.contains(where: { $0.problem(at: chosen) == nil }) { chosen = .double }
        for (index, size) in SuperResolution.Size.allCases.enumerated() {
            if let only {
                sizes.setLabel(size.title(width: only.width, height: only.height), forSegment: index)
                sizes.setEnabled(size.fits(width: only.width, height: only.height), forSegment: index)
            }
            if size == chosen { sizes.selectedSegment = index }
        }
        sizes.target = self
        sizes.action = #selector(update)
        sizes.setAccessibilityLabel(String(localized: "Size"))
        sizes.sizeToFit()
        alert.accessoryView = sizes
        update()
    }

    @objc private func update() {
        let ready = jobs.filter { $0.problem(at: size) == nil }
        var lines: [String] = []
        if ready.count == 1, let job = ready.first {
            let dimensions = size.dimensions(width: job.width, height: job.height)
            lines.append(String(localized: "Makes a new \(dimensions.width) × \(dimensions.height) photo, stacked with the original."))
        } else if !ready.isEmpty {
            lines.append(String(localized: "Makes \(ready.count) new photos, each stacked with its original."))
        }
        lines += jobs.compactMap { $0.problem(at: size)?.localizedDescription }
        var canEnhance = !ready.isEmpty
        switch model.state {
        case .ready: break
        case .notDownloaded, .failed:
            lines.append(String(localized: "The Super Resolution model is downloaded first."))
        case .downloading:
            lines.append(String(localized: "The Super Resolution model is still downloading."))
        case .unavailable:
            lines.append(String(localized: "The Super Resolution model isn’t available yet."))
            canEnhance = false
        }
        alert.informativeText = lines.joined(separator: "\n\n")
        enhance.isEnabled = canEnhance
        alert.layout()
    }
}
