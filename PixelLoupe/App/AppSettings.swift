import AppKit
import Observation

/// User preferences shown in Settings. Changes are saved immediately and broadcast with
/// `didChangeNotification` so AppKit views can refresh.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    static let didChangeNotification = Notification.Name("AppSettingsDidChange")

    /// Gray is Aperture's look, between Light and Dark: Light Mode's controls and text on mid-gray
    /// chrome (see ``GrayChrome``), with a black matte.
    nonisolated enum Appearance: String, CaseIterable, Identifiable {
        case system, light, gray, dark

        var id: Self { self }

        var title: String {
            switch self {
            case .system: String(localized: "System")
            case .light: String(localized: "Light")
            case .gray: String(localized: "Gray")
            case .dark: String(localized: "Dark")
            }
        }
    }

    /// Settings ▸ Appearance ▸ Accent Color: System (macOS's accent) or one of PixelLoupe's own, in
    /// hue order like System Settings' row, ending with a medium gray. See ``Accent``.
    nonisolated enum AccentColor: String, CaseIterable, Identifiable {
        case system, red, orange, yellow, green, mint, teal, blue, indigo, purple, pink, gray

        var id: Self { self }

        var title: String {
            switch self {
            case .system: String(localized: "System")
            case .red: String(localized: "Red")
            case .orange: String(localized: "Orange")
            case .yellow: String(localized: "Yellow")
            case .green: String(localized: "Green")
            case .mint: String(localized: "Mint")
            case .teal: String(localized: "Teal")
            case .blue: String(localized: "Blue")
            case .indigo: String(localized: "Indigo")
            case .purple: String(localized: "Purple")
            case .pink: String(localized: "Pink")
            case .gray: String(localized: "Gray")
            }
        }

        /// The closest of macOS's own accents, as stored in `AppleAccentColor` (-1 Graphite, 0 Red,
        /// 1 Orange, 2 Yellow, 3 Green, 4 Blue, 5 Purple, 6 Pink), for the checkboxes, switches and focus
        /// rings that only take the system accent. `nil` for System.
        var systemAccent: Int? {
            switch self {
            case .system: nil
            case .gray: -1
            case .red: 0
            case .orange: 1
            case .yellow: 2
            case .green, .mint: 3
            case .teal, .blue: 4
            case .indigo, .purple: 5
            case .pink: 6
            }
        }
    }

    nonisolated private static let appearanceKey = "Appearance"
    private static let accentKey = "AccentColor"
    nonisolated private static let matteKey = "MatteColor"
    nonisolated private static let separateJPEGsKey = "TreatJPEGsAsSeparate"
    private static let monochromeKey = "MonochromeMode"
    private static let confirmQuitKey = "ConfirmQuit"
    private static let importOnCardKey = "OpenImportOnCardInsert"
    private static let addFromCardsKey = "AllowAddFromCards"
    nonisolated private static let hdrByDefaultKey = "EditHDRPhotosInHDR"
    /// The system's per-app accent override; -1 is Graphite. macOS reads it when the app launches.
    private static let systemAccentKey = "AppleAccentColor"

    var appearance: Appearance {
        didSet {
            Defaults.store.set(appearance.rawValue, forKey: Self.appearanceKey)
            applyAppearance()
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// The theme's matte when `matte` is `nil`: 10% in Light Mode, 85% in Dark Mode, black in Gray.
    nonisolated static let lightMatte = 0.10
    nonisolated static let darkMatte = 0.85
    nonisolated static let grayMatte = 1.0

    nonisolated static func themeMatte(for appearance: NSAppearance) -> Double {
        switch theme(for: appearance) {
        case .gray: grayMatte
        case .dark: darkMatte
        default: lightMatte
        }
    }

    /// The theme the app shows in `appearance`: Light, Gray or Dark (never System). Gray whatever
    /// `appearance` is: views on Gray's black matte are dark (see ``GridColors/contentAppearance()``).
    nonisolated static func theme(for appearance: NSAppearance) -> Appearance {
        if storedAppearance() == .gray { return .gray }
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    /// Matte behind photos: 0 is white, 1 is black. `nil` follows the theme.
    var matte: Double? {
        didSet {
            if let matte {
                Defaults.store.set(matte.clamped(to: 0...1), forKey: Self.matteKey)
            } else {
                Defaults.store.removeObject(forKey: Self.matteKey)
            }
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// Settings ▸ Appearance ▸ Accent Color: the color of selected and active controls, icons and
    /// selection highlights. System (macOS's accent) by default. Monochrome Mode takes precedence.
    var accentColor: AccentColor {
        didSet {
            guard accentColor != oldValue else { return }
            if accentColor == .system {
                Defaults.store.removeObject(forKey: Self.accentKey)
            } else {
                Defaults.store.set(accentColor.rawValue, forKey: Self.accentKey)
            }
            accentDidChange()
        }
    }

    /// Settings ▸ Appearance ▸ Monochrome Mode: sliders, buttons and icons use dark gray (Dark Mode)
    /// or black (Light Mode) instead of the accent color. Off by default. See ``Accent``.
    var isMonochrome: Bool {
        didSet {
            guard isMonochrome != oldValue else { return }
            Defaults.store.set(isMonochrome, forKey: Self.monochromeKey)
            accentDidChange()
        }
    }

    private func accentDidChange() {
        Self.setSystemAccent(Self.systemAccent(monochrome: isMonochrome, accent: accentColor))
        Accent.applyToAllWindows()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The app's system accent for the settings: Graphite in Monochrome Mode, otherwise the closest to
    /// the Accent Color, or `nil` (macOS's own) for System.
    static func systemAccent(monochrome: Bool, accent: AccentColor) -> Int? {
        monochrome ? -1 : accent.systemAccent
    }

    /// Checkboxes, switches and focus rings follow the app's system accent, which can only be set
    /// before launch. Only in the app's real preferences, never while tests run (they use a throwaway
    /// domain).
    private static func setSystemAccent(_ value: Int?) {
        guard Defaults.store === UserDefaults.standard else { return }
        if let value {
            UserDefaults.standard.set(value, forKey: systemAccentKey)
        } else {
            UserDefaults.standard.removeObject(forKey: systemAccentKey)
        }
    }

    /// Settings ▸ Import ▸ Treat JPEG files next to raw files as separate photos. Off by default, as in
    /// Lightroom: the JPEG is the raw photo's sidecar. Readable from any thread.
    nonisolated static var treatsJPEGsAsSeparate: Bool {
        get { Defaults.store.bool(forKey: separateJPEGsKey) }
        set { Defaults.store.set(newValue, forKey: separateJPEGsKey) }
    }

    /// The setting for Settings ▸ Import's toggle. Stored (not read through to the defaults) so SwiftUI
    /// sees it change; the toggle couldn't be turned off when it wasn't.
    var treatJPEGsAsSeparate: Bool {
        didSet {
            guard treatJPEGsAsSeparate != oldValue else { return }
            Self.treatsJPEGsAsSeparate = treatJPEGsAsSeparate
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// Settings ▸ General ▸ Confirm when quitting PixelLoupe. On by default.
    var confirmsQuit: Bool {
        didSet { Defaults.store.set(confirmsQuit, forKey: Self.confirmQuitKey) }
    }

    /// Settings ▸ Import ▸ Open the import window when a memory card is inserted. Off by default.
    var opensImportOnCardInsert: Bool {
        didSet { Defaults.store.set(opensImportOnCardInsert, forKey: Self.importOnCardKey) }
    }

    /// Settings ▸ Import ▸ Allow adding files from SD cards in addition to copying. Off by default: a card is
    /// slower than an internal disk, and photos added from it go offline when it's ejected.
    var allowsAddFromCards: Bool {
        didSet {
            guard allowsAddFromCards != oldValue else { return }
            Defaults.store.set(allowsAddFromCards, forKey: Self.addFromCardsKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// Settings ▸ General ▸ Enable HDR editing by default for HDR photos, as Lightroom has it: HDR photos added from now
    /// on start with HDR on (RAW-350). Off by default. Readable from any thread.
    nonisolated static var startsHDRPhotosInHDR: Bool { Defaults.store.bool(forKey: hdrByDefaultKey) }

    /// The setting for Settings ▸ General's toggle, stored so SwiftUI sees it change.
    var editsHDRPhotosInHDR: Bool {
        didSet { Defaults.store.set(editsHDRPhotosInHDR, forKey: Self.hdrByDefaultKey) }
    }

    private init() {
        editsHDRPhotosInHDR = Self.startsHDRPhotosInHDR
        confirmsQuit = Defaults.store.object(forKey: Self.confirmQuitKey) as? Bool ?? true
        treatJPEGsAsSeparate = Self.treatsJPEGsAsSeparate
        opensImportOnCardInsert = Defaults.store.bool(forKey: Self.importOnCardKey)
        allowsAddFromCards = Defaults.store.bool(forKey: Self.addFromCardsKey)
        appearance = Self.storedAppearance()
        matte = Self.storedMatte()
        isMonochrome = Defaults.store.bool(forKey: Self.monochromeKey)
        accentColor = Defaults.store.string(forKey: Self.accentKey).flatMap(AccentColor.init) ?? .system
    }

    /// Readable from any thread, for dynamic colors resolved during drawing.
    nonisolated static func storedMatte() -> Double? {
        Defaults.store.object(forKey: matteKey) as? Double
    }

    /// The Appearance setting, readable from any thread.
    nonisolated static func storedAppearance() -> Appearance {
        Defaults.store.string(forKey: appearanceKey).flatMap(Appearance.init) ?? .system
    }

    /// The theme the app last showed, to tell a switch between themes from other appearance changes.
    private var theme: Appearance?
    private var appearanceObservation: NSKeyValueObservation?

    /// Puts Matte Color back to the theme's each time the app switches between Light, Gray and Dark,
    /// whether from the Appearance setting or from macOS.
    func startFollowingAppearance() {
        theme = Self.theme(for: NSApp.effectiveAppearance)
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] app, _ in
            MainActor.assumeIsolated { self?.effectiveAppearanceDidChange(app.effectiveAppearance) }
        }
    }

    func effectiveAppearanceDidChange(_ appearance: NSAppearance) {
        let new = Self.theme(for: appearance)
        defer { theme = new }
        guard let theme, theme != new, matte != nil else { return }
        matte = nil
    }

    func applyAppearance() {
        NSApp.appearance = switch appearance {
        case .system: nil
        case .light, .gray: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        // Light and Gray look the same to macOS, so switching between them changes no appearance.
        effectiveAppearanceDidChange(NSApp.effectiveAppearance)
        GrayChrome.applyToAllWindows()
    }
}

/// Colors for the matte behind photos (grid, enlarged view and Develop preview).
nonisolated enum GridColors {
    /// Matte brightness (0 black … 1 white) for `appearance`, honoring the user's Matte Color setting.
    static func matteWhite(for appearance: NSAppearance) -> CGFloat {
        1 - (AppSettings.storedMatte() ?? AppSettings.themeMatte(for: appearance))
    }

    /// Cells sit slightly lighter on dark mattes and slightly darker on light ones.
    private static func offset(_ white: CGFloat, dark: CGFloat, light: CGFloat) -> CGFloat {
        white < 0.5 ? white + dark : white - light
    }

    // Concrete colors, resolved when drawn. Dynamic NSColors cache their value per appearance, so
    // they wouldn't pick up Matte Color changes.
    static func background(for appearance: NSAppearance) -> NSColor {
        NSColor(white: matteWhite(for: appearance), alpha: 1)
    }

    static func cell(for appearance: NSAppearance) -> NSColor {
        NSColor(white: offset(matteWhite(for: appearance), dark: 0.09, light: 0.08), alpha: 1)
    }

    static func selectedCell(for appearance: NSAppearance) -> NSColor {
        NSColor(white: offset(matteWhite(for: appearance), dark: 0.19, light: 0.18), alpha: 1)
    }

    /// Appearance for content drawn on the matte, so labels stay readable on a custom matte or Gray's
    /// black one. `nil` when the matte follows the Light or Dark theme.
    static func contentAppearance() -> NSAppearance? {
        guard let matte = AppSettings.storedMatte() ?? (AppSettings.storedAppearance() == .gray ? AppSettings.grayMatte : nil) else { return nil }
        return NSAppearance(named: matte > 0.5 ? .darkAqua : .aqua)
    }
}

/// A view filled with the matte color. It follows appearance and Matte Color changes and adopts a
/// light or dark appearance for its contents to match the matte.
final class MatteView: NSView {
    var onMatteChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        appearance = GridColors.contentAppearance()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsDidChange(_:)),
            name: AppSettings.didChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = resolvedMatte
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onMatteChange?()
    }

    @objc private func settingsDidChange(_ notification: Notification) {
        appearance = GridColors.contentAppearance()
        needsDisplay = true
        onMatteChange?()
    }

    /// The matte color resolved for this view's current appearance.
    var resolvedMatte: CGColor {
        GridColors.background(for: effectiveAppearance).cgColor
    }
}
