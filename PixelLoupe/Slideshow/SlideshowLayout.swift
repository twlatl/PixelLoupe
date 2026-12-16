import CoreGraphics
import Foundation

/// Where a slide's photo and text go in a frame. Every measure is a share of the frame, so the preview and the
/// video (at any size) look the same. Coordinates have their origin at the bottom left, as Core Image's do.
nonisolated struct SlideshowLayout: Equatable, Sendable {
    let frame: CGSize
    /// The strip along the bottom the text is drawn in; empty with all text off.
    let textBand: CGRect
    /// Where the photo may be: the whole of it when filling, what it's fitted into otherwise.
    let photoArea: CGRect
    /// The title's and the date and caption line's sizes in pixels.
    let titleSize: CGFloat
    let detailSize: CGFloat
    let titleHeight: CGFloat
    /// The date and caption's: two lines when captions are shown.
    let detailHeight: CGFloat
    /// Between the title and the line under it.
    let textGap: CGFloat
    let textInset: CGFloat
    let textBottom: CGFloat
    /// Around the words on a text box over the photo.
    let textPadding: CGFloat
    /// The text is on a box over the photo, which has the whole frame.
    let overlaysText: Bool
    /// The text is on a box, wherever it is.
    let boxesText: Bool
    /// The text is where it was dragged to, not under the photo.
    let floatsText: Bool
    /// The border around the photo, and how wide it is in pixels (none: 0). It's outside `photoArea`.
    let border: SlideshowSettings.Border
    let borderWidth: CGFloat
    let dropShadow: Bool
    /// Ken Burns moves the bordered photo as a whole, not the photo inside its border.
    let movesPrint: Bool
    /// The frame's size over a 1080p frame's, which every size in pixels is a multiple of.
    let scale: CGFloat
    let background: SlideshowSettings.Color
    private let scaling: SlideshowSettings.Scaling

    init(settings: SlideshowSettings, frame: CGSize) {
        self.frame = frame
        scaling = settings.scaling
        overlaysText = settings.overlaysText
        boxesText = settings.boxesSlideText
        floatsText = settings.slideText.position != nil
        background = settings.backgroundColor
        let scale = min(frame.width, frame.height) / 1080
        self.scale = scale
        border = settings.border
        borderWidth = settings.border == .none ? 0 : (CGFloat(settings.borderWidth) * scale).rounded()
        dropShadow = settings.dropShadow
        movesPrint = settings.border != .none && settings.transitionMode == .kenBurns
        titleSize = CGFloat(settings.slideText.fontSize) * scale
        detailSize = titleSize * 0.55
        titleHeight = settings.showsTitle ? ceil(titleSize * 1.25) : 0
        detailHeight = settings.showsDate || settings.showsCaption ? ceil(detailSize * 1.3 * (settings.showsCaption ? 2 : 1)) : 0
        textGap = titleHeight > 0 && detailHeight > 0 ? (titleSize * 0.2).rounded() : 0
        textInset = (frame.width * 0.06).rounded()
        textBottom = (frame.height * 0.035).rounded()
        // Text that has been dragged away has no band of its own under the photo.
        let hasText = titleHeight + detailHeight > 0 && settings.slideText.position == nil
        textPadding = (titleSize * 0.4).rounded()
        let above = settings.overlaysText ? 2 * textPadding : (frame.height * 0.015).rounded()
        let bandHeight = hasText ? min(frame.height / 2, above + titleHeight + textGap + detailHeight + textBottom) : 0
        textBand = CGRect(x: 0, y: 0, width: frame.width, height: bandHeight)
        let under = settings.overlaysText ? 0 : bandHeight
        var area = CGRect(x: 0, y: under, width: frame.width, height: frame.height - under)
        if settings.scaling == .fit {
            // A small black margin, except below, where the text band already stands off.
            let margin = (frame.height * 0.05).rounded()
            area = CGRect(x: margin, y: bandHeight > 0 ? bandHeight : margin, width: area.width - 2 * margin,
                          height: area.height - margin - (bandHeight > 0 ? 0 : margin))
        }
        // The border is drawn around the photo, so the photo is smaller by its width on every side.
        photoArea = borderWidth > 0 && area.width > 2 * borderWidth && area.height > 2 * borderWidth
            ? area.insetBy(dx: borderWidth, dy: borderWidth) : area
    }

    /// Where a photo `aspect` (width over height) is drawn: the whole of it, centered, when fitting; the whole area,
    /// cropping it, when filling.
    func photoRect(aspect: CGFloat) -> CGRect {
        guard scaling == .fit, aspect > 0, photoArea.width > 0, photoArea.height > 0 else { return photoArea }
        let width = min(photoArea.width, photoArea.height * aspect)
        let height = width / aspect
        return CGRect(x: photoArea.midX - width / 2, y: photoArea.midY - height / 2, width: width, height: height)
    }

    /// The border's outer edge around a photo `aspect` wide; nil without a border.
    func borderRect(aspect: CGFloat) -> CGRect? {
        borderWidth > 0 ? photoRect(aspect: aspect).insetBy(dx: -borderWidth, dy: -borderWidth) : nil
    }

    /// The long edge, in pixels, to render a photo `aspect` at so it stays sharp when zoomed `zoom` times.
    func renderEdge(aspect: CGFloat, zoom: CGFloat) -> CGFloat {
        let aspect = aspect > 0 ? aspect : 1.5
        let rect = photoRect(aspect: aspect)
        let height = max(rect.width / aspect, rect.height)
        return ceil(height * max(aspect, 1) * zoom)
    }
}
