import AppKit
import CoreImage

/// Draws a slideshow's frames: the background, the photo where `SlideshowLayout` puts it, and its text underneath. The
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

    static func font(_ typeface: String, _ weight: SlideshowSettings.Weight, size: CGFloat) -> NSFont {
        let weight: NSFont.Weight = switch weight {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        if typeface == SlideshowSettings.systemTypeface { return system }
        if typeface == SlideshowSettings.serifTypeface {
            return system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        }
        // The family's upright face nearest the weight: not every one has all five.
        func distance(_ face: NSFontDescriptor) -> CGFloat {
            let traits = face.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
            let faceWeight = traits?[.weight] as? CGFloat ?? 0
            let slanted: CGFloat = face.symbolicTraits.contains(.italic) ? 10 : 0
            let squeezed: CGFloat = face.symbolicTraits.isDisjoint(with: [.condensed, .expanded]) ? 0 : 1
            return abs(faceWeight - weight.rawValue) + slanted + squeezed
        }
        let faces = NSFontDescriptor(fontAttributes: [.family: typeface]).matchingFontDescriptors(withMandatoryKeys: [.family])
        let nearest = faces.min { distance($0) < distance($1) }
        return nearest.flatMap { NSFont(descriptor: $0, size: size) } ?? system
    }

    static func cgColor(_ color: SlideshowSettings.Color) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }

    /// The text of a slide, placed in the frame, on its box when it's over the photo; nil when there's none.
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
        func attributed(_ string: String, size: CGFloat, weight: SlideshowSettings.Weight, wraps: Bool) -> NSAttributedString {
            let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
            style.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
            let color = settings.textColor
            return NSAttributedString(string: string, attributes: [
                .font: font(settings.typeface, weight, size: size),
                .foregroundColor: NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1),
                .paragraphStyle: style,
            ])
        }
        let drawing: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        var parts: [(string: NSAttributedString, height: CGFloat)] = []
        if let title {
            parts.append((attributed(title, size: layout.titleSize, weight: settings.weight, wraps: false), layout.titleHeight))
        }
        if let detail {
            parts.append((attributed(detail, size: layout.detailSize, weight: .regular, wraps: settings.showsCaption),
                          layout.detailHeight))
        }

        var left = layout.textInset
        var width = band.width - 2 * layout.textInset
        // Lines are placed from the top down, so a photo without a title has its date where the title would be.
        var top = layout.textBottom + layout.detailHeight + layout.textGap + layout.titleHeight
        if layout.overlaysText {
            // The box is as wide and tall as its words, on the side they're aligned to.
            let padding = layout.textPadding
            let room = max(1, width - 2 * padding)
            var widest: CGFloat = 0
            for index in parts.indices {
                let used = parts[index].string.boundingRect(with: CGSize(width: room, height: parts[index].height),
                                                            options: drawing)
                widest = max(widest, min(ceil(used.width), room))
                parts[index].height = min(ceil(used.height), parts[index].height)
            }
            let height = parts.map(\.height).reduce(0, +) + layout.textGap * CGFloat(parts.count - 1)
            // A point to spare, so measuring and drawing wrap alike.
            let size = CGSize(width: min(widest + 1, room) + 2 * padding, height: height + 2 * padding)
            let x: CGFloat = switch settings.alignment {
            case .leading: left
            case .center: (band.width - size.width) / 2
            case .trailing: band.width - layout.textInset - size.width
            }
            let box = CGRect(origin: CGPoint(x: x.rounded(), y: layout.textBottom), size: size)
            let radius = settings.roundsTextBackground ? min(padding, box.height / 2) : 0
            context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(cgColor(settings.textBackgroundColor))
            context.fillPath()
            left = box.minX + padding
            width = box.width - 2 * padding
            top = box.maxY - padding
        }
        for part in parts {
            part.string.draw(with: CGRect(x: left, y: top - part.height, width: width, height: part.height), options: drawing)
            top -= part.height + layout.textGap
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// The graphic where it goes in a frame `frame` pixels in size; nil when there's none or it can't be read.
    static func graphic(_ settings: SlideshowSettings, frame: CGSize, images: LogoImages = .shared) -> CIImage? {
        guard let name = settings.graphic.imageName else { return nil }
        return WatermarkRenderer.placement(settings.graphic, imageURL: images.url(named: name), photoSize: frame)?
            .image.cropped(to: CGRect(origin: .zero, size: frame))
    }

    /// The part of an image (`size` pixels) with the shape `aspect` that `motion` shows: as large as fits, divided
    /// by the zoom, around the motion's center but never past an edge.
    static func visibleRect(image size: CGSize, aspect: CGFloat, motion: SlideshowMotion = .still) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        let width = min(size.width, size.height * aspect) / max(motion.zoom, 1)
        let height = width / aspect
        let x = min(max(motion.center.x * size.width - width / 2, 0), size.width - width)
        let y = min(max(motion.center.y * size.height - height / 2, 0), size.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func black(_ frame: CGSize) -> CIImage {
        CIImage(color: CIColor.black).cropped(to: CGRect(origin: .zero, size: frame))
    }

    /// The frame with nothing on it.
    static func background(_ layout: SlideshowLayout) -> CIImage {
        CIImage(color: CIColor(cgColor: cgColor(layout.background))).cropped(to: CGRect(origin: .zero, size: layout.frame))
    }

    /// One slide: `photo` (at any size, `aspect` wide) and its text on the background. Without a photo (still loading) only the
    /// text shows.
    static func slide(photo: CIImage?, aspect: CGFloat, motion: SlideshowMotion = .still, text: CIImage?,
                      layout: SlideshowLayout) -> CIImage {
        var result = background(layout)
        if let photo, photo.extent.width > 0, photo.extent.height > 0 {
            let target = layout.photoRect(aspect: aspect)
            let visible = visibleRect(image: photo.extent.size, aspect: target.width / max(target.height, 1), motion: motion)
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

    /// `next` replacing `previous`, `progress` (0…1) of the way. Ken Burns slides always dissolve.
    static func transition(from previous: CIImage, to next: CIImage, progress: Double, settings: SlideshowSettings,
                           frame: CGSize) -> CIImage {
        let bounds = CGRect(origin: .zero, size: frame)
        let style = settings.transitionMode == .kenBurns ? .crossDissolve : settings.transitionStyle
        func dissolve(_ from: CIImage, _ to: CIImage, _ time: Double) -> CIImage {
            from.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: to, kCIInputTimeKey: time])
                .cropped(to: bounds)
        }
        switch style {
        case .crossDissolve:
            return dissolve(previous, next, progress)
        case .dipToBlack:
            return progress < 0.5 ? dissolve(previous, black(frame), progress * 2)
                : dissolve(black(frame), next, progress * 2 - 1)
        case .push:
            // The next slide comes in from the right, pushing this one out.
            let travelled = (CGFloat(progress) * frame.width).rounded()
            return next.transformed(by: CGAffineTransform(translationX: frame.width - travelled, y: 0))
                .composited(over: previous.transformed(by: CGAffineTransform(translationX: -travelled, y: 0)))
                .cropped(to: bounds)
        case .wipe:
            // The next slide is uncovered from the left.
            let edge = (CGFloat(progress) * frame.width).rounded()
            guard edge >= 1 else { return previous }
            return next.cropped(to: CGRect(x: 0, y: 0, width: edge, height: frame.height)).composited(over: previous)
                .cropped(to: bounds)
        case .cut:
            return next
        }
    }

    /// A photo ready to draw: its pixels (nil while loading) and where its faces are.
    struct Picture {
        var image: CIImage?
        var focus: CGPoint?
    }

    /// The slideshow's frame at `time`. `picture` and `text` give slide `index`'s. The graphic stays put on top,
    /// through transitions.
    static func frame(at time: Double, timeline: SlideshowTimeline, slides: [ContactSheetPhoto], settings: SlideshowSettings,
                      layout: SlideshowLayout, graphic: CIImage?, picture: (Int) -> Picture,
                      text: (Int) -> CIImage?) -> CIImage {
        func marked(_ image: CIImage) -> CIImage { graphic?.composited(over: image) ?? image }
        guard !slides.isEmpty, slides.count == timeline.count else { return marked(background(layout)) }
        func composed(_ index: Int) -> CIImage {
            let photo = picture(index)
            let aspect = photo.image.map { $0.extent.width / max($0.extent.height, 1) } ?? slides[index].aspect
            var motion = SlideshowMotion.still
            if settings.transitionMode == .kenBurns {
                motion = .kenBurns(settings.zoom, index: index, focus: settings.pansTowardFaces ? photo.focus : nil,
                                   progress: timeline.progress(of: index, at: time))
            }
            return slide(photo: photo.image, aspect: aspect, motion: motion, text: text(index), layout: layout)
        }
        let index = timeline.index(at: time)
        guard let progress = timeline.transition(at: time) else { return marked(composed(index)) }
        return marked(transition(from: composed(index - 1), to: composed(index), progress: progress, settings: settings,
                                 frame: layout.frame))
    }
}
