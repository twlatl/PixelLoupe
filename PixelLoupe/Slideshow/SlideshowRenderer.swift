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

    /// A line or paragraph of a text block, and the most height it may take.
    private struct TextPart {
        var string: NSAttributedString
        var height: CGFloat
    }

    private static func attributed(_ string: String, style: SlideshowText, size: CGFloat, weight: SlideshowSettings.Weight,
                                   wraps: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch style.alignment {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        let color = style.color
        return NSAttributedString(string: string, attributes: [
            .font: font(style.typeface, weight, size: size),
            .foregroundColor: color.nsColor,
            .paragraphStyle: paragraph,
        ])
    }

    /// `parts` drawn one under another, as wide as the widest (up to `room`), on a box when `boxed`. Its image starts
    /// at the origin. `measured` gives each part the height its words take, rather than what it was allowed.
    private static func block(_ parts: [TextPart], style: SlideshowText, room: CGFloat, padding: CGFloat, gap: CGFloat,
                              boxed: Bool, measured: Bool) -> CIImage? {
        guard !parts.isEmpty, room >= 1, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawing: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let padding = boxed ? padding : 0
        let inner = max(1, room - 2 * padding)
        var parts = parts
        var widest: CGFloat = 0
        for index in parts.indices {
            let used = parts[index].string.boundingRect(with: CGSize(width: inner, height: parts[index].height), options: drawing)
            widest = max(widest, min(ceil(used.width), inner))
            if measured { parts[index].height = min(ceil(used.height), parts[index].height) }
        }
        let height = parts.map(\.height).reduce(0, +) + gap * CGFloat(parts.count - 1)
        // A point to spare, so measuring and drawing wrap alike.
        let size = CGSize(width: ceil(min(widest + 1, inner) + 2 * padding), height: ceil(height + 2 * padding))
        guard size.width >= 1, size.height >= 1,
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        if boxed {
            let radius = style.roundsBackground ? min(padding, size.height / 2) : 0
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: radius, cornerHeight: radius,
                                   transform: nil))
            context.setFillColor(style.backgroundColor.cgColor)
            context.fillPath()
        }
        var top = size.height - padding
        for part in parts {
            part.string.draw(with: CGRect(x: padding, y: top - part.height, width: size.width - 2 * padding, height: part.height),
                             options: drawing)
            top -= part.height + gap
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// The bottom left corner of something `size` big with its center at `center` (shares of `frame`, origin bottom
    /// left), kept inside the frame. Bigger than it, it stays centered.
    static func origin(of size: CGSize, centeredAt center: CGPoint, in frame: CGSize) -> CGPoint {
        func place(_ center: CGFloat, length: CGFloat, within total: CGFloat) -> CGFloat {
            guard length < total else { return (total - length) / 2 }
            return min(max((center * total - length / 2).rounded(), 0), total - length)
        }
        return CGPoint(x: place(center.x, length: size.width, within: frame.width),
                       y: place(center.y, length: size.height, within: frame.height))
    }

    /// The text of a slide, placed in the frame, on its box when it has one; nil when there's none. It's under the
    /// photo (or at the bottom of it) until it has been dragged somewhere.
    static func text(for photo: ContactSheetPhoto, settings: SlideshowSettings, layout: SlideshowLayout) -> CIImage? {
        let (title, detail) = lines(for: photo, settings: settings)
        let style = settings.slideText
        var parts: [TextPart] = []
        if let title {
            parts.append(TextPart(string: attributed(title, style: style, size: layout.titleSize, weight: style.weight, wraps: false),
                                  height: layout.titleHeight))
        }
        if let detail {
            parts.append(TextPart(string: attributed(detail, style: style, size: layout.detailSize, weight: .regular,
                                                     wraps: settings.showsCaption),
                                  height: layout.detailHeight))
        }
        let room = layout.frame.width - 2 * layout.textInset
        guard let block = block(parts, style: style, room: room, padding: layout.textPadding, gap: layout.textGap,
                                boxed: layout.boxesText, measured: layout.boxesText)
        else { return nil }
        let size = block.extent.size
        let origin: CGPoint
        if let position = style.position {
            origin = Self.origin(of: size, centeredAt: position, in: layout.frame)
        } else {
            let x: CGFloat = switch style.alignment {
            case .leading: layout.textInset
            case .center: ((layout.frame.width - size.width) / 2).rounded()
            case .trailing: layout.frame.width - layout.textInset - size.width
            }
            // A box stands on the bottom; lines are placed from the top down, so a photo without a title has its
            // date where the title would be.
            let top = layout.textBottom + layout.detailHeight + layout.textGap + layout.titleHeight
            origin = CGPoint(x: x, y: layout.boxesText ? layout.textBottom : top - size.height)
        }
        return block.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    /// The words shown on every slide, placed in the frame; nil when there are none.
    static func persistentText(_ settings: SlideshowSettings, layout: SlideshowLayout) -> CIImage? {
        let content = settings.persistentContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        let style = settings.persistentText
        let size = CGFloat(style.fontSize) * layout.scale
        let part = TextPart(string: attributed(content, style: style, size: size, weight: style.weight, wraps: true),
                            height: layout.frame.height * 0.9)
        guard let block = block([part], style: style, room: layout.frame.width - 2 * layout.textInset,
                                padding: (size * 0.4).rounded(), gap: 0, boxed: style.showsBackground, measured: true)
        else { return nil }
        let origin = Self.origin(of: block.extent.size, centeredAt: style.position ?? SlideshowSettings.defaultPersistentCenter,
                                 in: layout.frame)
        return block.transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    /// The graphic where it goes in a frame `frame` pixels in size; nil when there's none or it can't be read.
    static func graphic(_ settings: SlideshowSettings, frame: CGSize, images: LogoImages = .shared) -> CIImage? {
        guard let name = settings.graphic.imageName else { return nil }
        // Placed at the corner without insets, then moved so its center is where it was dragged to.
        var placing = settings.graphic
        placing.anchor = .bottomLeft
        placing.horizontalInset = 0
        placing.verticalInset = 0
        guard let placement = WatermarkRenderer.placement(placing, imageURL: images.url(named: name), photoSize: frame) else {
            return nil
        }
        let origin = Self.origin(of: placement.frame.size, centeredAt: settings.graphicCenter, in: frame)
        return placement.image
            .transformed(by: CGAffineTransform(translationX: origin.x - placement.frame.minX, y: origin.y - placement.frame.minY))
            .cropped(to: CGRect(origin: .zero, size: frame))
    }

    /// What stays on top of every frame: the graphic, and the persistent text over it.
    static func overlay(graphic: CIImage?, persistentText: CIImage?) -> CIImage? {
        guard let persistentText else { return graphic }
        return graphic.map { persistentText.composited(over: $0) } ?? persistentText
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
            let edge = layout.borderRect(aspect: aspect)
            // With a border Ken Burns moves the whole print; without one, what shows of the photo.
            var seen = edge != nil && layout.movesPrint ? .still : motion
            // Tilted, the photo has to be a little closer, so that its corners don't show the background.
            seen.zoom *= coverZoom(angle: seen.angle, size: target.size) * seen.closer
            let visible = visibleRect(image: photo.extent.size, aspect: target.width / max(target.height, 1), motion: seen)
            let scale = target.width / max(visible.width, 1)
            var placed = photo
                .clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -photo.extent.minX - visible.minX,
                                                   y: -photo.extent.minY - visible.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
                .transformed(by: rotation(seen.angle, about: CGPoint(x: target.midX, y: target.midY)))
                .cropped(to: target)
            if let edge {
                placed = framed(placed, edge: edge, layout: layout)
                if layout.movesPrint { placed = placed.transformed(by: printTransform(edge, motion: motion)) }
            }
            result = placed.composited(over: result)
        }
        if let text {
            result = text.composited(over: result)
        }
        return result.cropped(to: CGRect(origin: .zero, size: layout.frame))
    }

    /// How much bigger a picture `size` big must be drawn to still fill its place when tilted by `angle`.
    static func coverZoom(angle: CGFloat, size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return cos(abs(angle)) + sin(abs(angle)) * max(size.width / size.height, size.height / size.width)
    }

    private static func rotation(_ angle: CGFloat, about point: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: -point.x, y: -point.y)
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: point.x, y: point.y))
    }

    /// A photo on its border, with the border's shadow under them.
    private static func framed(_ photo: CIImage, edge: CGRect, layout: SlideshowLayout) -> CIImage {
        let border = CIImage(color: layout.border == .white ? .white : .black).cropped(to: edge)
        let print = photo.composited(over: border)
        guard layout.dropShadow else { return print }
        let shadow = CIImage(color: .black).cropped(to: edge)
            .applyingGaussianBlur(sigma: Double(12 * layout.scale))
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.6)])
            .transformed(by: CGAffineTransform(translationX: 0, y: -8 * layout.scale))
        return print.composited(over: shadow)
    }

    /// Ken Burns for a bordered photo, whose outer edge at its largest is `edge`: it grows to that from smaller, or
    /// shrinks from it, and levels out, about its middle.
    static func printTransform(_ edge: CGRect, motion: SlideshowMotion) -> CGAffineTransform {
        let scale = min(motion.zoom / SlideshowMotion.maximumZoom, 1)
        let middle = CGPoint(x: edge.midX, y: edge.midY)
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: middle.x * (1 - scale), ty: middle.y * (1 - scale))
            .concatenating(rotation(motion.angle, about: middle))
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

    /// The slideshow's frame at `time`. `picture` and `text` give slide `index`'s. The overlay (the graphic and the
    /// persistent text) stays put on top, through transitions.
    static func frame(at time: Double, timeline: SlideshowTimeline, slides: [ContactSheetPhoto], settings: SlideshowSettings,
                      layout: SlideshowLayout, overlay: CIImage?, picture: (Int) -> Picture,
                      text: (Int) -> CIImage?) -> CIImage {
        func marked(_ image: CIImage) -> CIImage { overlay?.composited(over: image) ?? image }
        guard !slides.isEmpty, slides.count == timeline.count else { return marked(background(layout)) }
        func composed(_ index: Int) -> CIImage {
            let photo = picture(index)
            let aspect = photo.image.map { $0.extent.width / max($0.extent.height, 1) } ?? slides[index].aspect
            var motion = SlideshowMotion.still
            if settings.transitionMode == .kenBurns {
                motion = .kenBurns(settings.zoom, index: index, focus: settings.pansTowardFaces ? photo.focus : nil,
                                   progress: timeline.progress(of: index, at: time), tilts: settings.tiltsPhotos)
            }
            return slide(photo: photo.image, aspect: aspect, motion: motion, text: text(index), layout: layout)
        }
        let index = timeline.index(at: time)
        guard let progress = timeline.transition(at: time) else { return marked(composed(index)) }
        return marked(transition(from: composed(index - 1), to: composed(index), progress: progress, settings: settings,
                                 frame: layout.frame))
    }
}
