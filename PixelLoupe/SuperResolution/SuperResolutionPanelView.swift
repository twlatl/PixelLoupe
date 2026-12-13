import AppKit

/// What the Develop panel's Super Resolution section says about the photo shown (RAW-317).
struct SuperResolutionPanelStatus: Equatable {
    /// The photo's file name.
    var name: String
    /// The photo's full size.
    var width: Int
    var height: Int
    /// Why it can't be enhanced at any size, or nil.
    var problem: SuperResolution.Problem?
    /// The photo is a Super Resolution result itself.
    var isResult = false
    var hasOriginal = false
    var isComparing = false
    var model: DownloadedModel.State = .ready
    /// How far a running Enhance is, or nil when none is.
    var progress: Double?
    /// Another background job, such as a merge, has to finish first.
    var isBusy = false
}

/// The content of the Super Resolution section, under Denoise: the size, Enhance, and a note; for a result, the
/// comparison with its original.
final class SuperResolutionPanelView: NSStackView {
    let sizes = NSSegmentedControl(labels: SuperResolution.Size.allCases.map { "\($0.rawValue)×" }, trackingMode: .selectOne,
                                   target: nil, action: nil)
    let enhanceButton = NSButton(title: String(localized: "Enhance"), target: nil,
                                 action: #selector(PixelLoupeActions.enhanceFromPanel(_:)))
    let compareButton = NSButton(checkboxWithTitle: String(localized: "Compare with Original"), target: nil,
                                 action: #selector(PixelLoupeActions.compareWithOriginal(_:)))
    let note = NSTextField(wrappingLabelWithString: "")
    /// In the section's header, so it shows with the section closed too.
    let progressBar = NSProgressIndicator()

    var status: SuperResolutionPanelStatus? {
        didSet { if status != oldValue { refresh() } }
    }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        sizes.target = self
        sizes.action = #selector(chooseSize(_:))
        sizes.setAccessibilityLabel(String(localized: "Size"))
        sizes.setAccessibilityIdentifier("superResolutionSize")
        enhanceButton.setAccessibilityIdentifier("superResolutionEnhance")
        compareButton.setAccessibilityIdentifier("superResolutionCompare")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.setAccessibilityIdentifier("superResolutionNote")
        for view in [sizes, enhanceButton, compareButton, note] as [NSView] { addArrangedSubview(view) }
        note.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        progressBar.style = .bar
        progressBar.controlSize = .small
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.setAccessibilityLabel(String(localized: "Super Resolution progress"))
        progressBar.widthAnchor.constraint(equalToConstant: 80).isActive = true
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The size the segmented control shows chosen.
    private var size: SuperResolution.Size {
        SuperResolution.Size.allCases[max(sizes.selectedSegment, 0)]
    }

    @objc private func chooseSize(_ sender: Any?) {
        Defaults.store.set(size.rawValue, forKey: SuperResolution.Size.defaultsKey)
        refresh()
    }

    func refresh() {
        let status = status
        progressBar.isHidden = status?.progress == nil
        progressBar.doubleValue = status?.progress ?? 0
        let isResult = status?.isResult == true
        sizes.isHidden = isResult
        enhanceButton.isHidden = isResult
        compareButton.isHidden = !(isResult && status?.hasOriginal == true)
        compareButton.state = status?.isComparing == true ? .on : .off
        guard let status else {
            sizes.isEnabled = false
            enhanceButton.isEnabled = false
            note.isHidden = true
            return
        }
        var chosen = SuperResolution.Size.last
        if !chosen.fits(width: status.width, height: status.height) { chosen = .double }
        for (index, size) in SuperResolution.Size.allCases.enumerated() {
            sizes.setLabel(size.title(width: status.width, height: status.height), forSegment: index)
            sizes.setEnabled(size.fits(width: status.width, height: status.height), forSegment: index)
            if size == chosen { sizes.selectedSegment = index }
        }
        let problem = status.problem ?? (chosen.fits(width: status.width, height: status.height)
            ? nil : .tooLarge(status.name))
        sizes.isEnabled = problem == nil && status.progress == nil
        enhanceButton.isEnabled = problem == nil && status.progress == nil && !status.isBusy && status.model != .unavailable
        let text: String? = if isResult {
            String(localized: "This photo was made with Super Resolution.")
        } else if let problem {
            problem.localizedDescription
        } else {
            switch status.model {
            case .unavailable: String(localized: "The Super Resolution model isn’t available yet.")
            case .downloading(let progress): String(localized: "Downloading the model… \(Int(progress * 100))%")
            case .failed(let message): String(localized: "The model couldn’t be downloaded: \(message)")
            case .notDownloaded: String(localized: "The Super Resolution model is downloaded first.")
            case .ready: String(localized: "Makes a new, larger photo stacked with this one.")
            }
        }
        note.stringValue = text ?? ""
        note.isHidden = text == nil
    }
}
