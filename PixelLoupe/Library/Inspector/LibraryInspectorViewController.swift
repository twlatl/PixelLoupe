import AppKit
import CoreData
import SwiftUI

/// The Library's right sidebar: Histogram (not editable) and Keywords, Metadata and Location for the selected
/// photos, Assisted Culling for the source, and Assisted Culling Info for the target photo.
final class LibraryInspectorViewController: NSViewController {
    enum Target: Int {
        /// Metadata edits go to the target (first selected) photo.
        case targetPhoto
        /// Metadata edits go to every selected photo.
        case selectedPhotos
    }

    private let store: CatalogStore
    private let state: LibraryState
    private lazy var editing = PhotoEditing(store: store)

    let histogram = HistogramView()
    let keywordField = KeywordField()
    private lazy var keywordsSection = InspectorSectionView(title: String(localized: "Keywords"), content: keywordField)
    private(set) lazy var keywordList = KeywordListView(store: store)
    private var aiSection: InspectorSectionView?
    private lazy var keywordListSection = InspectorSectionView(title: String(localized: "Keyword List"), content: keywordList)
    let metadataPanel = MetadataPanelView()
    let locationPanel = LocationPanelView()
    /// AI search, below the Location panel (RAW-340).
    let aiPanel = LibraryAIPanelView()
    let cullingPanel = CullingPanelView()
    let cullingInfoPanel = CullingInfoPanelView()
    private(set) var cullingCriteria = CullingCriteria.saved
    /// Asks before Replace overwrites locations cameras recorded (`count` photos); tests answer it.
    var confirmReplacingCameraLocations: @MainActor (_ count: Int) -> Bool = LibraryInspectorViewController.confirmReplacing
    let setPopUp = NSPopUpButton()
    let presetPopUp = NSPopUpButton()
    let targetControl = NSSegmentedControl(labels: [String(localized: "Target Photo"), String(localized: "Selected Photos")], trackingMode: .selectOne, target: nil, action: nil)

    private static let setKey = "LibraryMetadataSet"
    private static let targetKey = "LibraryMetadataTarget"

    /// Metadata of the shown photos, by object ID (read from files off the main thread).
    private var fileMetadata: [NSManagedObjectID: FileMetadata] = [:]
    private var loadTask: Task<Void, Never>?
    private var histogramTask: Task<Void, Never>?
    /// The photos whose metadata is read when several are selected (enough to tell what's mixed).
    static let maximumComparedPhotos = 200

    var target: Target {
        get { Target(rawValue: targetControl.selectedSegment) ?? .selectedPhotos }
        set { targetControl.selectedSegment = newValue.rawValue }
    }

    init(store: CatalogStore, state: LibraryState) {
        self.store = store
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Building

    override func loadView() {
        histogram.showsClippingIndicators = false
        histogram.isEditingEnabled = false

        keywordField.onAdd = { [weak self] names in self?.addKeywords(names) }
        keywordField.onRemove = { [weak self] name in self?.removeKeyword(name) }
        keywordList.onAssign = { [weak self] id, on in self?.assignKeyword(id, on: on) }
        keywordList.onShowPhotos = { [weak self] pathKey in self?.showPhotos(withKeyword: pathKey) }
        keywordList.onCommand = { [weak self] command, id in self?.perform(command, on: id) }

        for set in MetadataSet.all {
            setPopUp.addItem(withTitle: set.title)
            setPopUp.lastItem?.representedObject = set.id
        }
        setPopUp.controlSize = .small
        setPopUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        setPopUp.selectItem(at: MetadataSet.all.firstIndex { $0.id == Defaults.store.string(forKey: Self.setKey) } ?? -1)
        if setPopUp.indexOfSelectedItem < 0 { setPopUp.selectItem(at: 0) }
        setPopUp.target = self
        setPopUp.action = #selector(setChanged(_:))
        setPopUp.setAccessibilityLabel(String(localized: "Metadata set"))
        setPopUp.setAccessibilityIdentifier("metadataSet")

        presetPopUp.controlSize = .small
        presetPopUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        presetPopUp.target = self
        presetPopUp.action = #selector(presetChosen(_:))
        presetPopUp.setAccessibilityLabel(String(localized: "Metadata preset"))
        presetPopUp.setAccessibilityIdentifier("metadataPreset")
        presetPopUp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buildPresetMenu()
        let presetTitle = NSTextField(labelWithString: String(localized: "Preset"))
        presetTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        presetTitle.textColor = .secondaryLabelColor
        let presetRow = NSStackView(views: [presetTitle, presetPopUp])

        targetControl.controlSize = .small
        targetControl.selectedSegment = Defaults.store.object(forKey: Self.targetKey) as? Int ?? Target.selectedPhotos.rawValue
        targetControl.target = self
        targetControl.action = #selector(targetChanged(_:))
        targetControl.setAccessibilityIdentifier("metadataTarget")

        metadataPanel.onEdit = { [weak self] id, value in self?.edit(id, value) }
        metadataPanel.onAction = { [weak self] action in self?.perform(action) }
        metadataPanel.show(MetadataSet.named(setPopUp.selectedItem?.representedObject as? String ?? "Default"))
        locationPanel.onApply = { [weak self] location, replace in self?.setLocation(location, replacing: replace) }
        locationPanel.onRemove = { [weak self] in self?.removeLocation() }
        aiPanel.onSubmit = { [weak self] prompt in
            guard let self else { return [] }
            return try await AILibrarySearcher(store: store).search(prompt)
        }
        aiPanel.onSelect = { [weak self] ids in self?.state.selectedPhotoIDs = ids }
        aiPanel.isEnabled = AIConnections.shared.anyConnected
        aiPanel.status = AIConnections.shared.anyConnected
            ? String(localized: "Ask for photos, e.g. “select photos of airplanes”.")
            : String(localized: "Connect an AI provider in Settings ▸ AI to use this panel.")
        cullingPanel.criteria = cullingCriteria
        cullingPanel.onCriteriaChange = { [weak self] criteria in self?.setCullingCriteria(criteria) }
        cullingPanel.onReview = { [weak self] kind in self?.reviewCulling(kind) }
        cullingPanel.onAnalyze = { [weak self] in self?.analyzeSource(again: false) }
        cullingPanel.onReanalyze = { [weak self] in self?.analyzeSource(again: true) }
        cullingPanel.onApply = { [weak self] in self?.applyCullingFlags() }
        cullingPanel.onAutoStack = { [weak self] in self?.showAutoStack() }

        let metadataContent = NSStackView(views: [presetRow, targetControl, metadataPanel])
        metadataContent.orientation = .vertical
        metadataContent.alignment = .centerX
        metadataContent.spacing = 10
        for view in [presetRow, metadataPanel] {
            view.widthAnchor.constraint(equalTo: metadataContent.widthAnchor).isActive = true
        }

        // Kept so the toolbar's sparkle can expand the panel.
        let ai = InspectorSectionView(title: String(localized: "AI"), content: aiPanel)
        aiSection = ai
        let sections = [
            InspectorSectionView(title: String(localized: "Histogram"), content: histogram),
            InspectorSectionView(title: String(localized: "Assisted Culling"), accessory: cullingPanel.actionButton, content: cullingPanel),
            InspectorSectionView(title: String(localized: "Assisted Culling Info"), content: cullingInfoPanel),
            keywordsSection,
            keywordListSection,
            InspectorSectionView(title: String(localized: "Metadata"), accessory: setPopUp, content: metadataContent),
            InspectorSectionView(title: String(localized: "Location"), content: locationPanel),
            ai,
        ]
        let stack = NSStackView(views: sections)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 20, right: 14)
        for section in sections {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        }

        let document = FlippedView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        let scrollView = NSScrollView()
        scrollView.documentView = document
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.setAccessibilityIdentifier("libraryInspector")
        document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true
        document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor).isActive = true
        view = scrollView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        state.addObserver(self) { [weak self] change in
            switch change {
            case .selection: self?.selectionChanged()
            case .filter: self?.filterChanged()
            default: break
            }
        }
        store.cullingAnalysis.onProgress = { [weak self] progress in
            self?.cullingProgress = progress
            self?.updateCulling()
        }
        cullingProgress = store.cullingAnalysis.progress
        cullingScope = state.filter.scope
        NotificationCenter.default.addObserver(
            self, selector: #selector(contextObjectsDidChange(_:)),
            name: .NSManagedObjectContextObjectsDidChange, object: store.viewContext
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(thumbnailDidUpdate(_:)),
            name: ThumbnailStore.didUpdateNotification, object: store.thumbnails
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceStatusDidChange(_:)),
            name: SmartPreviewStore.didChangeNotification, object: store.smartPreviews
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceStatusDidChange(_:)),
            name: FileAvailability.didChangeNotification, object: store.availability
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(aiConnectionsDidChange(_:)),
            name: AIConnections.didChangeNotification, object: nil
        )
        keywordList.reload()
        selectionChanged()
        updateCulling()
    }

    // MARK: - Photos

    private var selectedPhotos: [Photo] { editing.photos(state.selectedPhotoIDs) }

    /// The photos metadata edits go to.
    private var editTargets: [NSManagedObjectID] {
        target == .targetPhoto ? Array(state.selectedPhotoIDs.prefix(1)) : state.selectedPhotoIDs
    }

    /// The photos whose values are shown: the target photo, or (up to a limit) all selected.
    private var shownPhotos: [Photo] {
        let photos = selectedPhotos
        return target == .targetPhoto ? Array(photos.prefix(1)) : Array(photos.prefix(Self.maximumComparedPhotos))
    }

    private func selectionChanged() {
        updateHistogram()
        updateCullingInfo()
        updateKeywords()
        keywordList.updateMembership(for: selectedPhotos)
        loadFileMetadata()
    }

    @objc private func contextObjectsDidChange(_ notification: Notification) {
        let ids = Set(state.selectedPhotoIDs)
        let changed = [NSUpdatedObjectsKey, NSRefreshedObjectsKey, NSInsertedObjectsKey, NSDeletedObjectsKey].contains { key in
            (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { ids.contains($0.objectID) || $0 is Tag } ?? false
        }
        // The keyword tree and its counts follow edits to keywords and to which photos have them.
        let keywordsChanged = [NSUpdatedObjectsKey, NSInsertedObjectsKey, NSDeletedObjectsKey, NSRefreshedObjectsKey].contains { key in
            (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is Tag } ?? false
        }
        if keywordsChanged { scheduleKeywordListReload() }
        // Scores, flags, photos added or removed: the culling counts.
        if [NSUpdatedObjectsKey, NSInsertedObjectsKey, NSDeletedObjectsKey].contains(where: {
            (notification.userInfo?[$0] as? Set<NSManagedObject>)?.contains { $0 is Photo } ?? false
        }) { scheduleCullingUpdate() }
        guard changed else { return }
        updateCullingInfo()
        updateKeywords()
        updateMetadata()
    }

    private var keywordListReloadScheduled = false

    /// Rebuilds the Keyword List shortly after the last change (counts are one query, but edits come in bursts).
    private func scheduleKeywordListReload() {
        guard !keywordListReloadScheduled else { return }
        keywordListReloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            keywordListReloadScheduled = false
            keywordList.reload()
            keywordList.updateMembership(for: selectedPhotos)
        }
    }

    @objc private func sourceStatusDidChange(_ notification: Notification) {
        histogram.sourceStatus = selectedPhotos.first.flatMap(store.sourceStatus)
        updateCullingInfo()
    }

    @objc private func thumbnailDidUpdate(_ notification: Notification) {
        guard let id = notification.userInfo?["id"] as? UUID, selectedPhotos.first?.id == id else { return }
        updateHistogram()
    }

    // MARK: - Histogram

    /// From the photo's thumbnail, which already shows its edits (fast, no decoding).
    private func updateHistogram() {
        histogramTask?.cancel()
        guard let photo = selectedPhotos.first else {
            histogram.histogram = nil
            histogram.shootingInfo = ShootingInfo()
            histogram.sourceStatus = nil
            return
        }
        histogram.sourceStatus = store.sourceStatus(of: photo)
        let thumbnails = store.thumbnails, id = photo.id, url = photo.fileURL
        histogramTask = Task { [weak self] in
            let image = await thumbnails.image(for: id)
            let result = await Self.histogram(of: image.map { HistogramCalculator.Input(image: CIImage(cgImage: $0)) }, url: url)
            guard let self, !Task.isCancelled else { return }
            histogram.histogram = result.histogram
            histogram.shootingInfo = result.info
        }
    }

    @concurrent
    nonisolated private static func histogram(of input: HistogramCalculator.Input?, url: URL) async -> (histogram: Histogram?, info: ShootingInfo) {
        (input.flatMap { HistogramCalculator.histogram(of: $0.image) }, ShootingInfo.read(from: url))
    }

    // MARK: - Keywords

    private func updateKeywords() {
        let photos = selectedPhotos
        keywordField.isEnabled = !photos.isEmpty
        var counts: [String: Int] = [:]
        var shown: [String: Tag] = [:]
        for photo in photos {
            for tag in photo.tags {
                counts[tag.pathKey, default: 0] += 1
                shown[tag.pathKey] = tag
            }
        }
        keywordField.keywords = counts.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { KeywordField.Keyword(name: shown[$0]!.name, path: shown[$0]!.displayPath, isOnAll: counts[$0] == photos.count) }
    }

    /// Photo ▸ Add Keywords (⌘K): opens the Keywords panel and puts the cursor in it.
    /// Expands the AI panel and puts the cursor in its field, for the toolbar's sparkle.
    func focusAI() {
        aiSection?.expand()
        view.layoutSubtreeIfNeeded()
        aiPanel.focus()
    }

    @objc private func aiConnectionsDidChange(_ notification: Notification) {
        let connected = AIConnections.shared.anyConnected
        aiPanel.isEnabled = connected
        if !connected {
            aiPanel.status = String(localized: "Connect an AI provider in Settings ▸ AI to use this panel.")
        }
    }

    func focusKeywords() {
        keywordsSection.expand()
        view.layoutSubtreeIfNeeded()
        keywordField.scrollToVisible(keywordField.bounds)
        keywordField.focus()
    }

    /// Chooses among keywords that share a name, when a typed name could mean any of them. Replaced
    /// in tests; by default a pop-up menu of the paths (or `nil` if dismissed).
    var chooseKeyword: ([Tag]) -> Tag? = { options in
        let menu = NSMenu(title: String(localized: "Choose Keyword"))
        menu.addItem(withTitle: String(localized: "“\(options[0].name)” is in several places:"), action: nil, keyEquivalent: "").isEnabled = false
        for (index, tag) in options.enumerated() {
            let item = NSMenuItem(title: tag.displayPath, action: nil, keyEquivalent: "")
            item.tag = index
            menu.addItem(item)
        }
        guard let window = NSApp.keyWindow, let view = window.firstResponder as? NSView ?? window.contentView else { return nil }
        let chosen = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height), in: view)
        return chosen ? options[menu.highlightedItem?.tag ?? 0] : nil
    }

    /// Adds typed keywords to the selected photos: `A > B > C` makes that path, a plain name uses the
    /// one keyword with that name (asking when there are several), and a new name makes a top-level keyword.
    func addKeywords(_ texts: [String]) {
        let context = store.viewContext
        var tags: [Tag] = []
        for text in texts {
            switch Tag.resolve(text, in: context) {
            case .tag(let tag)?: tags.append(tag)
            case .ambiguous(let options)?: if let chosen = chooseKeyword(options) { tags.append(chosen) }
            case nil: break
            }
        }
        guard !tags.isEmpty else { return }
        editing.edit(state.selectedPhotoIDs, actionName: tags.count == 1 ? String(localized: "Add Keyword") : String(localized: "Add Keywords")) { photo in
            for tag in tags { photo.tags.insert(tag) }
        }
        updateKeywords()
    }

    /// Removes a keyword (by its path, or its name when that's unambiguous) from the selected photos.
    func removeKeyword(_ path: String) {
        editing.edit(state.selectedPhotoIDs, actionName: String(localized: "Remove Keyword")) { photo in
            for tag in photo.tags where tag.displayPath.caseInsensitiveCompare(path) == .orderedSame { photo.tags.remove(tag) }
        }
        updateKeywords()
    }

    // MARK: - Keyword List

    /// A checkbox in the Keyword List: puts the keyword on, or takes it off, the selected photos.
    func assignKeyword(_ id: NSManagedObjectID, on: Bool) {
        guard let tag = try? store.viewContext.existingObject(with: id) as? Tag else { return }
        editing.edit(state.selectedPhotoIDs, actionName: on ? String(localized: "Add Keyword") : String(localized: "Remove Keyword")) { photo in
            if on { photo.tags.insert(tag) } else { photo.tags.remove(tag) }
        }
        updateKeywords()
        keywordList.updateMembership(for: selectedPhotos)
    }

    /// The arrow beside a keyword's count: shows its photos (and those of keywords below it) in All
    /// Photographs, chosen in the Library Filter's Keyword column, as in Lightroom.
    func showPhotos(withKeyword pathKey: String) {
        state.presentation = .grid
        var filter = state.filter
        filter.scope = .allPhotos
        filter.metadata.select(keywords: [pathKey])
        state.filter = filter
        state.isFilterBarVisible = true
    }

    private func perform(_ command: KeywordListView.Command, on id: NSManagedObjectID?) {
        let tag = id.flatMap { try? store.viewContext.existingObject(with: $0) as? Tag }
        let keywords = KeywordEditing(store: store)
        func report(_ error: Error) {
            if let window = view.window { NSAlert(error: error).beginSheetModal(for: window) } else { NSAlert(error: error).runModal() }
        }
        switch command {
        case .create:
            guard let name = promptForName(title: tag.map { String(localized: "Create Keyword Inside “\($0.name)”") } ?? String(localized: "Create Keyword"), value: "", button: String(localized: "Create")) else { return }
            do { try keywords.create(named: name, in: tag) } catch { report(error) }
        case .rename:
            guard let tag, let name = promptForName(title: String(localized: "Rename Keyword"), value: tag.name, button: String(localized: "Rename")) else { return }
            do { try keywords.rename(tag, to: name) } catch { report(error) }
        case .delete:
            guard let tag else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "Delete the keyword “\(tag.name)”?")
            let inside = tag.children.count
            let keepNote = String(localized: "Photos keep their other keywords. You can undo this.")
            alert.informativeText = inside > 0
                ? String(localized: "The \(inside) keywords inside it will be deleted too.") + " " + keepNote
                : keepNote
            alert.addButton(withTitle: String(localized: "Delete"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.buttons[0].hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            keywords.delete(tag)
        case .edit:
            guard let tag else { return }
            editKeyword(tag, using: keywords)
        }
    }

    private func promptForName(title: String, value: String, button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityLabel(String(localized: "Keyword name"))
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    /// Synonyms and export options, like Lightroom's Edit Keyword Tag dialog.
    private func editKeyword(_ tag: Tag, using keywords: KeywordEditing) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Edit Keyword “\(tag.name)”")
        let synonymsLabel = NSTextField(labelWithString: String(localized: "Synonyms (one per line)"))
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 70))
        text.string = tag.synonyms.joined(separator: "\n")
        text.isRichText = false
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: 70))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let onExport = NSButton(checkboxWithTitle: String(localized: "Include on Export"), target: nil, action: nil)
        let parents = NSButton(checkboxWithTitle: String(localized: "Export Containing Keywords"), target: nil, action: nil)
        let synonyms = NSButton(checkboxWithTitle: String(localized: "Export Synonyms"), target: nil, action: nil)
        let person = NSButton(checkboxWithTitle: String(localized: "This keyword is a person"), target: nil, action: nil)
        for (box, on) in [(onExport, tag.includeOnExport), (parents, tag.includeParents), (synonyms, tag.includeSynonyms), (person, tag.isPerson)] {
            box.state = on ? .on : .off
        }
        let stack = NSStackView(views: [synonymsLabel, scroll, onExport, parents, synonyms, person])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 190)
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        keywords.update(
            tag, synonyms: text.string.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            includeOnExport: onExport.state == .on, includeParents: parents.state == .on, includeSynonyms: synonyms.state == .on,
            isPerson: person.state == .on)
    }

    // MARK: - Metadata

    private func loadFileMetadata() {
        loadTask?.cancel()
        let photos = shownPhotos
        let needed = photos.filter { fileMetadata[$0.objectID] == nil }.map { ($0.objectID, $0.fileURL) }
        updateMetadata()
        guard !needed.isEmpty else { return }
        loadTask = Task { [weak self] in
            let loaded = await Self.read(needed.map(\.1))
            guard let self, !Task.isCancelled else { return }
            for ((id, _), metadata) in zip(needed, loaded) { fileMetadata[id] = metadata }
            // Keep the cache to roughly what's shown.
            if fileMetadata.count > Self.maximumComparedPhotos * 4 {
                let keep = Set(state.selectedPhotoIDs.prefix(Self.maximumComparedPhotos))
                fileMetadata = fileMetadata.filter { keep.contains($0.key) }
            }
            updateMetadata()
        }
    }

    @concurrent
    nonisolated private static func read(_ urls: [URL]) async -> [FileMetadata] {
        urls.map { FileMetadata.read(from: $0) }
    }

    /// What's shown for each shown photo.
    private var shownValues: [MetadataValues] {
        shownPhotos.map { MetadataValues(info: .init(photo: $0), file: fileMetadata[$0.objectID] ?? FileMetadata()) }
    }

    private func updateMetadata() {
        let values = shownValues
        metadataPanel.display({ MetadataValues.common($0, of: values) }, isEditingEnabled: !values.isEmpty)
        updateLocation()
    }

    // MARK: - Location

    /// Where a photo was taken as shown: the catalog's location, or the file's while it hasn't been
    /// read into the catalog yet (see `LocationBackfill`).
    private func shownLocation(of photo: Photo) -> GPSCoordinate? {
        if photo.locationRead || photo.locationKind != .file { return photo.location }
        return fileMetadata[photo.objectID]?.coordinate.flatMap { GPSCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// Whether a photo has a location, for Apply (which leaves those alone).
    private func hasLocation(_ photo: Photo) -> Bool {
        shownLocation(of: photo) != nil || (photo.locationKind == .file && photo.hasGPS)
    }

    /// The photos the Location panel shows and changes: every selected photo. Unlike Metadata it
    /// doesn't follow Target Photo / Selected Photos, which is out of sight in the Metadata section;
    /// giving a place to the photos selected (on the map, say) is what's meant.
    private var locationTargets: [NSManagedObjectID] { state.selectedPhotoIDs }

    /// The Location panel shows the selected photos' location: one, several, or none.
    private func updateLocation() {
        let photos = editing.photos(Array(locationTargets.prefix(Self.maximumComparedPhotos)))
        let locations = photos.map(shownLocation(of:))
        let first = locations.first ?? nil
        let isMixed = locations.dropFirst().contains { $0 != first }
        locationPanel.show(isMixed ? nil : first, isMixed: isMixed, hasPhotos: !photos.isEmpty)
    }

    /// Gives the selected photos `location`: those without one, or all of them (`replacing`, after
    /// asking when that overwrites a location the camera recorded). One undoable step; the files aren't
    /// changed.
    func setLocation(_ location: GPSCoordinate, replacing: Bool) {
        let photos = editing.photos(locationTargets)
        let changing = photos.filter { replacing ? $0.location != location : !hasLocation($0) }
        guard !changing.isEmpty else { NSSound.beep(); return }
        if replacing {
            let fromCamera = changing.filter { $0.locationKind == .file && hasLocation($0) }.count
            guard fromCamera == 0 || confirmReplacingCameraLocations(fromCamera) else { return }
        }
        editing.edit(changing.map(\.objectID), actionName: String(localized: "Set Location")) { $0.setLocationOverride(.set, location) }
        updateMetadata()
    }

    /// Removes the selected photos' location, even one the camera recorded.
    func removeLocation() {
        let changing = editing.photos(locationTargets).filter { $0.locationKind != .cleared }
        guard !changing.isEmpty else { return }
        editing.edit(changing.map(\.objectID), actionName: String(localized: "Remove Location")) { $0.setLocationOverride(.cleared) }
        updateMetadata()
    }

    private static func confirmReplacing(_ count: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = count == 1
            ? String(localized: "Replace the location the camera recorded?")
            : String(localized: "Replace the locations the camera recorded for \(count) photos?")
        alert.informativeText = String(localized: "Only the catalog changes; the original files keep theirs. Undo puts the camera's location back.")
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    func edit(_ id: MetadataField.ID, _ value: String) {
        let targets = editTargets
        if id == .label {
            editing.setColorLabel(ColorLabel.allCases.first { $0.title == value } ?? .none, for: targets)
            updateMetadata()
            return
        }
        // GPS is the photo's location: text that isn't one can't be stored (empty removes it).
        if id == .gps, !value.trimmingCharacters(in: .whitespaces).isEmpty, GPSCoordinate(parsing: value) == nil {
            NSSound.beep()
            updateMetadata()
            return
        }
        // Only photos whose shown value changes.
        let changing = editing.photos(targets).filter { photo in
            MetadataValues(info: .init(photo: photo), file: fileMetadata[photo.objectID] ?? FileMetadata()).value(id) != value
        }
        guard !changing.isEmpty else { return }
        editing.edit(changing.map(\.objectID), actionName: String(localized: "Edit \(MetadataField.field(id).label)")) { photo in
            var metadata = photo.metadata
            metadata[id] = value
            photo.metadata = metadata
        }
        updateMetadata()
    }

    @objc private func setChanged(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        Defaults.store.set(id, forKey: Self.setKey)
        metadataPanel.show(MetadataSet.named(id))
        updateMetadata()
    }

    @objc private func targetChanged(_ sender: NSSegmentedControl) {
        Defaults.store.set(sender.selectedSegment, forKey: Self.targetKey)
        loadFileMetadata()
    }

    private func perform(_ action: MetadataField.Action) {
        guard let photo = selectedPhotos.first else { return }
        switch action {
        case .showFolder:
            if let path = photo.folder?.path {
                state.presentation = .grid
                state.filter.scope = .folder(path: path)
            }
        case .revealInFinder:
            NSWorkspace.shared.activateFileViewerSelecting([photo.fileURL])
        case .openMap:
            guard let coordinate = shownLocation(of: photo),
                  let url = URL(string: "maps://?ll=\(coordinate.latitude),\(coordinate.longitude)&q=\(photo.fileName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")
            else { NSSound.beep(); return }
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Assisted Culling

    private var cullingProgress: LibraryState.ImportStatus?
    private var cullingUpdateScheduled = false
    private var cullingScope = LibraryFilter.Scope.allPhotos

    /// The source's photos, as the grid shows them before the Library Filter bar.
    private func sourceRequest(_ predicates: NSPredicate...) -> NSFetchRequest<Photo> {
        let request = Photo.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [state.filter.scopePredicate] + predicates)
        return request
    }

    private func filterChanged() {
        if state.filter.scope != cullingScope {
            cullingScope = state.filter.scope
            updateCulling()
        } else {
            cullingPanel.show(cullingCounts, progress: cullingProgress, review: state.filter.cullReview?.kind)
        }
    }

    private var cullingCounts: CullingPanelView.Counts?

    /// Counts the source's Selects, Rejects and photos to analyze, and shows them.
    private func updateCulling() {
        let context = store.viewContext
        func count(_ predicate: NSPredicate) -> Int {
            // A count that fails reports NSNotFound rather than throwing (a catalog closed or gone underneath).
            let count = (try? context.count(for: sourceRequest(predicate))) ?? 0
            return count == NSNotFound ? 0 : count
        }
        cullingCounts = CullingPanelView.Counts(
            selects: count(cullingCriteria.selectPredicate),
            rejects: count(cullingCriteria.rejectPredicate),
            unanalyzed: count(NSPredicate(format: "isVideo == NO AND cullVersion != %d", CullingAnalyzer.version))
        )
        cullingPanel.show(cullingCounts, progress: cullingProgress, review: state.filter.cullReview?.kind)
    }

    /// Counts again shortly after the last change (analysis scores photos one after another).
    private func scheduleCullingUpdate() {
        guard !cullingUpdateScheduled else { return }
        cullingUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            cullingUpdateScheduled = false
            updateCulling()
        }
    }

    func setCullingCriteria(_ criteria: CullingCriteria) {
        guard criteria != cullingCriteria else { return }
        cullingCriteria = criteria
        CullingCriteria.saved = criteria
        cullingPanel.criteria = criteria
        if state.filter.cullReview != nil { state.filter.cullReview?.criteria = criteria }
        updateCulling()
        updateCullingInfo()
    }

    /// The Info panel: the target photo's verdict and scores.
    private func updateCullingInfo() {
        let photo = state.selectedPhotoIDs.first.flatMap { try? store.viewContext.existingObject(with: $0) as? Photo }
        cullingInfoPanel.show(CullingInfo(photo: photo, criteria: cullingCriteria, status: photo.flatMap(store.sourceStatus)))
    }

    /// Shows only the source's Selects or Rejects in the grid, or (nil) all its photos.
    func reviewCulling(_ kind: CullingReview.Kind?) {
        state.filter.cullReview = kind.map { CullingReview(kind: $0, criteria: cullingCriteria) }
        cullingPanel.show(cullingCounts, progress: cullingProgress, review: kind)
    }

    /// Analyze: scores the source's photos that haven't been; Re-analyze (`again`) scores them all again.
    func analyzeSource(again: Bool) {
        let request = sourceRequest(NSPredicate(format: "isVideo == NO"))
        if !again { request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            request.predicate!, NSPredicate(format: "cullVersion != %d", CullingAnalyzer.version),
        ]) }
        let photos = (try? store.viewContext.fetch(request)) ?? []
        guard !photos.isEmpty else { NSSound.beep(); return }
        store.cullingAnalysis.analyze(photos, again: again)
    }

    /// Apply: flags the source's Selects as Picks and its Rejects as Rejected, as one undoable step. Photos already
    /// flagged either way keep their flag.
    func applyCullingFlags() {
        let unflagged = NSPredicate(format: "flag == %d", PhotoFlag.unflagged.rawValue)
        let context = store.viewContext
        let selects = Set(((try? context.fetch(sourceRequest(unflagged, cullingCriteria.selectPredicate))) ?? []).map(\.objectID))
        let rejects = ((try? context.fetch(sourceRequest(unflagged, cullingCriteria.rejectPredicate))) ?? []).map(\.objectID)
        guard !selects.isEmpty || !rejects.isEmpty else { NSSound.beep(); return }
        editing.edit(Array(selects) + rejects, actionName: String(localized: "Apply Assisted Culling")) { photo in
            photo.photoFlag = selects.contains(photo.objectID) ? .picked : .rejected
        }
    }

    // MARK: - Auto Stack

    private var autoStackMeasuring: Task<Void, Never>?

    /// What Auto Stack works on: the selected photos when there are two or more, otherwise the source's; those not
    /// in a stack, in capture-time order. The bool is whether they're the selection.
    func autoStackPhotos() -> (photos: [Photo], isSelection: Bool) {
        let isSelection = state.selectedPhotoIDs.count >= 2
        let photos = isSelection ? editing.photos(state.selectedPhotoIDs) : (try? store.viewContext.fetch(sourceRequest())) ?? []
        return (photos.filter { $0.stack == nil }.sorted(by: Self.isTakenBefore), isSelection)
    }

    /// Capture-time order, then by file name.
    private static func isTakenBefore(_ a: Photo, _ b: Photo) -> Bool {
        if a.captureDate != b.captureDate { return a.captureDate < b.captureDate }
        return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
    }

    /// Auto Stack…: the sheet, then the stacks it makes as one undoable step.
    func showAutoStack() {
        let (photos, isSelection) = autoStackPhotos()
        guard photos.count >= 2 else {
            let alert = NSAlert()
            alert.messageText = String(localized: "There are no photos to stack.")
            alert.informativeText = String(localized: "Auto Stack needs two or more photos that aren't in a stack already.")
            if let window = view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
            return
        }
        let model = AutoStackModel(photoIDs: photos.map(\.objectID), dates: photos.map(\.captureDate), isSelection: isSelection)
        let urls = photos.map { store.thumbnails.url(for: $0.id) }
        let sheet = NSHostingController(rootView: AutoStackView(model: model))
        model.onNeedsDistances = { [weak self, weak model] in
            guard let self, self.autoStackMeasuring == nil else { return }
            self.autoStackMeasuring = Task { [weak model] in
                let distances = await AutoStacking.distances(urls) { done in model?.measured = done }
                if !Task.isCancelled { model?.distances = distances }
            }
        }
        model.onCancel = { [weak self, weak sheet] in
            self?.autoStackMeasuring?.cancel()
            self?.autoStackMeasuring = nil
            sheet?.dismiss(nil)
        }
        model.onStack = { [weak self, weak sheet] model in
            guard let self, let groups = model.groups else { return }
            autoStackMeasuring = nil
            sheet?.dismiss(nil)
            editing.autoStack(groups.map { $0.map { model.photoIDs[$0] } }, criteria: cullingCriteria)
        }
        if model.method == .similarity { model.onNeedsDistances?() }
        // From a publish service's menu the inspector may be hidden, so the window's content shows it.
        (view.window == nil ? NSApp.keyWindow?.contentViewController ?? self : self).presentAsSheet(sheet)
    }

    // MARK: - Presets

    /// Saved metadata presets: name → field values. App-wide, like Lightroom's.
    /// The metadata presets, shared with the import window (see `MetadataPreset`).
    static var presets: [MetadataPreset] {
        get { MetadataPreset.all() }
        set { MetadataPreset.save(newValue) }
    }

    private func buildPresetMenu() {
        presetPopUp.removeAllItems()
        presetPopUp.addItem(withTitle: String(localized: "None"))
        let presets = Self.presets
        for preset in presets {
            presetPopUp.addItem(withTitle: preset.name)
            presetPopUp.lastItem?.representedObject = preset.id
        }
        presetPopUp.menu?.addItem(.separator())
        presetPopUp.addItem(withTitle: String(localized: "Save Current Settings as New Preset…"))
        presetPopUp.lastItem?.tag = 1
        if !presets.isEmpty {
            let delete = NSMenu(title: String(localized: "Delete Preset"))
            for preset in presets {
                let item = delete.addItem(withTitle: preset.name, action: #selector(deletePreset(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = preset.id
            }
            let deleteItem = NSMenuItem(title: String(localized: "Delete Preset"), action: nil, keyEquivalent: "")
            deleteItem.submenu = delete
            presetPopUp.menu?.addItem(deleteItem)
        }
        presetPopUp.selectItem(at: 0)
    }

    @objc private func presetChosen(_ sender: NSPopUpButton) {
        defer { presetPopUp.selectItem(at: 0) }
        if sender.selectedItem?.tag == 1 {
            savePreset()
        } else if let id = sender.selectedItem?.representedObject as? UUID {
            applyPreset(id: id)
        }
    }

    /// Sets the preset's checked fields on the photos edits go to.
    func applyPreset(id: UUID) {
        guard let preset = Self.presets.first(where: { $0.id == id }), !preset.fields.isEmpty else { return }
        editing.edit(editTargets, actionName: String(localized: "Apply Metadata Preset")) { photo in
            preset.apply(to: photo)
        }
        updateMetadata()
    }

    /// The target photo's editable fields that have values.
    func currentPresetValues() -> [String: String] {
        guard let photo = selectedPhotos.first else { return [:] }
        let values = MetadataValues(info: .init(photo: photo), file: fileMetadata[photo.objectID] ?? FileMetadata())
        var result: [String: String] = [:]
        for field in MetadataField.all.values where field.isEditable {
            let value = values.value(field.id)
            if !value.isEmpty { result[field.id.rawValue] = value }
        }
        return result
    }

    private func savePreset() {
        guard let window = view.window else { return }
        let values = currentPresetValues()
        guard !values.isEmpty else {
            let alert = NSAlert()
            alert.messageText = String(localized: "There’s no metadata to save.")
            alert.informativeText = String(localized: "Fill in fields such as Title, Caption or Copyright first.")
            alert.beginSheetModal(for: window)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "New Metadata Preset")
        alert.informativeText = String(localized: "Saves the \(values.count) filled-in fields of the target photo.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Preset name")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !name.isEmpty else { return }
            var preset = MetadataPreset(name: name)
            preset.fields = values
            Self.presets.append(preset)
            self?.buildPresetMenu()
        }
    }

    @objc private func deletePreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        Self.presets.removeAll { $0.id == id }
        buildPresetMenu()
    }
}
