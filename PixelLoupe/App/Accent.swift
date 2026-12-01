import AppKit
import SwiftUI

/// The color PixelLoupe uses for selected and active controls, tool icons and selection
/// highlights: the system accent color, the color chosen in Settings ▸ Appearance ▸ Accent Color, or
/// with Monochrome Mode (which takes precedence), dark gray in Dark Mode and black in Light Mode.
///
/// Code that tints or draws with the accent uses ``color`` (``tint`` in SwiftUI). Native controls that
/// would otherwise draw in the system accent (segmented controls, default buttons) are recolored by
/// ``apply(in:)``, which runs for every window when it becomes key, when the setting changes, and
/// when a view builds its controls after its window is already showing. Checkboxes, switches and
/// focus rings have no tint of their own; for those, the app's system accent is set to the closest
/// of macOS's own (Graphite for Monochrome Mode), which macOS reads when the app launches. Sliders
/// are gray whatever the setting (`MonochromeSlider`).
@MainActor
enum Accent {
    /// The accent to tint or draw with now. Not a dynamic color for the setting itself: read it again
    /// after ``AppSettings/didChangeNotification``.
    static var color: NSColor { color(monochrome: AppSettings.shared.isMonochrome) }

    static func color(monochrome isOn: Bool, accent: AppSettings.AccentColor = AppSettings.shared.accentColor) -> NSColor {
        replacement(monochrome: isOn, accent: accent) ?? .controlAccentColor
    }

    /// The color drawn instead of the system accent, or `nil` when the system accent is used: views
    /// that let AppKit draw the accent (source-list selections, toolbar toggles) draw it themselves
    /// when there is one.
    static func replacement(
        monochrome isOn: Bool = AppSettings.shared.isMonochrome,
        accent: AppSettings.AccentColor = AppSettings.shared.accentColor
    ) -> NSColor? {
        isOn ? monochrome : palette[accent]
    }

    /// Whether PixelLoupe draws its own accent rather than the system's.
    static var isReplaced: Bool { replacement() != nil }

    /// The accent for SwiftUI views' `.tint`.
    static var tint: Color { replacement().map { Color(nsColor: $0) } ?? .accentColor }

    /// Dark gray in Dark Mode, black in Light Mode.
    static let monochrome = NSColor(name: "PixelLoupeMonochromeAccent") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.33, alpha: 1) : .black
    }

    /// The Accent Color setting's colors: macOS's system colors for Light and Dark Mode (Orange a little
    /// darker), as their own named colors so they're told apart from the same system colors used for
    /// meaning (a rejected flag's red). Gray is a medium gray.
    static let palette: [AppSettings.AccentColor: NSColor] = [
        .red: named("Red", light: (255, 59, 48), dark: (255, 69, 58)),
        // A little darker than the system orange, so it reads apart from Yellow.
        .orange: named("Orange", light: (235, 125, 0), dark: (245, 135, 10)),
        .yellow: named("Yellow", light: (255, 204, 0), dark: (255, 214, 10)),
        .green: named("Green", light: (40, 205, 65), dark: (50, 215, 75)),
        .mint: named("Mint", light: (0, 199, 190), dark: (102, 212, 207)),
        .teal: named("Teal", light: (89, 173, 196), dark: (106, 196, 220)),
        .blue: named("Blue", light: (0, 122, 255), dark: (10, 132, 255)),
        .indigo: named("Indigo", light: (88, 86, 214), dark: (94, 92, 230)),
        .purple: named("Purple", light: (175, 82, 222), dark: (191, 90, 242)),
        .pink: named("Pink", light: (255, 45, 85), dark: (255, 55, 95)),
        .gray: named("Gray", light: (142, 142, 147), dark: (152, 152, 157)),
    ]

    private static func named(_ name: String, light: (Int, Int, Int), dark: (Int, Int, Int)) -> NSColor {
        func srgb(_ c: (Int, Int, Int)) -> NSColor {
            NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
        }
        let light = srgb(light), dark = srgb(dark)
        return NSColor(name: "PixelLoupeAccent\(name)") { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    /// Whether `color` is one of the accents (so it should follow the setting).
    static func isAccent(_ color: NSColor?) -> Bool {
        guard let color else { return false }
        return color == .controlAccentColor || color == monochrome || palette.values.contains(color)
    }

    /// Recolors the native controls in `view` and below for the current setting. With `redraw`, also
    /// redraws every view, for custom views that draw with ``color`` (only when the setting changes:
    /// windows become key often, and the grid has many cells).
    static func apply(
        in view: NSView,
        monochrome mono: Bool = AppSettings.shared.isMonochrome,
        accent: AppSettings.AccentColor = AppSettings.shared.accentColor,
        redraw: Bool = false
    ) {
        let fill = replacement(monochrome: mono, accent: accent)
        switch view {
        case let segmented as NSSegmentedControl:
            if segmented.selectedSegmentBezelColor != fill { segmented.selectedSegmentBezelColor = fill }
        case let button as ProminentButton:
            button.applyAccent(monochrome: mono, accent: accent)
        case let button as NSButton:
            if isAccent(button.contentTintColor) { button.contentTintColor = color(monochrome: mono, accent: accent) }
            if button.keyEquivalent == "\r", button.isBordered, button.bezelColor != fill { button.bezelColor = fill }
        default:
            break
        }
        if redraw { view.needsDisplay = true }
        for subview in view.subviews { apply(in: subview, monochrome: mono, accent: accent, redraw: redraw) }
    }

    /// Applies the current setting to every window (after it changes).
    static func applyToAllWindows() {
        for window in NSApp.windows {
            if let content = window.contentView { apply(in: content, redraw: true) }
            // The toolbar's own views (the right-sidebar and loupe toggles, the mode picker) live outside
            // the content view.
            for item in window.toolbar?.items ?? [] { if let view = item.view { apply(in: view, redraw: true) } }
        }
    }

    /// Recolors each window's controls as it becomes key, so sheets and dialogs built after the
    /// setting changed match. Call once at launch.
    static func startFollowingWindows() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { notification in
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated {
                if let content = window?.contentView { apply(in: content) }
            }
        }
    }
}

/// A filled default button (the import window's Import): the accent color with white text (black on
/// Yellow, which white can't be read on), or in Monochrome Mode the opposite of the window, white with
/// black text in Dark Mode and black with white text in Light Mode, so it stands out as the mockups
/// show. ``Accent/apply(in:monochrome:accent:redraw:)`` keeps it in step with the setting.
final class ProminentButton: NSButton {
    /// The button's text (use this rather than `title`, so the text keeps its color).
    var label = "" {
        didSet { updateTitle() }
    }

    private var isMonochrome = AppSettings.shared.isMonochrome
    private var accent = AppSettings.shared.accentColor

    private static let monochromeFill = NSColor(name: "PixelLoupeProminentFill") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.93, alpha: 1) : .black
    }

    private static let monochromeText = NSColor(name: "PixelLoupeProminentText") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
    }

    convenience init(label: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        bezelStyle = .push
        controlSize = .large
        keyEquivalent = "\r"
        self.target = target
        self.action = action
        self.label = label
        applyAccent(monochrome: isMonochrome, accent: accent)
    }

    func applyAccent(monochrome: Bool, accent: AppSettings.AccentColor = AppSettings.shared.accentColor) {
        isMonochrome = monochrome
        self.accent = accent
        let fill = monochrome ? Self.monochromeFill : Accent.color(monochrome: false, accent: accent)
        if bezelColor != fill { bezelColor = fill }
        updateTitle()
    }

    /// The title's color on the current fill.
    var textColor: NSColor {
        if isMonochrome { return Self.monochromeText }
        return accent == .yellow ? .black : .white
    }

    private func updateTitle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize(for: controlSize), weight: .medium),
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ])
    }
}
