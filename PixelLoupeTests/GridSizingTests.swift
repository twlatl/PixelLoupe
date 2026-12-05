import AppKit
import Testing
@testable import PixelLoupe

@Suite("Grid sizing")
@MainActor
struct GridSizingTests {
    /// The width a row of `sizing` takes up with `spacing` between its cells.
    private func rowWidth(_ sizing: GridSizing, spacing: CGFloat) -> CGFloat {
        sizing.cellWidth * CGFloat(sizing.columns) + spacing * CGFloat(sizing.columns - 1)
    }

    @Test func cellsStretchToFillTheRow() {
        // 1000 points fits five 180-point cells with 6-point gaps (5 × 180 + 4 × 6 = 924), so each grows to 195.2.
        let sizing = GridSizing(availableWidth: 1000, minimumCellWidth: 180, spacing: 6, scale: 1)
        #expect(sizing.columns == 5)
        #expect(sizing.cellWidth == 195)
    }

    @Test func cellsRoundDownToWholeBackingPixels() {
        let sizing = GridSizing(availableWidth: 1000, minimumCellWidth: 180, spacing: 6, scale: 2)
        #expect(sizing.cellWidth == 195)
        let halves = GridSizing(availableWidth: 1002, minimumCellWidth: 180, spacing: 6, scale: 2)
        #expect(halves.cellWidth == 195.5)
    }

    @Test func theGapNeverGrowsPastTheSpacing() {
        let spacing: CGFloat = 6
        for scale: CGFloat in [1, 2] {
            for available in stride(from: CGFloat(300), through: 2400, by: 7) {
                for minimum in stride(from: CGFloat(80), through: 400, by: 3) {
                    let sizing = GridSizing(availableWidth: available, minimumCellWidth: minimum, spacing: spacing, scale: scale)
                    let leftover = available - rowWidth(sizing, spacing: spacing)
                    #expect(leftover >= 0, "row overflows at \(available) / \(minimum)")
                    // Rounding to pixels leaves less than a pixel per cell, shared out between the gaps.
                    #expect(leftover < CGFloat(sizing.columns) / scale, "gap too wide at \(available) / \(minimum)")
                    if available >= minimum { #expect(sizing.cellWidth >= minimum - 1 / scale) }
                }
            }
        }
    }

    @Test func columnsStepAsTheSliderMoves() {
        let columns = stride(from: CGFloat(80), through: 400, by: 1).map {
            GridSizing(availableWidth: 1200, minimumCellWidth: $0, spacing: 6).columns
        }
        #expect(columns.first == 14)
        #expect(columns.last == 2)
        #expect(zip(columns, columns.dropFirst()).allSatisfy { $0 >= $1 })
    }

    @Test func aNarrowRowHasOneCellAsWideAsTheRow() {
        let sizing = GridSizing(availableWidth: 250, minimumCellWidth: 400, spacing: 6)
        #expect(sizing.columns == 1)
        #expect(sizing.cellWidth == 250)
        #expect(GridSizing(availableWidth: 0, minimumCellWidth: 200, spacing: 6).cellWidth == 1)
    }

    // MARK: - The Thumbnails slider's stops

    @Test func thereIsAStopForEachColumnCount() {
        let range = LibraryState.thumbnailSizeRange
        let stops = GridSizing.sizeStops(availableWidth: 1546, spacing: 6, in: range)
        // 1552 / 191 fits 8 columns at the smallest size, 188 points each; 1552 / 406 fits 3 at the largest.
        #expect(stops.first == 188)
        #expect(stops.last == 400)
        let columns = stops.map { GridSizing(availableWidth: 1546, minimumCellWidth: $0, spacing: 6).columns }
        #expect(columns == [8, 7, 6, 5, 4, 3])
        // At each stop but the capped last one, the cells are exactly the stop's size.
        for stop in stops.dropLast() {
            #expect(abs(GridSizing(availableWidth: 1546, minimumCellWidth: stop, spacing: 6).cellWidth - stop) < 1)
        }
    }

    @Test func eachSizeShowsTheColumnsOfTheStopAtOrAboveIt() {
        let stops = GridSizing.sizeStops(availableWidth: 1546, spacing: 6, in: LibraryState.thumbnailSizeRange)
        for size in stride(from: 185.0, through: 400, by: 0.5) {
            let stop = GridSizing.stop(for: size, in: stops)!
            #expect(GridSizing(availableWidth: 1546, minimumCellWidth: size, spacing: 6).columns
                    == GridSizing(availableWidth: 1546, minimumCellWidth: stop, spacing: 6).columns)
        }
    }

    @Test func aRowNarrowerThanTheSmallestCellHasOneStop() {
        #expect(GridSizing.sizeStops(availableWidth: 0, spacing: 6, in: 185...400).isEmpty)
        #expect(GridSizing.sizeStops(availableWidth: 150, spacing: 6, in: 185...400) == [185])
        #expect(GridSizing.sizeStops(availableWidth: 300, spacing: 6, in: 185...400) == [300])
    }

    @Test func steppingTheSizeAddsOrDropsOneColumn() {
        let state = LibraryState(thumbnailSizeKey: "GridSizingTests.ThumbnailSize")
        defer { Defaults.store.removeObject(forKey: "GridSizingTests.ThumbnailSize") }
        state.thumbnailSizeStops = GridSizing.sizeStops(availableWidth: 1546, spacing: 6, in: LibraryState.thumbnailSizeRange)
        state.thumbnailSize = 190   // between stops: shows 7 columns, the stop at 215.71…
        state.stepThumbnailSize(by: 1)
        #expect(GridSizing(availableWidth: 1546, minimumCellWidth: state.thumbnailSize, spacing: 6).columns == 6)
        state.stepThumbnailSize(by: -2)
        #expect(state.thumbnailSize == 188)
        state.stepThumbnailSize(by: -1)
        #expect(state.thumbnailSize == 188, "the smallest stays the smallest")
    }

    @Test func theSliderHasAnEvenlySpacedTickPerStop() throws {
        let state = LibraryState(thumbnailSizeKey: "GridSizingTests.ThumbnailSize")
        defer { Defaults.store.removeObject(forKey: "GridSizingTests.ThumbnailSize") }
        let bar = BottomBarViewController(state: state)
        _ = bar.view
        let slider = try #require(bar.view.subviews.compactMap { $0 as? MonochromeSlider }.first)

        state.thumbnailSizeStops = GridSizing.sizeStops(availableWidth: 1546, spacing: 6, in: LibraryState.thumbnailSizeRange)
        state.thumbnailSize = 190   // shows 7 columns: the second stop
        #expect(slider.numberOfTickMarks == 6)
        #expect(slider.allowsTickMarkValuesOnly)
        #expect(slider.minValue == 0 && slider.maxValue == 5)
        #expect(slider.doubleValue == 1)
        #expect(state.thumbnailSize == 190, "showing the slider doesn't move the size")

        slider.doubleValue = 3
        slider.sendAction(slider.action, to: slider.target)
        #expect(state.thumbnailSize == state.thumbnailSizeStops[3])
        #expect(GridSizing(availableWidth: 1546, minimumCellWidth: state.thumbnailSize, spacing: 6).columns == 5)

        state.thumbnailSizeStops = [300]   // too narrow for two columns
        #expect(!slider.isEnabled)
    }
}
