import CoreGraphics

/// Works out the Library grid's columns and cell width (RAW-337).
///
/// The Thumbnails slider sets the smallest a cell may be. The grid fits as many columns of at least that width as
/// the row holds, then stretches the cells to fill the row, so the gap between thumbnails is always the grid's
/// spacing; the leftover width never piles up between or beside the cells.
struct GridSizing: Equatable {
    /// How many cells fit across a row.
    let columns: Int
    /// The width of each cell, in points, rounded down to whole backing pixels.
    let cellWidth: CGFloat

    /// - Parameters:
    ///   - availableWidth: The row's width inside the section insets.
    ///   - minimumCellWidth: The Thumbnails slider's size.
    ///   - spacing: The gap between neighbouring cells.
    ///   - scale: The backing scale factor; cell widths round down to whole pixels so a row never overflows.
    init(availableWidth: CGFloat, minimumCellWidth: CGFloat, spacing: CGFloat, scale: CGFloat = 1) {
        let minimum = max(1, minimumCellWidth)
        let width = max(0, availableWidth)
        let columns = max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
        let fill = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let scale = max(1, scale)
        self.columns = columns
        // A row too narrow for even one cell of the minimum size gets one cell as wide as the row.
        self.cellWidth = max(1, (fill * scale).rounded(.down) / scale)
    }

    /// The Thumbnails slider's stops (its ticks), smallest first: one per column count the row can have within
    /// `range`, at the size the cells are with that many columns, so stepping the slider adds or drops one column.
    /// The fewest columns' stop is capped at the top of the range.
    static func sizeStops(availableWidth: CGFloat, spacing: CGFloat, in range: ClosedRange<Double>) -> [Double] {
        guard availableWidth > 0 else { return [] }
        let span = Double(availableWidth + spacing), gap = Double(spacing)
        let most = max(1, Int(span / (max(1, range.lowerBound) + gap)))
        let fewest = min(most, max(1, Int(span / (range.upperBound + gap))))
        var stops: [Double] = []
        for columns in (fewest...most).reversed() {
            let size = (span / Double(columns) - gap).clamped(to: range)
            if stops.last != size { stops.append(size) }
        }
        return stops.sorted()
    }

    /// The stop showing the same number of columns as `size`: the smallest stop at or above it.
    static func stop(for size: Double, in stops: [Double]) -> Double? {
        stops.first { $0 >= size - 0.0001 } ?? stops.last
    }
}
