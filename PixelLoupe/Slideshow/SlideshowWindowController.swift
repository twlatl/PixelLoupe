import AppKit
import SwiftUI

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
    /// Ticks while playing, in step with the display.
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval?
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
        photos.onLoad = { [weak self] in self?.preview.needsDisplay = true }
        model.onSettingsChange = { [weak self] in self?.settingsChanged() }
        model.onSlidesChange = { [weak self] in self?.slidesChanged() }
        model.onIndexChange = { [weak self] in self?.indexChanged() }
        model.onTimeChange = { [weak self] in self?.preview.needsDisplay = true }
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
            model: model, cancel: { [weak self] in self?.close() }, export: { [weak self] in self?.export() }))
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
        filmstrip.reload()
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
        guard !slides.isEmpty else { return SlideshowRenderer.black(size) }
        let zoom = settings.transitionMode == .kenBurns ? SlideshowMotion.maximumZoom : 1
        // The one on screen first, then what's coming, so it's there when playback reaches it.
        let near = [0, -1, 1, 2].map { slides[SlideshowPlaylist.index(after: model.index, by: $0, count: slides.count)] }
        photos.load(near.map { (photo: $0, edge: layout.renderEdge(aspect: $0.aspect, zoom: zoom)) })
        return SlideshowRenderer.frame(
            at: model.time, timeline: model.timeline, slides: slides, settings: settings, layout: layout,
            picture: { index in
                let id = slides[index].id
                return SlideshowRenderer.Picture(
                    image: photos.image(for: id) ?? thumbnails.cachedImage(for: id).map { CIImage(cgImage: $0) },
                    focus: photos.focus(for: id))
            },
            text: { text(for: slides[$0], layout: layout) })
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

    private func export() {
        NSSound.beep()
    }

    func windowWillClose(_ notification: Notification) {
        model.pause()
        photos.cancel()
        onClose?()
    }
}
