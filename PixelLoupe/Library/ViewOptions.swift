import AppKit
import Observation

/// View ▸ View Options…, Grid View: what the Library grid's cells show besides the photo (RAW-343). The
/// defaults are how the grid looked before there were options, which is also how the filmstrip keeps looking.
nonisolated struct GridViewOptions: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case compact, expanded

        var title: String {
            switch self {
            case .compact: String(localized: "Compact Cells")
            case .expanded: String(localized: "Expanded Cells")
            }
        }
    }

    /// The expanded cell's header, as Lightroom starts it: left and right, then the second line's.
    static let defaultHeaderLabels: [PhotoLabelField] = [.fileName, .copyNameOrFileBaseName, .currentDimensions, .fileExtension]

    /// How much of the label color tints a cell. A selected cell takes ``selectedBoost`` more.
    enum Tint: Int, Codable, CaseIterable, Sendable {
        case ten = 10, twenty = 20, thirty = 30, forty = 40, fifty = 50

        static let selectedBoost = 0.15

        var fraction: Double { Double(rawValue) / 100 }
        var title: String { fraction.formatted(.percent) }
    }

    /// Off leaves only the pictures and what warns about them or counts them.
    var showsExtras = true
    var style = Style.compact
    var tintsWithLabelColors = true
    var labelTint = Tint.forty
    var showsTooltips = true
    var showsFlags = true
    var showsIndexNumber = false
    var showsTopLabel = false
    var topLabel = PhotoLabelField.copyNameAndFileBaseName
    var showsBottomLabel = false
    var bottomLabel = PhotoLabelField.cameraAndLens
    var showsClickableOnHoverOnly = false
    var showsBadges = false
    /// The compact cell's rotate buttons.
    var showsRotationButtons = false
    var showsExpandedIndexNumber = false
    var showsHeaderLabels = true
    var headerLabels = GridViewOptions.defaultHeaderLabels
    var showsRatingFooter = true
    var includesColorLabel = true
    var includesRotationButtons = true

    // Set only by the filmstrip (``FilmstripViewOptions``).
    var showsStars = true
    var showsStackCounts = true
    /// The index number as small digits above the picture rather than large ones behind it.
    var usesSmallIndex = false
    /// Whether clicking the stars, flag and rotate buttons does anything, and clicking a badge.
    var clicksMarks = true
    var clicksBadges = true

    init() {}

    /// Settings saved before an option existed, or with a choice this version doesn't know, keep its default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let saved = try? values.decodeIfPresent(Value.self, forKey: key) { value = saved }
        }
        read(.showsExtras, into: &showsExtras)
        read(.style, into: &style)
        read(.tintsWithLabelColors, into: &tintsWithLabelColors)
        read(.labelTint, into: &labelTint)
        read(.showsTooltips, into: &showsTooltips)
        read(.showsFlags, into: &showsFlags)
        read(.showsIndexNumber, into: &showsIndexNumber)
        read(.showsTopLabel, into: &showsTopLabel)
        read(.topLabel, into: &topLabel)
        read(.showsBottomLabel, into: &showsBottomLabel)
        read(.bottomLabel, into: &bottomLabel)
        read(.showsClickableOnHoverOnly, into: &showsClickableOnHoverOnly)
        read(.showsBadges, into: &showsBadges)
        read(.showsRotationButtons, into: &showsRotationButtons)
        read(.showsExpandedIndexNumber, into: &showsExpandedIndexNumber)
        read(.showsHeaderLabels, into: &showsHeaderLabels)
        read(.headerLabels, into: &headerLabels)
        read(.showsRatingFooter, into: &showsRatingFooter)
        read(.includesColorLabel, into: &includesColorLabel)
        read(.includesRotationButtons, into: &includesRotationButtons)
        if headerLabels.count != Self.defaultHeaderLabels.count { headerLabels = Self.defaultHeaderLabels }
    }

    // MARK: - What a cell shows

    var isExpanded: Bool { showsExtras && style == .expanded }
    var showsIndex: Bool { showsExtras && (style == .compact ? showsIndexNumber : showsExpandedIndexNumber) }
    var showsRating: Bool { showsExtras && showsStars && (style == .compact || showsRatingFooter) }
    var showsColorSwatch: Bool { isExpanded && showsRatingFooter && includesColorLabel }
    var showsRotation: Bool {
        showsExtras && (style == .compact ? showsRotationButtons : showsRatingFooter && includesRotationButtons)
    }

    /// J: compact cells, expanded cells, no extras, and round again.
    var cycled: GridViewOptions {
        var next = self
        if !showsExtras {
            next.showsExtras = true
            next.style = .compact
        } else if style == .compact {
            next.style = .expanded
        } else {
            next.showsExtras = false
        }
        return next
    }

    // MARK: - Cell metrics

    /// The strip above the picture: the compact cell's top label, or the expanded cell's header. (The index
    /// number sits behind the picture.)
    var headerHeight: CGFloat {
        guard showsExtras else { return 0 }
        return style == .compact ? (showsTopLabel ? 18 : usesSmallIndex && showsIndexNumber ? 14 : 0) : (showsHeaderLabels ? 42 : 0)
    }
    /// The line below the picture for the bottom label.
    var bottomLabelHeight: CGFloat { showsExtras && style == .compact && showsBottomLabel ? 14 : 0 }
    /// Everything below the picture: the footer and the bottom label, or just the inset without either.
    var footerHeight: CGFloat {
        guard showsExtras else { return 6 }
        if style == .compact { return PhotoGridItem.footerHeight + bottomLabelHeight }
        return showsRatingFooter || showsFlags ? 28 : 6
    }
    /// How much taller than wide a cell is.
    var extraHeight: CGFloat { showsExtras ? headerHeight + footerHeight : 0 }
}

/// View ▸ View Options…, Loupe View: the info overlay and the loading message (RAW-345).
nonisolated struct LoupeViewOptions: Codable, Equatable, Sendable {
    enum Overlay: String, Codable, CaseIterable, Sendable {
        case info1, info2

        var title: String {
            switch self {
            case .info1: String(localized: "Info 1")
            case .info2: String(localized: "Info 2")
            }
        }
    }

    /// Lightroom's starting lines for each overlay.
    static let defaultInfo1: [PhotoLabelField] = [.fileNameAndCopyName, .captureDate, .currentDimensions]
    static let defaultInfo2: [PhotoLabelField] = [.fileNameAndCopyName, .exposureAndISO, .lensSetting]

    var showsOverlay = false
    var overlay = Overlay.info1
    var info1 = LoupeViewOptions.defaultInfo1
    var info2 = LoupeViewOptions.defaultInfo2
    var showsInfo1Briefly = false
    var showsInfo2Briefly = false
    var showsLoadingMessage = true

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let saved = try? values.decodeIfPresent(Value.self, forKey: key) { value = saved }
        }
        read(.showsOverlay, into: &showsOverlay)
        read(.overlay, into: &overlay)
        read(.info1, into: &info1)
        read(.info2, into: &info2)
        read(.showsInfo1Briefly, into: &showsInfo1Briefly)
        read(.showsInfo2Briefly, into: &showsInfo2Briefly)
        read(.showsLoadingMessage, into: &showsLoadingMessage)
        if info1.count != Self.defaultInfo1.count { info1 = Self.defaultInfo1 }
        if info2.count != Self.defaultInfo2.count { info2 = Self.defaultInfo2 }
    }

    /// The chosen overlay's lines.
    var fields: [PhotoLabelField] { overlay == .info1 ? info1 : info2 }
    /// Whether the chosen overlay, while it's off, appears for a moment with each new photo.
    var showsBriefly: Bool { !showsOverlay && (overlay == .info1 ? showsInfo1Briefly : showsInfo2Briefly) }

    /// I: Info 1, Info 2, off, and round again.
    var cycled: LoupeViewOptions {
        var next = self
        if !showsOverlay {
            next.showsOverlay = true
            next.overlay = .info1
        } else if overlay == .info1 {
            next.overlay = .info2
        } else {
            next.showsOverlay = false
        }
        return next
    }
}

/// The filmstrip's right-click ▸ View Options (RAW-354), with Lightroom's starting choices.
nonisolated struct FilmstripViewOptions: Codable, Equatable, Sendable {
    var showsBadges = false
    var ignoresBadgeClicks = false
    var showsRatingsAndPicks = true
    var showsStackCounts = true
    var showsTooltips = true
    var showsIndexNumber = true
    var showsPhotosInNavigator = true

    init() {}

    /// Settings saved before an option existed keep its default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys, into value: inout Bool) {
            if let saved = try? values.decodeIfPresent(Bool.self, forKey: key) { value = saved }
        }
        read(.showsBadges, into: &showsBadges)
        read(.ignoresBadgeClicks, into: &ignoresBadgeClicks)
        read(.showsRatingsAndPicks, into: &showsRatingsAndPicks)
        read(.showsStackCounts, into: &showsStackCounts)
        read(.showsTooltips, into: &showsTooltips)
        read(.showsIndexNumber, into: &showsIndexNumber)
        read(.showsPhotosInNavigator, into: &showsPhotosInNavigator)
    }

    /// How these draw the filmstrip's cells.
    var cellOptions: GridViewOptions {
        var options = GridViewOptions()
        options.showsBadges = showsBadges
        options.showsStars = showsRatingsAndPicks
        options.showsFlags = showsRatingsAndPicks
        options.showsStackCounts = showsStackCounts
        options.showsTooltips = showsTooltips
        options.showsIndexNumber = showsIndexNumber
        options.usesSmallIndex = true
        options.clicksMarks = false
        options.clicksBadges = !ignoresBadgeClicks
        return options
    }
}

/// The app's view options, shared by every catalog. Changes are saved at once and broadcast with
/// `didChangeNotification` so the grids redraw while View Options is open.
@Observable
final class ViewOptions {
    static let shared = ViewOptions()

    static let didChangeNotification = Notification.Name("ViewOptionsDidChange")
    private static let gridKey = "LibraryViewOptionsGrid"
    private static let loupeKey = "LibraryViewOptionsLoupe"
    private static let filmstripKey = "FilmstripViewOptions"

    var grid: GridViewOptions {
        didSet {
            guard grid != oldValue else { return }
            Defaults.store.set(try? JSONEncoder().encode(grid), forKey: Self.gridKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var loupe: LoupeViewOptions {
        didSet {
            guard loupe != oldValue else { return }
            Defaults.store.set(try? JSONEncoder().encode(loupe), forKey: Self.loupeKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    var filmstrip: FilmstripViewOptions {
        didSet {
            guard filmstrip != oldValue else { return }
            Defaults.store.set(try? JSONEncoder().encode(filmstrip), forKey: Self.filmstripKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    private init() {
        grid = Self.storedGrid()
        loupe = Defaults.store.data(forKey: Self.loupeKey).flatMap { try? JSONDecoder().decode(LoupeViewOptions.self, from: $0) }
            ?? LoupeViewOptions()
        filmstrip = Defaults.store.data(forKey: Self.filmstripKey).flatMap { try? JSONDecoder().decode(FilmstripViewOptions.self, from: $0) }
            ?? FilmstripViewOptions()
    }

    static func storedGrid() -> GridViewOptions {
        Defaults.store.data(forKey: gridKey).flatMap { try? JSONDecoder().decode(GridViewOptions.self, from: $0) }
            ?? GridViewOptions()
    }
}
