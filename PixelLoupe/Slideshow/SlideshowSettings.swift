import CoreGraphics
import CoreText
import Foundation

/// Everything the Slideshow window's sidebar chooses (RAW-339). Remembered as last used; the slideshow's name and
/// photos belong to the window and aren't kept.
nonisolated struct SlideshowSettings: Codable, Equatable, Sendable {
    typealias Color = ContactSheetSettings.Color

    enum Scaling: String, Codable, CaseIterable, Sendable { case fit, fill }

    enum TransitionMode: String, Codable, CaseIterable, Sendable { case standard, kenBurns }

    enum TransitionStyle: String, Codable, CaseIterable, Sendable {
        case crossDissolve, dipToBlack, push, wipe, cut

        var title: String {
            switch self {
            case .crossDissolve: String(localized: "Cross Dissolve")
            case .dipToBlack: String(localized: "Dip to Black")
            case .push: String(localized: "Push")
            case .wipe: String(localized: "Wipe")
            case .cut: String(localized: "None (Cut)")
            }
        }
    }

    enum Zoom: String, Codable, CaseIterable, Sendable {
        case zoomIn, zoomOut, alternate

        var title: String {
            switch self {
            case .zoomIn: String(localized: "Zoom In")
            case .zoomOut: String(localized: "Zoom Out")
            case .alternate: String(localized: "Alternate In & Out")
            }
        }
    }

    enum Alignment: String, Codable, CaseIterable, Sendable { case leading, center, trailing }

    enum DateStyle: String, Codable, CaseIterable, Sendable {
        case long, medium, dateTime, iso

        func string(_ date: Date, timeZone: TimeZone = .current) -> String {
            var style = Date.FormatStyle(date: .long, time: .omitted)
            style.timeZone = timeZone
            switch self {
            case .long:
                return date.formatted(style)
            case .medium, .dateTime:
                var medium = Date.FormatStyle(date: .abbreviated, time: self == .dateTime ? .shortened : .omitted)
                medium.timeZone = timeZone
                return date.formatted(medium)
            case .iso:
                return date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
            }
        }
    }

    /// The system's own faces, which aren't among the installed families.
    static let systemTypeface = "SF Pro"
    static let serifTypeface = "New York"

    /// Every font the system has: its own two, then each installed family by name.
    static let typefaces: [String] = {
        let own = [systemTypeface, serifTypeface]
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        return own + families
            .filter { !$0.hasPrefix(".") && !own.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    enum Weight: String, Codable, CaseIterable, Sendable {
        case light, regular, medium, semibold, bold

        var title: String {
            switch self {
            case .light: String(localized: "fontWeight.light", defaultValue: "Light", comment: "A font weight")
            case .regular: String(localized: "Regular")
            case .medium: String(localized: "Medium")
            case .semibold: String(localized: "Semibold")
            case .bold: String(localized: "Bold")
            }
        }
    }

    enum Resolution: Int, Codable, CaseIterable, Sendable {
        case hd = 720, fullHD = 1080, qhd = 1440, uhd = 2160

        var title: String {
            switch self {
            case .hd: "720p HD"
            case .fullHD: "1080p Full HD"
            case .qhd: "1440p QHD"
            case .uhd: "2160p 4K UHD"
            }
        }

        var shortTitle: String { self == .uhd ? "4K" : "\(rawValue)p" }
    }

    enum Aspect: String, Codable, CaseIterable, Sendable {
        case widescreen, standard, square, vertical

        var ratio: CGFloat {
            switch self {
            case .widescreen: 16.0 / 9
            case .standard: 4.0 / 3
            case .square: 1
            case .vertical: 9.0 / 16
            }
        }

        var title: String {
            switch self {
            case .widescreen: String(localized: "16:9 Widescreen")
            case .standard: String(localized: "4:3 Standard")
            case .square: String(localized: "1:1 Square")
            case .vertical: String(localized: "9:16 Vertical")
            }
        }
    }

    enum FrameRate: Int, Codable, CaseIterable, Sendable { case film = 24, video = 30, smooth = 60 }

    enum Format: String, Codable, CaseIterable, Sendable {
        case h264, hevc, proRes, m4v

        var title: String {
            switch self {
            case .h264: "MP4 — H.264"
            case .hevc: "MP4 — HEVC (H.265)"
            case .proRes: "MOV — ProRes 422"
            case .m4v: String(localized: "M4V — Apple Devices")
            }
        }

        var shortTitle: String {
            switch self {
            case .h264: "MP4 H.264"
            case .hevc: "MP4 HEVC"
            case .proRes: "MOV ProRes 422"
            case .m4v: "M4V"
            }
        }

        var fileExtension: String {
            switch self {
            case .h264, .hevc: "mp4"
            case .proRes: "mov"
            case .m4v: "m4v"
            }
        }

        /// The video's megabits a second for 1920×1080 at 30 fps (ProRes's is what Apple publishes for 422).
        var baseMegabits: Double {
            switch self {
            case .h264: 16
            case .hevc: 10
            case .proRes: 147
            case .m4v: 12
            }
        }
    }

    static let black = Color(red: 0, green: 0, blue: 0)
    static let noGraphic: WatermarkSettings = {
        var graphic = WatermarkSettings()
        graphic.style = .graphic
        return graphic
    }()
    static let fontSizeRange = 18.0...96.0
    static let transitionRange = 0.2...2.0
    static let durationRange = 1.0...15.0

    var scaling = Scaling.fit
    var transitionMode = TransitionMode.kenBurns
    var transitionStyle = TransitionStyle.crossDissolve
    var zoom = Zoom.alternate
    var pansTowardFaces = true
    var transitionLength = 0.8
    var slideDuration = 5.0
    var showsTitle = true
    var showsDate = true
    var showsCaption = true
    var alignment = Alignment.center
    var dateStyle = DateStyle.medium
    /// A font family's name, or one of the system's two. Font names aren't translated.
    var typeface = SlideshowSettings.systemTypeface
    var weight = Weight.semibold
    /// The title's size in pixels in a 1080p frame.
    var fontSize = 44.0
    var textColor = Color.white
    /// Around the photo and behind the text.
    var backgroundColor = SlideshowSettings.black
    /// Filling, the text can sit on a box over the photo instead of under it.
    var showsTextBackground = false
    var textBackgroundColor = SlideshowSettings.black
    var roundsTextBackground = false
    /// A PNG or JPEG laid over every frame, placed as a graphic watermark is (relative to the video's frame). Its
    /// `imageName` is the copy in `LogoImages`; nil for no graphic.
    var graphic = SlideshowSettings.noGraphic
    /// The chosen file's own name, for the sidebar.
    var graphicFileName: String?
    var resolution = Resolution.fullHD
    var aspect = Aspect.widescreen
    var frameRate = FrameRate.video
    var format = Format.h264
    var revealsInFinder = true
    var fitsToMusic = false
    var volume = 0.8
    var fadesAudio = true
    var loopsAudio = false

    init() {}

    // Tolerant decoding: missing or unknown values keep their defaults, so saved settings survive new options.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SlideshowSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        func clamped(_ key: CodingKeys, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            min(max(value(key, fallback), range.lowerBound), range.upperBound)
        }
        scaling = value(.scaling, defaults.scaling)
        transitionMode = value(.transitionMode, defaults.transitionMode)
        transitionStyle = value(.transitionStyle, defaults.transitionStyle)
        zoom = value(.zoom, defaults.zoom)
        pansTowardFaces = value(.pansTowardFaces, defaults.pansTowardFaces)
        transitionLength = clamped(.transitionLength, defaults.transitionLength, Self.transitionRange)
        slideDuration = clamped(.slideDuration, defaults.slideDuration, Self.durationRange)
        showsTitle = value(.showsTitle, defaults.showsTitle)
        showsDate = value(.showsDate, defaults.showsDate)
        showsCaption = value(.showsCaption, defaults.showsCaption)
        alignment = value(.alignment, defaults.alignment)
        dateStyle = value(.dateStyle, defaults.dateStyle)
        let family = value(.typeface, defaults.typeface)
        typeface = Self.typefaces.contains(family) ? family : defaults.typeface
        weight = value(.weight, defaults.weight)
        fontSize = clamped(.fontSize, defaults.fontSize, Self.fontSizeRange)
        textColor = value(.textColor, defaults.textColor)
        backgroundColor = value(.backgroundColor, defaults.backgroundColor)
        showsTextBackground = value(.showsTextBackground, defaults.showsTextBackground)
        textBackgroundColor = value(.textBackgroundColor, defaults.textBackgroundColor)
        roundsTextBackground = value(.roundsTextBackground, defaults.roundsTextBackground)
        graphic = value(.graphic, defaults.graphic)
        graphicFileName = try? container.decodeIfPresent(String.self, forKey: .graphicFileName)
        resolution = value(.resolution, defaults.resolution)
        aspect = value(.aspect, defaults.aspect)
        frameRate = value(.frameRate, defaults.frameRate)
        format = value(.format, defaults.format)
        revealsInFinder = value(.revealsInFinder, defaults.revealsInFinder)
        fitsToMusic = value(.fitsToMusic, defaults.fitsToMusic)
        volume = clamped(.volume, defaults.volume, 0...1)
        fadesAudio = value(.fadesAudio, defaults.fadesAudio)
        loopsAudio = value(.loopsAudio, defaults.loopsAudio)
    }

    /// Whether the text sits on a box over the photo: only when filling.
    var overlaysText: Bool { scaling == .fill && showsTextBackground }

    /// "Ken Burns · Alternate", or the standard transition's name.
    var transitionSummary: String {
        guard transitionMode == .kenBurns else { return transitionStyle.title }
        let zoomName = switch zoom {
        case .zoomIn: String(localized: "Zoom In")
        case .zoomOut: String(localized: "Zoom Out")
        case .alternate: String(localized: "Alternate")
        }
        return String(localized: "Ken Burns") + " · " + zoomName
    }

    /// The video's size in pixels: the resolution is the shorter side. Both sides are even, as video encoders want.
    var outputSize: CGSize {
        let short = CGFloat(resolution.rawValue), ratio = aspect.ratio
        func even(_ value: CGFloat) -> CGFloat { (value / 2).rounded() * 2 }
        return ratio >= 1 ? CGSize(width: even(short * ratio), height: short) : CGSize(width: short, height: even(short / ratio))
    }

    /// The video's bits a second: in proportion to its pixels, and more for a higher frame rate.
    var videoBitRate: Double {
        let size = outputSize
        let rate: Double = switch frameRate {
        case .film: 0.85
        case .video: 1
        case .smooth: 1.5
        }
        return format.baseMegabits * 1_000_000 * Double(size.width * size.height) / (1920 * 1080) * rate
    }

    /// About how many bytes a video `seconds` long takes.
    func estimatedBytes(seconds: Double) -> Int64 {
        Int64(videoBitRate * seconds / 8)
    }

    private static let defaultsKey = "SlideshowSettings"

    static func remembered(in defaults: UserDefaults = Defaults.store) -> SlideshowSettings {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(SlideshowSettings.self, from: $0) }
            ?? SlideshowSettings()
    }

    func remember(in defaults: UserDefaults = Defaults.store) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
