import AppKit
import CoreData

/// Photo ▸ Photo Merge, as in Lightroom: HDR… (⌃H), Panorama… (⌃M) and HDR Panorama… show a sheet
/// previewing the merge of the selected photos with its options, then Merge runs it in the background
/// with progress (and Cancel) in the Library's bottom bar. HDR and Panorama with Previous Settings (⌃⇧H,
/// ⌃⇧M) merge straight away. The merged DNG joins the catalog beside its sources. Focus Stack… (⌃F, ⌃⇧F
/// with the last settings) works the same way on photos of any kind, and its result is a TIFF when they
/// aren't RAW.
extension CatalogWindowController {
    @objc func photoMergeHDR(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil else { return }
        let ids = selectedMergeIDs()
        let sources = editing.photoMergeSources(ids)
        guard sources.count >= 2 else {
            NSSound.beep()
            return
        }
        let sheet = HDRMergeSheetController(sources: sources, options: HDRMergeOptions.load())
        sheet.onFinish = { [weak self, weak sheet] options in
            guard let self, let sheet, let sheetWindow = sheet.window else { return }
            window.endSheet(sheetWindow)
            mergeSheet = nil
            guard let options else { return }
            options.save()
            startHDRMerge(ids, options: options)
        }
        mergeSheet = sheet
        window.beginSheet(sheet.window!)
    }

    @objc func photoMergePanorama(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil else { return }
        let ids = selectedMergeIDs()
        let sources = editing.photoMergeSources(ids)
        guard sources.count >= 2 else {
            NSSound.beep()
            return
        }
        showPanoramaSheet(ids, sources: sources, brackets: nil)
    }

    /// Photo ▸ Photo Merge ▸ HDR Panorama…: the selection split into bracket sets (``HDRBrackets``; their
    /// exposure compensation is read from the files, off the main thread), then the HDR Panorama Merge
    /// Preview. When they aren't sets of one bracket, Lightroom's alert offers a plain panorama instead.
    @objc func photoMergeHDRPanorama(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil, bracketTask == nil else { return }
        let ids = selectedMergeIDs()
        let sources = editing.photoMergeSources(ids)
        guard sources.count >= 2 else {
            NSSound.beep()
            return
        }
        bracketTask = Task { [weak self] in
            let brackets = await Self.findBrackets(sources)
            guard let self else { return }
            bracketTask = nil
            guard window.attachedSheet == nil, mergeTask == nil else { return }
            if let brackets {
                showPanoramaSheet(ids, sources: brackets.flatMap { $0 }, brackets: brackets)
            } else {
                offerPlainPanorama(ids, sources: sources)
            }
        }
    }

    @concurrent
    private nonisolated static func findBrackets(_ sources: [PhotoMergeSource]) async -> [[PhotoMergeSource]]? {
        HDRBrackets.sets(sources.map { $0.readingExposureBias() })
    }

    /// Lightroom's alert when the photos aren't sets of one bracket: Yes merges them as a plain panorama.
    private func offerPlainPanorama(_ ids: [NSManagedObjectID], sources: [PhotoMergeSource]) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = Self.bracketSizeAlert
        alert.informativeText = String(localized: "Merge To Non-HDR Panorama Instead?")
        alert.addButton(withTitle: String(localized: "Yes"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            // Once the alert has gone: the window still has it as its sheet here.
            Task { @MainActor in self?.showPanoramaSheet(ids, sources: sources, brackets: nil) }
        }
    }

    static let bracketSizeAlert = String(localized: "Unable To Detect HDR Exposure Bracket Size")

    /// The Panorama Merge Preview sheet (HDR Panorama's with `brackets`), then the merge.
    private func showPanoramaSheet(_ ids: [NSManagedObjectID], sources: [PhotoMergeSource], brackets: [[PhotoMergeSource]]?) {
        guard let window, window.attachedSheet == nil else { return }
        let sheet = PanoramaMergeSheetController(sources: sources, brackets: brackets, options: PanoramaMergeOptions.load())
        sheet.onFinish = { [weak self, weak sheet] options in
            guard let self, let sheet, let sheetWindow = sheet.window else { return }
            window.endSheet(sheetWindow)
            mergeSheet = nil
            guard let options else { return }
            options.save()
            startPanoramaMerge(ids, options: options, brackets: brackets)
        }
        mergeSheet = sheet
        window.beginSheet(sheet.window!)
    }

    @objc func photoMergeHDRWithPreviousSettings(_ sender: Any?) {
        mergeWithPreviousSettings(.hdr)
    }

    @objc func photoMergePanoramaWithPreviousSettings(_ sender: Any?) {
        mergeWithPreviousSettings(.panorama)
    }

    /// Lightroom's headless merge: the last settings, no preview. Photos that can't be merged get an
    /// alert saying why, rather than a merge that fails in the background.
    func mergeWithPreviousSettings(_ kind: PhotoMergeKind) {
        guard let window, window.attachedSheet == nil, mergeTask == nil else { return }
        let ids = selectedMergeIDs()
        if let problem = PhotoMergeSource.problem(merging: editing.photoMergeSources(ids)) {
            let alert = NSAlert()
            alert.messageText = String(localized: "The photos can’t be merged.")
            alert.informativeText = problem.localizedDescription
            alert.beginSheetModal(for: window, completionHandler: nil)
            return
        }
        switch kind {
        case .hdr: startHDRMerge(ids, options: HDRMergeOptions.load())
        case .panorama: startPanoramaMerge(ids, options: PanoramaMergeOptions.load())
        // No headless HDR Panorama, as in Lightroom.
        // Focus Stack starts from its own menu items.
        case .hdrPanorama, .focusStack, .superResolution, .renderDNG: break
        }
    }

    @objc func photoMergeFocusStack(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil else { return }
        let ids = selectedMergeIDs()
        let sources = editing.photoMergeSources(ids)
        guard !showFocusStackProblem(sources) else { return }
        let sheet = FocusStackSheetController(sources: sources, options: FocusStackOptions.load())
        sheet.onFinish = { [weak self, weak sheet] result in
            guard let self, let sheet, let sheetWindow = sheet.window else { return }
            window.endSheet(sheetWindow)
            mergeSheet = nil
            guard let result else { return }
            result.options.save()
            startFocusStack(ids, options: result.options, excluding: result.excluding)
        }
        mergeSheet = sheet
        window.beginSheet(sheet.window!)
    }

    @objc func photoMergeFocusStackWithPreviousSettings(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, mergeTask == nil else { return }
        let ids = selectedMergeIDs()
        guard !showFocusStackProblem(editing.photoMergeSources(ids)) else { return }
        startFocusStack(ids, options: FocusStackOptions.load(), excluding: [])
    }

    /// Says why `sources` can't be stacked, if they can't, rather than a stack that fails in the background.
    private func showFocusStackProblem(_ sources: [PhotoMergeSource]) -> Bool {
        guard let window, let problem = FocusStackMerger.problem(merging: sources) else { return false }
        let alert = NSAlert()
        alert.messageText = String(localized: "The photos can’t be stacked.")
        alert.informativeText = problem.localizedDescription
        alert.beginSheetModal(for: window, completionHandler: nil)
        return true
    }

    /// Stacks the photos in the background, leaving out `excluding` (the photos unchecked in the sheet,
    /// which stay out of the result's stack and its keywords too).
    private func startFocusStack(_ ids: [NSManagedObjectID], options: FocusStackOptions, excluding: Set<URL>) {
        let stacked = editing.photos(ids).filter { !excluding.contains($0.fileURL) }.map(\.objectID)
        let sources = editing.photoMergeSources(stacked)
        startMerge(
            stacked, kind: .focusStack, createsStack: options.createsStack, fileExtension: FocusStackMerger.fileExtension(for: sources)
        ) { [options] destination, thumbnails, progress in
            let result = try await FocusStackRunner.run(
                sources: sources, options: options, destination: destination, thumbnailDirectory: thumbnails, progress: progress
            )
            let note = result.mergedCount < result.photoCount ? String(localized: "\(result.mergedCount) of \(result.photoCount) photos merged") : nil
            return (result.output, note)
        }
    }

    @objc func cancelPhotoMerge(_ sender: Any?) {
        mergeTask?.cancel()
    }

    /// The selected photos to merge, in grid order (videos left out).
    private func selectedMergeIDs() -> [NSManagedObjectID] {
        let order = state.photoOrder
        return editing.photos(state.selectedPhotoIDs)
            .filter { !$0.isVideo }
            .map(\.objectID)
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    private func startHDRMerge(_ ids: [NSManagedObjectID], options: HDRMergeOptions) {
        let sources = editing.photoMergeSources(ids)
        startMerge(ids, kind: .hdr, createsStack: options.createsStack) { destination, thumbnails, progress in
            let output = try await HDRMergeRunner.run(
                sources: sources, options: options, destination: destination, thumbnailDirectory: thumbnails, progress: progress
            )
            return (output, nil)
        }
    }

    private func startPanoramaMerge(_ ids: [NSManagedObjectID], options: PanoramaMergeOptions, brackets: [[PhotoMergeSource]]? = nil) {
        let sources = editing.photoMergeSources(ids)
        let kind: PhotoMergeKind = brackets == nil ? .panorama : .hdrPanorama
        startMerge(ids, kind: kind, createsStack: options.createsStack) { destination, thumbnails, progress in
            let result = try await PanoramaMergeRunner.run(
                sources: sources, brackets: brackets, options: options, destination: destination,
                thumbnailDirectory: thumbnails, progress: progress
            )
            let note = result.mergedCount < result.photoCount ? (brackets == nil
                ? String(localized: "\(result.mergedCount) of \(result.photoCount) photos merged")
                : String(localized: "\(result.mergedCount) of \(result.photoCount) bracket sets merged")) : nil
            return (result.output, note)
        }
    }

    /// Runs a merge in the background with progress and Cancel in the bottom bar, then adds the result
    /// to the catalog (and selects it). `run` writes the merged file and says what to note when done.
    private func startMerge(
        _ ids: [NSManagedObjectID], kind: PhotoMergeKind, createsStack: Bool, fileExtension: String = "dng",
        run: @escaping @Sendable (URL, URL, @escaping @Sendable (Double) -> Void) async throws -> (PhotoMergeOutput, String?)
    ) {
        guard mergeTask == nil, let destination = editing.mergeDestination(for: ids, kind: kind, fileExtension: fileExtension) else { return }
        let thumbnails = store.thumbnails.directory
        let selectionAtStart = state.selectedPhotoIDs
        let state = state
        state.mergeMessage = nil
        state.mergeKind = kind
        state.mergeStatus = LibraryState.ImportStatus(completed: 0, total: 100)
        mergeTask = Task { [weak self] in
            let result: Result<(PhotoMergeOutput, String?), Error>
            do {
                result = .success(try await run(destination, thumbnails) { fraction in
                    Task { @MainActor in
                        // Not after it has finished.
                        guard state.mergeStatus != nil else { return }
                        state.mergeStatus = LibraryState.ImportStatus(completed: Int(fraction * 100), total: 100)
                    }
                })
            } catch {
                result = .failure(error)
            }
            guard let self else {
                // The window closed after the file was written: don't leave it behind uncataloged.
                if case .success(let output) = result { try? FileManager.default.removeItem(at: output.0.url) }
                return
            }
            mergeTask = nil
            state.mergeStatus = nil
            switch result {
            case .success(let (output, note)):
                // Lightroom selects the result, unless the selection has moved on meanwhile. Checked first:
                // stacking the sources (Create Stack) hides them, which empties the selection.
                let selectionKept = state.selectedPhotoIDs == selectionAtStart
                // Written before Cancel arrived, so it joins the catalog rather than being left on disk.
                let id = editing.addMergedPhoto(output, sources: ids, createsStack: createsStack)
                if let id, selectionKept { state.selectedPhotoIDs = [id] }
                if let note { showMergeNote(note) }
            case .failure(let error) where error is CancellationError:
                break
            case .failure(let error):
                guard let window else { return }
                let alert = NSAlert()
                alert.messageText = String(localized: "The photos couldn’t be merged.")
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    /// Shows a note about the finished merge in the bottom bar for a few seconds.
    func showMergeNote(_ note: String) {
        let state = state
        state.mergeMessage = note
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if state.mergeMessage == note { state.mergeMessage = nil }
        }
    }
}
