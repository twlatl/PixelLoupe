import AppKit
import AVFAudio
import SwiftUI
import UniformTypeIdentifiers

/// Window ▸ Slideshow (⌃⌥⌘S): settings on the left, the preview and its slides on the right, and Export Slideshow
/// to make a video of them (RAW-339). Not Impromptu Slideshow, which just plays the photos on the screen.
final class SlideshowWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    static let sidebarWidth: CGFloat = 320
    private static let scalingItem = NSToolbarItem.Identifier("slideshowScaling")

    let model: SlideshowModel
    let preview = SlideshowPreviewView()
    private let thumbnails: ThumbnailStore
    private let photos = SlideshowPhotoCache()
    private let filmstrip: SlideshowFilmstripView
    private let scalingControl = NSSegmentedControl()
    /// The text of the slides lately drawn, which a redraw needn't typeset again.
    private var texts: [UUID: CIImage?] = [:]
    private var textSettings: SlideshowSettings?
    private var textFrame = CGSize.zero
    /// The graphic and the persistent text placed in the frame lately drawn.
    private struct Overlay {
        var settings: SlideshowSettings
        var frame: CGSize
        var graphic: CIImage?
        var persistentText: CIImage?
    }
    private var overlays: Overlay?
    /// What the filmstrip writes on every slide, to reload it only when that changes.
    private var stripLabels = ""
    /// Ticks while playing, in step with the display.
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval?
    /// Plays the music along with the preview.
    private var player: AVAudioPlayer?
    private(set) var exportTask: Task<Void, Never>?
    var onClose: (() -> Void)?

    /// Space plays and pauses, ← and → step, when nothing that has the keys wants them.
    private final class Window: NSWindow {
        var model: SlideshowModel?

        override func keyDown(with event: NSEvent) {
            guard let model else { return super.keyDown(with: event) }
            switch event.specialKey {
            case .leftArrow?: model.step(by: -1)
            case .rightArrow?: model.step(by: 1)
            default:
                if event.charactersIgnoringModifiers == " " { model.togglePlay() } else { super.keyDown(with: event) }
            }
        }
    }

    init(library: SlideshowLibrary, thumbnails: ThumbnailStore, defaults: UserDefaults = Defaults.store) {
        self.thumbnails = thumbnails
        model = SlideshowModel(library: library, defaults: defaults)
        filmstrip = SlideshowFilmstripView(model: model, thumbnails: thumbnails)

        let window = Window(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true
        )
        window.title = String(localized: "New Slideshow")
        window.contentMinSize = NSSize(width: 960, height: 600)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("slideshow")
        window.setAccessibilityIdentifier("slideshow")
        window.model = model
        super.init(window: window)
        window.delegate = self

        setUpScaling()
        let toolbar = NSToolbar(identifier: "SlideshowToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.contentView = makeContent()
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        // Not while unit tests run: window frames are saved in the standard defaults.
        if !AppDelegate.isRunningUnitTests, window.setFrameAutosaveName("SlideshowWindow") {
            window.setFrameUsingName("SlideshowWindow")
        }

        preview.frameProvider = { [weak self] size in self?.frame(size: size) }
        preview.elementAt = { [weak self] point in self?.element(at: point) }
        preview.onMove = { [weak self] element, center in self?.move(element, to: center) }
        photos.onLoad = { [weak self] in self?.preview.needsDisplay = true }
        model.onSettingsChange = { [weak self] in self?.settingsChanged() }
        model.onSlidesChange = { [weak self] in self?.slidesChanged() }
        model.onIndexChange = { [weak self] in self?.indexChanged() }
        model.onTimeChange = { [weak self] in
            self?.preview.needsDisplay = true
            self?.syncAudio()
        }
        model.onPlayingChange = { [weak self] in self?.playingChanged() }
        settingsChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func makeContent() -> NSView {
        func hosted(_ view: some View) -> NSView {
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            return hosting
        }
        let sidebar = hosted(SlideshowPanel(model: model))
        let transport = hosted(SlideshowTransportBar(model: model))
        let footer = hosted(SlideshowFooter(
            model: model, cancel: { [weak self] in self?.close() }, export: { [weak self] in self?.export() },
            cancelExport: { [weak self] in self?.exportTask?.cancel() }))
        func separator() -> NSBox {
            let box = NSBox()
            box.boxType = .separator
            return box
        }
        let sideDivider = separator(), stripDivider = separator(), footerDivider = separator()
        let content = NSView()
        for view in [sidebar, sideDivider, preview, transport, stripDivider, filmstrip, footerDivider, footer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            sideDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sideDivider.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sideDivider.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),
            sideDivider.widthAnchor.constraint(equalToConstant: 1),

            preview.leadingAnchor.constraint(equalTo: sideDivider.trailingAnchor),
            preview.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            preview.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            preview.bottomAnchor.constraint(equalTo: transport.topAnchor),
            transport.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            transport.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            transport.heightAnchor.constraint(equalToConstant: 44),
            transport.bottomAnchor.constraint(equalTo: stripDivider.topAnchor),
            stripDivider.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            stripDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stripDivider.bottomAnchor.constraint(equalTo: filmstrip.topAnchor),
            filmstrip.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            filmstrip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            filmstrip.heightAnchor.constraint(equalToConstant: 128),
            filmstrip.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 56),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 960),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: 600),
        ])
        return content
    }

    // MARK: Photo Scaling

    private func setUpScaling() {
        scalingControl.segmentCount = 2
        scalingControl.setLabel(String(localized: "Fit"), forSegment: 0)
        scalingControl.setLabel(String(localized: "Fill"), forSegment: 1)
        scalingControl.trackingMode = .selectOne
        scalingControl.target = self
        scalingControl.action = #selector(changeScaling(_:))
        scalingControl.setAccessibilityLabel(String(localized: "Photo Scaling"))
        scalingControl.setAccessibilityIdentifier("slideshowScaling")
    }

    @objc private func changeScaling(_ sender: NSSegmentedControl) {
        model.settings.scaling = sender.selectedSegment == 1 ? .fill : .fit
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.scalingItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.scalingItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.scalingItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = String(localized: "Photo Scaling")
        item.view = scalingControl
        return item
    }

    // MARK: Changes

    private func settingsChanged() {
        scalingControl.selectedSegment = model.settings.scaling == .fill ? 1 : 0
        preview.frameAspect = model.settings.aspect.ratio
        if player?.url != model.track?.url {
            player?.stop()
            player = model.track.flatMap { try? AVAudioPlayer(contentsOf: $0.url) }
        }
        syncAudio()
        let labels = "\(model.slideDuration) \(model.settings.transitionMode.rawValue)"
        if labels != stripLabels {
            stripLabels = labels
            filmstrip.reload()
        }
        updateSubtitle()
        preview.needsDisplay = true
    }

    private func slidesChanged() {
        texts = [:]
        filmstrip.reload()
        updateSubtitle()
        preview.needsDisplay = true
    }

    private func indexChanged() {
        filmstrip.showCurrent()
        preview.needsDisplay = true
    }

    private func updateSubtitle() {
        window?.subtitle = String(localized: "\(model.slides.count) photos") + " · " + SlideshowModel.time(model.duration)
    }

    // MARK: Drawing

    /// The preview's frame at `size` pixels, asking for the photos it and its neighbours need.
    private func frame(size: CGSize) -> CIImage {
        let settings = model.settings, slides = model.slides
        let layout = SlideshowLayout(settings: settings, frame: size)
        let overlay = overlay(layout: layout)
        guard !slides.isEmpty else {
            let background = SlideshowRenderer.background(layout)
            return overlay.image?.composited(over: background) ?? background
        }
        let zoom = settings.transitionMode == .kenBurns ? SlideshowMotion.maximumZoom : 1
        // The one on screen first, then what's coming, so it's there when playback reaches it.
        let near = [0, -1, 1, 2].map { slides[SlideshowPlaylist.index(after: model.index, by: $0, count: slides.count)] }
        photos.load(near.map { (photo: $0, edge: layout.renderEdge(aspect: $0.aspect, zoom: zoom)) })
        return SlideshowRenderer.frame(
            at: model.time, timeline: model.timeline, slides: slides, settings: settings, layout: layout,
            overlay: overlay.image,
            picture: { index in
                let id = slides[index].id
                return SlideshowRenderer.Picture(
                    image: photos.image(for: id) ?? thumbnails.cachedImage(for: id).map { CIImage(cgImage: $0) },
                    focus: photos.focus(for: id))
            },
            text: { text(for: slides[$0], layout: layout) })
    }

    /// Only what the overlay is made of, so changing something else doesn't draw it again.
    private func overlay(layout: SlideshowLayout) -> (image: CIImage?, graphic: CIImage?, persistentText: CIImage?) {
        let settings = model.settings
        if let overlays, overlays.frame == layout.frame, overlays.settings.graphic == settings.graphic,
           overlays.settings.graphicCenter == settings.graphicCenter,
           overlays.settings.persistentText == settings.persistentText,
           overlays.settings.persistentContent == settings.persistentContent {
            return (SlideshowRenderer.overlay(graphic: overlays.graphic, persistentText: overlays.persistentText),
                    overlays.graphic, overlays.persistentText)
        }
        let graphic = SlideshowRenderer.graphic(settings, frame: layout.frame)
        let persistentText = SlideshowRenderer.persistentText(settings, layout: layout)
        overlays = Overlay(settings: settings, frame: layout.frame, graphic: graphic, persistentText: persistentText)
        return (SlideshowRenderer.overlay(graphic: graphic, persistentText: persistentText), graphic, persistentText)
    }

    // MARK: Moving

    /// The element at `point` (shares of the frame): the persistent text, the graphic or the slide's text, from the top.
    private func element(at point: CGPoint)
        -> (element: SlideshowPreviewView.Element, center: CGPoint, size: CGSize)? {
        let frame = preview.framePixelSize
        guard frame.width >= 1, frame.height >= 1, !model.isExporting else { return nil }
        let layout = SlideshowLayout(settings: model.settings, frame: frame)
        let overlay = overlay(layout: layout)
        let slideText = model.currentSlide.flatMap { text(for: $0, layout: layout) }
        // A little room around small things, so they're easy to take hold of.
        let slack = 8.0
        for (element, image) in [(SlideshowPreviewView.Element.persistentText, overlay.persistentText),
                                 (.graphic, overlay.graphic), (.slideText, slideText)] {
            guard let image, image.extent.insetBy(dx: -slack, dy: -slack)
                .contains(CGPoint(x: point.x * frame.width, y: point.y * frame.height)) else { continue }
            let extent = image.extent
            return (element, CGPoint(x: extent.midX / frame.width, y: extent.midY / frame.height),
                    CGSize(width: extent.width / frame.width, height: extent.height / frame.height))
        }
        return nil
    }

    private func move(_ element: SlideshowPreviewView.Element, to center: CGPoint) {
        switch element {
        case .graphic: model.settings.graphicCenter = center
        case .slideText: model.settings.slideText.position = center
        case .persistentText: model.settings.persistentText.position = center
        }
    }

    // MARK: Playback

    private func playingChanged() {
        if model.isPlaying {
            lastTick = nil
            let link = preview.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
        syncAudio()
    }

    /// Keeps the music where playback is, at the volume it has there.
    private func syncAudio() {
        guard let player else { return }
        guard model.isPlaying, let mix = model.mix, let time = mix.trackTime(at: model.time) else {
            player.pause()
            return
        }
        player.numberOfLoops = mix.loops ? -1 : 0
        player.volume = mix.gain(at: model.time)
        // Only when it has drifted or playback jumped: setting it every tick would stutter.
        let drift = abs(player.currentTime - time)
        if !player.isPlaying || (drift > 0.25 && drift < mix.trackDuration - 0.25) { player.currentTime = time }
        if !player.isPlaying { player.play() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let last = lastTick ?? link.timestamp
        lastTick = link.timestamp
        model.advance(by: link.timestamp - last)
    }

    private func text(for slide: ContactSheetPhoto, layout: SlideshowLayout) -> CIImage? {
        if textSettings != model.settings || textFrame != layout.frame || texts.count > 64 {
            texts = [:]
            textSettings = model.settings
            textFrame = layout.frame
        }
        if let cached = texts[slide.id] { return cached }
        let text = SlideshowRenderer.text(for: slide, settings: model.settings, layout: layout)
        texts[slide.id] = .some(text)
        return text
    }

    // MARK: Export

    /// The name the video is saved as.
    nonisolated static func fileName(_ name: String, format: SlideshowSettings.Format) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (trimmed.isEmpty ? String(localized: "Untitled Slideshow") : trimmed)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(safe).\(format.fileExtension)"
    }

    /// Says which photos can't be read and asks whether to go on without them, then asks where to save.
    func export() {
        guard exportTask == nil, let window, window.attachedSheet == nil, !model.slides.isEmpty else { return }
        model.pause()
        let slides = model.slides
        Task { [weak self] in
            let missing = Set(await SlideshowExporter.unreadable(slides).map(\.id))
            guard let self, window.attachedSheet == nil else { return }
            let readable = slides.filter { !missing.contains($0.id) }
            guard !missing.isEmpty else { return chooseDestination(for: readable) }
            let names = slides.filter { missing.contains($0.id) }.map(\.fileName)
            let alert = NSAlert()
            alert.messageText = readable.isEmpty ? String(localized: "None of the photos can be read.")
                : String(localized: "\(names.count) photos can't be read.")
            alert.informativeText = String(localized: "Their originals are offline and they have no Smart Preview:")
                + "\n" + names.prefix(10).joined(separator: "\n") + (names.count > 10 ? "\n…" : "")
            if !readable.isEmpty { alert.addButton(withTitle: String(localized: "Continue Without Them")) }
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.beginSheetModal(for: window) { [weak self] response in
                guard !readable.isEmpty, response == .alertFirstButtonReturn else { return }
                self?.chooseDestination(for: readable)
            }
        }
    }

    private func chooseDestination(for slides: [ContactSheetPhoto]) {
        guard let window else { return }
        let settings = model.settings
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: settings.format.fileExtension) { panel.allowedContentTypes = [type] }
        panel.nameFieldStringValue = Self.fileName(model.name, format: settings.format)
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        // After the alert's sheet has gone, when there was one.
        DispatchQueue.main.async { [weak self] in
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                self?.write(slides, settings: settings, to: url)
            }
        }
    }

    /// Writes the video next to `url` and moves it into place once it's complete, so a cancelled or failed run
    /// leaves nothing behind (and an existing file as it was).
    func write(_ slides: [ContactSheetPhoto], settings: SlideshowSettings, to url: URL) {
        // Slides left out as unreadable still share the music's length among those that are left.
        let fitted = model.isFittedToMusic ? model.track.map {
            max(SlideshowModel.shortestFittedSlide, $0.duration / Double(slides.count))
        } : nil
        let job = SlideshowExporter.Job(slides: slides, settings: settings, slideDuration: fitted ?? model.slideDuration,
                                        track: model.track)
        model.progress = 0
        setEditingEnabled(false)
        exportTask = Task { [weak self] in
            let fileManager = FileManager.default
            var temporaryFolder: URL?
            // A long export mustn't be napped or slept through.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Exporting a slideshow")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let folder = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url,
                                                 create: true)
                temporaryFolder = folder
                let temporary = folder.appending(path: url.lastPathComponent)
                try await SlideshowExporter.write(job, to: temporary) { done in
                    if self?.model.progress != nil { self?.model.progress = done }
                }
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
                if settings.revealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } catch is CancellationError {
            } catch {
                self?.showError(error)
            }
            if let temporaryFolder { try? fileManager.removeItem(at: temporaryFolder) }
            self?.model.progress = nil
            self?.setEditingEnabled(true)
            self?.exportTask = nil
        }
    }

    private func setEditingEnabled(_ enabled: Bool) {
        scalingControl.isEnabled = enabled
        filmstrip.isEnabled = enabled
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "The slideshow couldn't be exported.")
        alert.informativeText = error.localizedDescription
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    func windowWillClose(_ notification: Notification) {
        model.pause()
        exportTask?.cancel()
        photos.cancel()
        onClose?()
    }
}
