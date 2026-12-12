import AppKit
import Observation

/// View ▸ View Options…, Grid View: what the Library grid's cells show besides the photo (RAW-343). The
/// defaults are how the grid looked before there were options, which is also how the filmstrip keeps looking.
nonisolated struct GridViewOptions: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case compact

        var title: String { String(localized: "Compact Cells") }
    }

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
    }

    // MARK: - Cell metrics

    /// The strip above the picture for the top label. (The index number sits behind the picture.)
    var headerHeight: CGFloat { showsExtras && showsTopLabel ? 18 : 0 }
    /// The line below the picture for the bottom label.
    var bottomLabelHeight: CGFloat { showsExtras && showsBottomLabel ? 14 : 0 }
    /// Everything below the picture: the rating footer and the bottom label, or just the inset without extras.
    var footerHeight: CGFloat { showsExtras ? PhotoGridItem.footerHeight + bottomLabelHeight : 6 }
    /// How much taller than wide a cell is.
    var extraHeight: CGFloat { showsExtras ? headerHeight + footerHeight : 0 }
}

/// The app's view options, shared by every catalog. Changes are saved at once and broadcast with
/// `didChangeNotification` so the grids redraw while View Options is open.
@Observable
final class ViewOptions {
    static let shared = ViewOptions()

    static let didChangeNotification = Notification.Name("ViewOptionsDidChange")
    private static let gridKey = "LibraryViewOptionsGrid"

    var grid: GridViewOptions {
        didSet {
            guard grid != oldValue else { return }
            Defaults.store.set(try? JSONEncoder().encode(grid), forKey: Self.gridKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    private init() {
        grid = Self.storedGrid()
    }

    static func storedGrid() -> GridViewOptions {
        Defaults.store.data(forKey: gridKey).flatMap { try? JSONDecoder().decode(GridViewOptions.self, from: $0) }
            ?? GridViewOptions()
    }
}
