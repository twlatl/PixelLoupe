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
    /// How far it's tilted, in radians counterclockwise.
    var angle: CGFloat = 0
    /// How much closer the photo is than `zoom`, when it moves inside its place: tilted, a slide zooming in starts
    /// enlarged to cover it, so it goes further to still close in.
    var closer: CGFloat = 1

    static let still = SlideshowMotion(zoom: 1, center: CGPoint(x: 0.5, y: 0.5))
    /// The closest any motion gets.
    static let maximumZoom: CGFloat = 1.18

    /// The closest view once a tilted photo has been enlarged to cover its place, to render photos sharp enough for.
    static let closestView = maximumZoom * 1.12

    /// How far a slide is tilted as it starts.
    static let startingTilt: CGFloat = 3.5 * .pi / 180

    /// Slide `index`'s motion at `progress`: between the whole photo and a close view, at an even pace. With `tilts` it starts
    /// a little tilted (each slide the other way from the one before) and levelling out. With faces
    /// (`focus` is their middle) the close view is on them; without, it's to one side, a different one each slide.
    static func kenBurns(_ zoom: SlideshowSettings.Zoom, index: Int, focus: CGPoint?, progress: Double,
                         tilts: Bool = true) -> SlideshowMotion {
        let zoomsIn = switch zoom {
        case .zoomIn: true
        case .zoomOut: false
        case .alternate: index.isMultiple(of: 2)
        }
        var target = focus
        if target == nil {
            let directions = [CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)]
            // Two slides a direction, so alternating zooms doesn't tie each direction to one of them.
            let direction = directions[(index / 2) % directions.count]
            target = CGPoint(x: 0.5 + direction.x, y: 0.5 + direction.y)
        }
        // Held to what the close view can reach, so the pan never runs into the photo's edge and stops.
        let room = (1 - 1 / maximumZoom) / 2
        func held(_ value: CGFloat) -> CGFloat { min(max(value, 0.5 - room), 0.5 + room) }
        let closeCenter = CGPoint(x: held(target?.x ?? 0.5), y: held(target?.y ?? 0.5))
        let p = CGFloat(min(max(progress, 0), 1))
        let t = zoomsIn ? p : 1 - p
        // The center moves with how much room the zoom has made, so it's within the photo all the way.
        let scale = 1 + (maximumZoom - 1) * t
        let reach = (1 - 1 / scale) / (1 - 1 / maximumZoom)
        return SlideshowMotion(zoom: scale, center: CGPoint(x: 0.5 + (closeCenter.x - 0.5) * reach,
                                                            y: 0.5 + (closeCenter.y - 0.5) * reach),
                               angle: tilts ? (index.isMultiple(of: 2) ? 1 : -1) * startingTilt * (1 - p) : 0,
                               closer: tilts && zoomsIn ? 1 + 0.1 * p : 1)
    }
}
