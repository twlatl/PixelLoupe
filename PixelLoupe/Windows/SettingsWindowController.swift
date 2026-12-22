import AppKit
import SwiftUI

/// The Settings window (⌘,), with one pane per category in its toolbar.
final class SettingsWindowController: NSWindowController {
    init() {
        let tabs = SettingsTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(Self.tab(String(localized: "General"), symbol: "gearshape", GeneralSettingsView()))
        tabs.addTabViewItem(Self.tab(String(localized: "Appearance"), symbol: "paintpalette", AppearanceSettingsView()))
        tabs.addTabViewItem(Self.tab(String(localized: "Import"), symbol: "square.and.arrow.down", ImportSettingsView()))
        tabs.addTabViewItem(Self.tab(String(localized: "Displays"), symbol: "display.2", DisplaysSettingsView()))
        tabs.addTabViewItem(Self.tab(String(localized: "External Editing"), symbol: "arrow.up.forward.app", pane: ScrollingSettingsPane(ExternalEditingSettingsView())))
        tabs.addTabViewItem(Self.tab(String(localized: "AI"), symbol: "sparkles", pane: ScrollingSettingsPane(AISettingsView())))

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.identifier = NSUserInterfaceItemIdentifier("settingsWindow")
        window.isReleasedWhenClosed = false
        // Open over the app when it's in full screen, rather than in a separate space.
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        super.init(window: window)
        tabs.fitWindowToSelectedPane(animated: false)
        window.center()
    }

    /// Switches to the pane titled `name` (e.g. "AI"), refitting the window to it.
    func selectPane(_ name: String) {
        guard let tabs = contentViewController as? SettingsTabViewController,
              let index = tabs.tabViewItems.firstIndex(where: { $0.label == name }) else { return }
        tabs.selectedTabViewItemIndex = index
    }

    /// A pane sized to its SwiftUI content, titled with its label (the window shows the pane's title).
    private static func tab(_ label: String, symbol: String, _ view: some View) -> NSTabViewItem {
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        return tab(label, symbol: symbol, pane: hosting)
    }

    private static func tab(_ label: String, symbol: String, pane: NSViewController) -> NSTabViewItem {
        pane.title = label
        let item = NSTabViewItem(viewController: pane)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Resizes the window to fit each pane's height as it's chosen, keeping the window's top edge in place, as
/// System Settings-style preference windows do. Every pane is the same width, so the window doesn't
/// jump sideways when switching panes.
final class SettingsTabViewController: NSTabViewController {
    /// The width of every pane, and so of the window's content.
    static let paneWidth: CGFloat = 520

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitWindowToSelectedPane(animated: view.window?.isVisible ?? false)
    }

    func fitWindowToSelectedPane(animated: Bool) {
        guard let window = view.window, tabViewItems.indices.contains(selectedTabViewItemIndex),
              let pane = tabViewItems[selectedTabViewItemIndex].viewController else { return }
        pane.view.layoutSubtreeIfNeeded()
        var height = pane.preferredContentSize.height
        if height <= 0 { height = pane.view.fittingSize.height }
        guard height > 0 else { return }
        let size = NSSize(width: Self.paneWidth, height: height)
        let content = window.contentRect(forFrameRect: window.frame)
        let toolbarHeight = content.height - view.frame.height
        var frame = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - size.height - toolbarHeight, width: size.width, height: size.height + toolbarHeight))
        frame.origin.y = window.frame.maxY - frame.height
        // A pane taller than the screen scrolls instead.
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.height = min(frame.height, visible.height)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true, animate: animated)
    }
}

/// A pane too long to show whole (External Editing): a fixed-height window onto it, with a vertical
/// scroll bar that stays visible even when the system shows scroll bars only while scrolling.
final class ScrollingSettingsPane: NSViewController {
    /// The SwiftUI content's width: the pane's width less the scroll bar's.
    static var contentWidth: CGFloat { SettingsTabViewController.paneWidth - scrollerWidth }
    private static var scrollerWidth: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) }
    /// About half the External Editing pane's full height.
    static let visibleHeight: CGFloat = 480

    private let hostingView: NSView

    init(_ content: some View) {
        hostingView = NSHostingView(rootView: content)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = false
        scrollView.setAccessibilityIdentifier("settingsPaneScrollView")
        let clip = FlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = hostingView
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: clip.topAnchor),
            hostingView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            hostingView.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        preferredContentSize = NSSize(width: SettingsTabViewController.paneWidth, height: Self.visibleHeight)
        scrollView.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = scrollView
    }

    /// Content starts at the top.
    private final class FlippedClipView: NSClipView {
        override var isFlipped: Bool { true }
    }
}

struct GeneralSettingsView: View {
    @Bindable private var settings = AppSettings.shared
    @Bindable var updates = Updates.shared

    var body: some View {
        Form {
            Toggle("Confirm when quitting PixelLoupe", isOn: $settings.confirmsQuit)
                .accessibilityIdentifier("confirmQuitToggle")
            Toggle("Check for updates automatically", isOn: $updates.automaticallyChecks)
                .accessibilityIdentifier("automaticUpdateChecksToggle")
                .disabled(!updates.isAvailable)
                .padding(.top, 8)
            Toggle("Download and install updates automatically", isOn: $updates.automaticallyDownloads)
                .accessibilityIdentifier("automaticUpdateDownloadsToggle")
                .disabled(!updates.isAvailable || !updates.automaticallyChecks)
            Text(updates.isAvailable
                 ? String(localized: "PixelLoupe ▸ Check for Updates… checks now. Each update shows what's changed before it's installed.")
                 : String(localized: "This build doesn't update itself (a development build). Release builds check for updates."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: SettingsTabViewController.paneWidth)
        .onAppear { updates.refresh() }
    }
}

struct ImportSettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Toggle("Treat JPEG files next to RAW files as separate photos", isOn: $settings.treatJPEGsAsSeparate)
                .accessibilityIdentifier("separateJPEGsToggle")
            Text("When this is off, a JPEG with the same name as a RAW file is that photo's sidecar: it isn't a photo of its own, and removing the photo removes both files.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Open the import window when a memory card is inserted", isOn: $settings.opensImportOnCardInsert)
                .accessibilityIdentifier("importOnCardToggle")
                .padding(.top, 8)
            Text("A card is a disk with a DCIM folder, where cameras keep their photos. The import window opens for the catalog that's open, with the card chosen.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Allow adding files from SD cards in addition to copying", isOn: $settings.allowsAddFromCards)
                .accessibilityIdentifier("addFromCardsToggle")
                .padding(.top, 8)
            Text("SD cards are slower than normal SSDs, and referencing files from them will negatively impact PixelLoupe's performance. Photos added from a card are offline while it's ejected, like those on any external drive.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: SettingsTabViewController.paneWidth)
    }
}

struct AppearanceSettingsView: View {
    @Bindable private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    /// The theme's matte: reads the Appearance setting (not only the color scheme, which is light in
    /// Gray) so the slider moves when it changes.
    private var themeMatte: Double {
        if colorScheme == .dark { return AppSettings.darkMatte }
        return settings.appearance == .gray ? AppSettings.grayMatte : AppSettings.lightMatte
    }

    /// Slider position for the matte; follows the theme's default until the user moves it.
    private var matte: Binding<Double> {
        Binding(
            get: { settings.matte ?? themeMatte },
            set: { settings.matte = $0 }
        )
    }

    var body: some View {
        Form {
            Picker("Appearance:", selection: $settings.appearance) {
                ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("appearancePicker")

            LabeledContent("Accent Color:") {
                VStack(alignment: .leading, spacing: 6) {
                    AccentColorSwatches(selection: $settings.accentColor)
                        .disabled(settings.isMonochrome)
                    Text(settings.isMonochrome
                         ? String(localized: "Monochrome Mode is on, so gray is used instead.")
                         : String(localized: "\(settings.accentColor.title). Checkboxes and focus rings change the next time PixelLoupe opens."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("accentColorCaption")
                }
            }
            .padding(.bottom, 8)

            LabeledContent("Matte Color:") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        swatch(.white)
                        MonochromeSliderView(value: matte, range: 0...1, label: String(localized: "Matte color"), identifier: "matteSlider")
                        swatch(.black)
                    }
                    Button("Use Theme Default") { settings.matte = nil }
                        .disabled(settings.matte == nil)
                        .accessibilityIdentifier("matteDefaultButton")
                }
            }

            LabeledContent("Monochrome Mode:") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Use gray instead of the accent color", isOn: $settings.isMonochrome)
                        .accessibilityIdentifier("monochromeToggle")
                    Text("Buttons and icons turn dark gray in Dark Mode and black in Light Mode and Gray. Checkboxes and focus rings change the next time PixelLoupe opens.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Accent.isReplaced ? Accent.tint : nil)
        .padding(20)
        .frame(width: SettingsTabViewController.paneWidth)
    }

    private func swatch(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .overlay(Circle().strokeBorder(.separator))
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }
}

/// Settings ▸ Appearance ▸ Accent Color's row of swatches, as System Settings shows its accent colors:
/// System (macOS's accent, drawn as a color wheel) and then PixelLoupe's own. The chosen one has a white
/// dot. SwiftUI has no native color-choice row, so it's buttons, read by VoiceOver as a list of
/// selectable colors.
struct AccentColorSwatches: View {
    @Binding var selection: AppSettings.AccentColor
    @Environment(\.isEnabled) private var isEnabled

    /// Two rows of six: System and the warm colors, then the cool colors and gray.
    private static let rows: [[AppSettings.AccentColor]] = {
        let all = AppSettings.AccentColor.allCases
        return [Array(all.prefix(6)), Array(all.dropFirst(6))]
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 10) {
                    ForEach(row) { swatch($0) }
                }
            }
        }
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Accent Color")
        .accessibilityIdentifier("accentColorSwatches")
    }

    private func swatch(_ accent: AppSettings.AccentColor) -> some View {
        let isSelected = accent == selection
        return Button { selection = accent } label: {
            Circle()
                .fill(fill(for: accent))
                .overlay(Circle().strokeBorder(.black.opacity(0.15)))
                .overlay {
                    if isSelected && isEnabled {
                        Circle().fill(.white).frame(width: 8, height: 8).shadow(radius: 0.5)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(accent.title)
        .accessibilityLabel(accent.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("accentColor-\(accent.rawValue)")
    }

    private func fill(for accent: AppSettings.AccentColor) -> AnyShapeStyle {
        if let color = Accent.palette[accent] { return AnyShapeStyle(Color(nsColor: color)) }
        // System: every accent around a wheel, as System Settings' multicolor swatch.
        let wheel = AppSettings.AccentColor.allCases.compactMap { Accent.palette[$0] }.filter { $0 != Accent.palette[.gray] }
        return AnyShapeStyle(AngularGradient(colors: (wheel + wheel.prefix(1)).map { Color(nsColor: $0) }, center: .center))
    }
}

/// Settings ▸ AI: connect an AI provider so the Develop and Library AI panels appear (RAW-340).
///
/// Each provider takes an API key from its developer console; the key is stored in the
/// Keychain and never leaves the machine except to that provider. There is no browser sign-in:
/// the consumer sites (claude.ai, chatgpt.com, grok.com) don't issue tokens an app can call
/// an API with, so the key is the honest way to connect.
struct AISettingsView: View {
    @State private var connections = AIConnections.shared
    @State private var keys: [AIProvider: String] = [:]
    @State private var errorMessage: String?

    var body: some View {
        Form {
            ForEach(AIProvider.allCases) { provider in
                Section {
                    if connections.isConnected(provider) {
                        HStack {
                            Text(provider.displayName)
                            Spacer()
                            if connections.selectedProvider == provider || connections.activeProvider == provider {
                                Text("Active")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Disconnect") {
                                connections.disconnect(provider)
                            }
                            .accessibilityIdentifier("aiDisconnect-\(provider.rawValue)")
                            Button("Use") {
                                connections.select(provider)
                            }
                            .disabled(connections.activeProvider == provider)
                            .accessibilityIdentifier("aiUse-\(provider.rawValue)")
                        }
                        .accessibilityIdentifier("aiProvider-\(provider.rawValue)")
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(provider.displayName)
                            SecureField("API key", text: Binding(
                                get: { keys[provider, default: ""] },
                                set: { keys[provider] = $0 }
                            ))
                            .accessibilityIdentifier("aiKeyField-\(provider.rawValue)")
                            HStack(spacing: 12) {
                                Button(provider.connectTitle) {
                                    connect(provider)
                                }
                                .accessibilityIdentifier("aiConnect-\(provider.rawValue)")
                                Button("Get a key…") {
                                    NSWorkspace.shared.open(provider.apiKeysURL)
                                }
                                .accessibilityIdentifier("aiGetKey-\(provider.rawValue)")
                            }
                        }
                        .accessibilityIdentifier("aiProvider-\(provider.rawValue)")
                    }
                } header: {
                    Text(provider.displayName)
                } footer: {
                    Text(provider.isConnectedCaption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aiError")
            }
            Text("With any provider connected, an AI panel appears in the Develop module after Lens Corrections and in the Library below the Location panel, and a sparkle in the toolbar opens it. The key stays in the Keychain and is only sent to \(AIProvider.allCases.map(\.displayName).joined(separator: ", ")).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: SettingsTabViewController.paneWidth)
    }

    private func connect(_ provider: AIProvider) {
        do {
            try connections.connect(provider, apiKey: keys[provider, default: ""])
            keys[provider] = ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension AIProvider {
    /// What the Settings ▸ AI footer says under this provider's row.
    var isConnectedCaption: String {
        switch self {
        case .claude:
            String(localized: "Anthropic's API, key from the Claude Console.")
        case .chatgpt:
            String(localized: "OpenAI's API, key from the Platform dashboard.")
        case .grok:
            String(localized: "xAI's API, key from the xAI console.")
        }
    }
}
