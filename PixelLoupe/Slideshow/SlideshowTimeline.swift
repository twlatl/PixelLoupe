import CoreGraphics
import Foundation

/// What's on screen when. Every slide has the same length; each after the first arrives over the start of its own
/// time, while the one before carries on underneath.
nonisolated struct SlideshowTimeline: Equatable, Sendable {
    let count: Int
    let slideDuration: Double
    /// How long one slide takes to replace another; 0 for a cut.
    let transitionLength: Double

    init(count: Int, slideDuration: Double, settings: SlideshowSettings) {
        self.count = count
        self.slideDuration = slideDuration
        let cuts = settings.transitionMode == .standard && settings.transitionStyle == .cut
        // Never more than half a slide.
        transitionLength = cuts ? 0 : min(settings.transitionLength, slideDuration / 2)
    }

    var duration: Double { Double(count) * slideDuration }

    /// The slide that's on screen, or arriving, at `time`.
    func index(at time: Double) -> Int {
        guard count > 0, slideDuration > 0 else { return 0 }
        // A hair over, so a slide's own start doesn't round down to the one before.
        return max(0, min(count - 1, Int((time / slideDuration + 1e-9).rounded(.down))))
    }

    /// When slide `index` has fully arrived.
    func settledTime(of index: Int) -> Double {
        Double(index) * slideDuration + (index > 0 ? transitionLength : 0)
    }

    /// How far (0…1) the slide arriving at `time` has replaced the one before; nil when only one shows.
    func transition(at time: Double) -> Double? {
        let index = index(at: time)
        guard index > 0, transitionLength > 0 else { return nil }
        let into = time - Double(index) * slideDuration
        return into < transitionLength ? max(0, into / transitionLength) : nil
    }

    /// How far (0…1) through its time on screen, transitions included, slide `index` is at `time`.
    func progress(of index: Int, at time: Double) -> Double {
        let length = slideDuration + (index < count - 1 ? transitionLength : 0)
        guard length > 0 else { return 0 }
        return max(0, min(1, (time - Double(index) * slideDuration) / length))
    }
}

/// Ken Burns: how much of a photo shows, and around where, as its slide goes by.
nonisolated struct SlideshowMotion: Equatable, Sendable {
    /// 1 shows as much as fits; more is closer.
    var zoom: CGFloat
    /// The middle of what shows, in fractions of the photo from its bottom left.
    var center: CGPoint

    static let still = SlideshowMotion(zoom: 1, center: CGPoint(x: 0.5, y: 0.5))
    /// The closest any motion gets.
    static let maximumZoom: CGFloat = 1.18

    /// Slide `index`'s motion at `progress`. With faces (`focus` is their middle) it closes in on them, or draws back
    /// from them; without, it pans across the frame, a different way each slide.
    static func kenBurns(_ zoom: SlideshowSettings.Zoom, index: Int, focus: CGPoint?, progress: Double) -> SlideshowMotion {
        let zoomsIn = switch zoom {
        case .zoomIn: true
        case .zoomOut: false
        case .alternate: index.isMultiple(of: 2)
        }
        let middle = CGPoint(x: 0.5, y: 0.5)
        let wide: CGFloat, close: CGFloat, wideCenter: CGPoint, closeCenter: CGPoint
        if let focus {
            (wide, close, wideCenter, closeCenter) = (1, 1.15, middle, focus)
        } else {
            // Closer than the whole photo at both ends, so there's room to pan.
            let directions = [CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)]
            let direction = directions[index % directions.count]
            let start = CGPoint(x: 0.5 - direction.x * 0.1, y: 0.5 - direction.y * 0.1)
            let end = CGPoint(x: 0.5 + direction.x * 0.1, y: 0.5 + direction.y * 0.1)
            (wide, close) = (1.08, maximumZoom)
            (wideCenter, closeCenter) = zoomsIn ? (start, end) : (end, start)
        }
        // Eased in and out.
        let p = CGFloat(progress * progress * (3 - 2 * progress))
        let t = zoomsIn ? p : 1 - p
        return SlideshowMotion(
            zoom: wide + (close - wide) * t,
            center: CGPoint(x: wideCenter.x + (closeCenter.x - wideCenter.x) * t,
                            y: wideCenter.y + (closeCenter.y - wideCenter.y) * t))
    }
}
