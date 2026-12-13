import AppKit
import CoreImage

/// Draws a slideshow's frames: black, the photo where `SlideshowLayout` puts it, and its text underneath. The
/// window's preview and the exported video are both made here, so they match.
nonisolated enum SlideshowRenderer {
    /// What's written under a photo: its title, and the date and caption on one line (wrapping to two). Empty
    /// fields are left out.
    static func lines(for photo: ContactSheetPhoto, settings: SlideshowSettings,
                      timeZone: TimeZone = .current) -> (title: String?, detail: String?) {
        let title = settings.showsTitle ? photo.title : nil
        let detail = [
            settings.showsDate ? settings.dateStyle.string(photo.captureDate, timeZone: timeZone) : nil,
            // A caption's own line breaks would push it past its two lines.
            settings.showsCaption ? photo.caption?.split(whereSeparator: \.isNewline).joined(separator: " ") : nil,
        ].compactMap(\.self).joined(separator: "  ·  ")
        return (title, detail.isEmpty ? nil : detail)
    }

    static func font(_ typeface: SlideshowSettings.Typeface, _ weight: SlideshowSettings.Weight, size: CGFloat) -> NSFont {
        let weight: NSFont.Weight = switch weight {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        switch typeface {
        case .sfPro:
            return system
        case .newYork:
            return system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        default:
            // The family's nearest weight: not every one has all five.
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: typeface.title,
                .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
            ])
            return NSFont(descriptor: descriptor, size: size) ?? system
        }
    }

    /// The text under a photo, placed in the frame; nil when there's none.
    static func text(for photo: ContactSheetPhoto, settings: SlideshowSettings, layout: SlideshowLayout) -> CIImage? {
        let (title, detail) = lines(for: photo, settings: settings)
        let band = layout.textBand
        guard title != nil || detail != nil, band.width >= 1, band.height >= 1,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(band.width.rounded()), height: Int(band.height.rounded()),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch settings.alignment {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
        let width = band.width - 2 * layout.textInset
        // Lines are placed from the top down, so a photo without a title has its date where the title would be.
        var top = layout.textBottom + layout.detailHeight + layout.textGap + layout.titleHeight
        func draw(_ string: String, size: CGFloat, weight: SlideshowSettings.Weight, height: CGFloat, wraps: Bool) {
            let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
            style.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
            let color = settings.textColor
            let attributed = NSAttributedString(string: string, attributes: [
                .font: font(settings.typeface, weight, size: size),
                .foregroundColor: NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1),
                .paragraphStyle: style,
            ])
            attributed.draw(with: CGRect(x: layout.textInset, y: top - height, width: width, height: height),
                            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            top -= height + layout.textGap
        }
        if let title {
            draw(title, size: layout.titleSize, weight: settings.weight, height: layout.titleHeight, wraps: false)
        }
        if let detail {
            draw(detail, size: layout.detailSize, weight: .regular, height: layout.detailHeight, wraps: settings.showsCaption)
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// The part of an image (`size` pixels) with the shape `aspect`, as large as fits, around its middle.
    static func visibleRect(image size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        let width = min(size.width, size.height * aspect)
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    static func black(_ frame: CGSize) -> CIImage {
        CIImage(color: CIColor.black).cropped(to: CGRect(origin: .zero, size: frame))
    }

    /// One slide: `photo` (at any size, `aspect` wide) and its text on black. Without a photo (still loading) only the
    /// text shows.
    static func slide(photo: CIImage?, aspect: CGFloat, text: CIImage?, layout: SlideshowLayout) -> CIImage {
        var result = black(layout.frame)
        if let photo, photo.extent.width > 0, photo.extent.height > 0 {
            let target = layout.photoRect(aspect: aspect)
            let visible = visibleRect(image: photo.extent.size, aspect: target.width / max(target.height, 1))
            let scale = target.width / max(visible.width, 1)
            let placed = photo
                .clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -photo.extent.minX - visible.minX,
                                                   y: -photo.extent.minY - visible.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
                .cropped(to: target)
            result = placed.composited(over: result)
        }
        if let text {
            result = text.composited(over: result)
        }
        return result.cropped(to: CGRect(origin: .zero, size: layout.frame))
    }
}
