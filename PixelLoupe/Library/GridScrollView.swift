import AppKit

/// The Library grid's scroll view. Hiding or showing a sidebar changes the grid's width, which moves every photo to
/// another row while the scroll position stays put, so this says when the width is about to change and the grid can
/// note where its photos are first (RAW-341).
final class GridScrollView: NSScrollView {
    /// Called before the width changes, while the photos are still laid out for the old one.
    var onWidthWillChange: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { onWidthWillChange?() }
        super.setFrameSize(newSize)
    }
}
