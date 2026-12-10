import CoreGraphics
import Foundation

nonisolated extension PhotoAdjustments {
    /// An adjustment applied through a mask: a name, mask components that add, subtract or intersect,
    /// and the sliders applied where the mask is.
    ///
    /// Coordinates are fractions of the photo's frame, before cropping and straightening, with the
    /// origin at the bottom-left (like the crop), so a mask stays on its subject when the crop changes.
    struct LocalAdjustment: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var name = String(localized: "Mask")
        var isEnabled = true
        /// How strongly the adjustment shows, 0…1.
        var amount = 1.0
        var components: [MaskComponent] = []
        var settings = LocalSettings()

        var isActive: Bool { isEnabled && amount > 0 && !components.isEmpty && settings.isActive }

        /// Nothing in it: no shapes, or only brushes that haven't been painted (Delete All Empty Masks).
        var isEmpty: Bool { components.allSatisfy(\.shape.isEmpty) }

        /// Whether it needs the photo's subject found (a Subject or Background shape).
        var usesSubject: Bool { components.contains(where: \.shape.usesSubject) }

        /// What its shapes need found in, or measured from, the photo (RAW-318).
        var needs: MaskNeeds { components.reduce(into: []) { $0.formUnion($1.shape.needs) } }
    }

    /// What a mask's shapes need besides their own settings: the subject, the sky or the depth found in the photo,
    /// or the photo's own pixels (a range mask selects by them).
    struct MaskNeeds: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let subject = MaskNeeds(rawValue: 1 << 0)
        static let sky = MaskNeeds(rawValue: 1 << 1)
        /// The depth map: the file's own when it has one and the mask uses it, or one estimated from the photo.
        static let depth = MaskNeeds(rawValue: 1 << 2)
        /// The photo as it is where masks apply: Color and Luminance Range measure it.
        static let pixels = MaskNeeds(rawValue: 1 << 3)
        /// The file's own depth map, for a Depth Range mask with Use Device Depth on.
        static let deviceDepth = MaskNeeds(rawValue: 1 << 4)
    }

    /// One shape of a mask, and how it combines with the shapes before it.
    struct MaskComponent: Codable, Equatable, Sendable {
        var shape: MaskShape
        var mode = Mode.add
        /// Selects everything but the shape.
        var isInverted = false

        enum Mode: String, Codable, CaseIterable, Sendable {
            case add, subtract, intersect
        }
    }

    enum MaskShape: Codable, Equatable, Sendable {
        case linear(LinearGradient)
        case radial(RadialGradient)
        case brush(BrushMask)
        /// What Vision finds as the photo's subject (every subject it finds).
        case subject(SubjectSelection)
        /// Everything but the subject.
        case background(SubjectSelection)
        /// The sky found in the photo (RAW-318).
        case sky(SubjectSelection)
        /// Colors near the ones sampled from the photo.
        case colorRange(ColorRange)
        /// A range of the photo's luminance.
        case luminanceRange(LuminanceRange)
        /// A range of the photo's depth: near to far.
        case depthRange(DepthRange)

        var title: String {
            switch self {
            case .linear: String(localized: "Linear Gradient")
            case .radial: String(localized: "Radial Gradient")
            case .brush: String(localized: "Brush")
            case .subject: String(localized: "Subject")
            case .background: String(localized: "Background")
            case .sky: String(localized: "Sky")
            case .colorRange: String(localized: "Color Range")
            case .luminanceRange: String(localized: "Luminance Range")
            case .depthRange: String(localized: "Depth Range")
            }
        }

        var isEmpty: Bool {
            if case .brush(let brush) = self { brush.strokes.isEmpty } else { false }
        }

        var isBrush: Bool {
            if case .brush = self { true } else { false }
        }

        var usesSubject: Bool {
            switch self {
            case .subject, .background: true
            default: false
            }
        }

        var needs: MaskNeeds {
            switch self {
            case .linear, .radial, .brush: []
            case .subject, .background: .subject
            case .sky: .sky
            case .colorRange, .luminanceRange: .pixels
            case .depthRange(let range): range.usesDeviceDepth ? [.depth, .deviceDepth] : .depth
            }
        }

        /// A Subject, Background or Sky shape's edge settings.
        var subjectSelection: SubjectSelection? {
            switch self {
            case .subject(let selection), .background(let selection), .sky(let selection): selection
            default: nil
            }
        }

        /// The shape with a Subject, Background or Sky shape's edge settings changed (others as they are).
        func withSubjectSelection(_ change: (inout SubjectSelection) -> Void) -> MaskShape {
            switch self {
            case .subject(var selection):
                change(&selection)
                return .subject(selection)
            case .background(var selection):
                change(&selection)
                return .background(selection)
            case .sky(var selection):
                change(&selection)
                return .sky(selection)
            default:
                return self
            }
        }

        /// Whether it's a Luminance or Depth Range shape, edited on the range bar.
        var isLevelRange: Bool {
            switch self {
            case .luminanceRange, .depthRange: true
            default: false
            }
        }

        /// A Luminance or Depth Range shape's range, once something has been sampled.
        var range: RangeSelection? {
            switch self {
            case .luminanceRange(let luminance): luminance.range
            case .depthRange(let depth): depth.range
            default: nil
            }
        }

        /// Whether a click or drag on the photo samples it (Color, Luminance and Depth Range).
        var samples: Bool {
            switch self {
            case .colorRange, .luminanceRange, .depthRange: true
            default: false
            }
        }
    }

    /// The effect is nothing at `zero` and full at `full`, ramping between along the line joining them.
    struct LinearGradient: Codable, Equatable, Sendable {
        var zero: UnitPoint
        var full: UnitPoint
    }

    /// An ellipse: full effect inside, fading to nothing over `feather` of its radius at the edge.
    struct RadialGradient: Codable, Equatable, Sendable {
        var center: UnitPoint
        /// Half the ellipse's width and height before it is turned, as fractions of the frame.
        var radiusX: Double
        var radiusY: Double
        /// Degrees, counterclockwise.
        var angle = 0.0
        /// 0…1: how far inward from the edge the fade reaches.
        var feather = 0.5
    }

    /// How a Subject or Background mask's edge follows what Vision found.
    struct SubjectSelection: Codable, Hashable, Sendable {
        /// 0…1: how soft the edge is.
        var feather = 0.25
        /// -1…1: shrinks (negative) or grows the selection before it is feathered.
        var edge = 0.0
    }

    /// A Color Range mask: the colors sampled from the photo, and how far around them it reaches.
    struct ColorRange: Codable, Hashable, Sendable {
        /// What was sampled, the first click (or drag) first; ⇧ adds up to `maximumSamples`. Empty selects nothing.
        var samples: [ColorSample] = []
        /// 0…1 (the Refine slider's 0…100): narrows (lower) or widens the range of colors selected.
        var refine = 0.5

        static let maximumSamples = 5
    }

    /// One click or drag of the Color Range eyedropper, in CIELAB (D65): the sampled area's average color, and how
    /// far its colors spread around it (ΔE; 0 for a single pixel), so a drag over varied colors takes them all in.
    struct ColorSample: Codable, Hashable, Sendable {
        /// 0…100.
        var lightness: Double
        var a: Double
        var b: Double
        var spread = 0.0
    }

    /// The part of a 0…1 scale (luminance, or depth from near to far) a Luminance or Depth Range mask selects: all
    /// of it from `lowerFull` to `upperFull`, falling off smoothly to nothing at `lower` and `upper`. The range bar's
    /// outer handles set the full range, the triangles below it the falloff, as Lightroom's do.
    struct RangeSelection: Codable, Hashable, Sendable {
        var lower = 0.0
        var lowerFull = 0.0
        var upperFull = 1.0
        var upper = 1.0

        /// Everything.
        static let all = RangeSelection()

        /// In order, inside 0…1: `lower ≤ lowerFull ≤ upperFull ≤ upper`.
        var normalized: RangeSelection {
            var result = self
            result.lowerFull = lowerFull.clamped(to: 0...1)
            result.upperFull = upperFull.clamped(to: result.lowerFull...1)
            result.lower = lower.clamped(to: 0...result.lowerFull)
            result.upper = upper.clamped(to: result.upperFull...1)
            return result
        }

        /// How much of a value of `level` (0…1) is selected, 0…1. Matches the renderer's kernel.
        func weight(_ level: Double) -> Double {
            func smooth(_ t: Double) -> Double { let t = t.clamped(to: 0...1); return t * t * (3 - 2 * t) }
            let range = normalized
            if level < range.lowerFull {
                return range.lowerFull - range.lower <= 1e-6 ? 0 : smooth((level - range.lower) / (range.lowerFull - range.lower))
            }
            if level > range.upperFull {
                return range.upper - range.upperFull <= 1e-6 ? 0 : smooth((range.upper - level) / (range.upper - range.upperFull))
            }
            return 1
        }

        /// The range around sampled values (`low`…`high`, the middle of a drag's values, or one pixel's twice):
        /// all of them, widening by `margin` for a single value, falling off over `falloff` either side.
        static func sampled(low: Double, high: Double, margin: Double = 0.05, falloff: Double = 0.15) -> RangeSelection {
            let low = low.clamped(to: 0...1), high = max(low, high.clamped(to: 0...1))
            let widen = max(0, margin - (high - low) / 2)
            let full = (low - widen).clamped(to: 0...1)...(high + widen).clamped(to: 0...1)
            return RangeSelection(lower: max(0, full.lowerBound - falloff), lowerFull: full.lowerBound,
                                  upperFull: full.upperBound, upper: min(1, full.upperBound + falloff))
        }
    }

    /// A Luminance Range mask: a range of the photo's luminance, 0 black to 1 white. Nothing until sampled.
    struct LuminanceRange: Codable, Hashable, Sendable {
        var range: RangeSelection?
    }

    /// A Depth Range mask: a range of the photo's depth, 0 nearest to 1 farthest. Nothing until sampled.
    struct DepthRange: Codable, Hashable, Sendable {
        var range: RangeSelection?
        /// Use the depth map the camera saved in the file (Use Device Depth) when it has one; otherwise, or off, the
        /// depth estimated from the photo.
        var usesDeviceDepth = true
    }

    /// Painted strokes, in order; an erasing stroke takes away what the strokes before it painted.
    struct BrushMask: Codable, Hashable, Sendable {
        var strokes: [BrushStroke] = []
    }

    /// One drag of the brush: the dabs follow `points`, each a soft disc with this stroke's settings.
    struct BrushStroke: Codable, Hashable, Sendable {
        var points: [UnitPoint]
        /// The brush's radius as a fraction of the frame's long edge, so it covers the same part of the
        /// photo at any size.
        var size: Double
        /// 0…1: how far in from the edge the softening reaches.
        var feather: Double
        /// 0…1: how much each dab adds, so going back over a spot builds it up.
        var flow: Double
        /// 0…1: the most the stroke reaches, however often it goes over a spot.
        var density: Double
        var isErasing = false
    }

    struct UnitPoint: Codable, Hashable, Sendable {
        var x: Double
        var y: Double
    }

    /// What a mask applies: the Develop panel's own sections (RAW-193), less the ones that only make sense for
    /// the whole photo (Profile, Calibration, Lens, Transform, Vignette, Crop), and a white balance shift
    /// relative to the photo's.
    struct LocalSettings: Codable, Equatable, Sendable {
        /// Warmer (positive) or cooler, -1…1.
        var temperature = 0.0
        /// Magenta (positive) or green, -1…1.
        var tint = 0.0
        /// The White Balance section's switch: off leaves the shift set but unused.
        var isWhiteBalanceEnabled = true
        var light = Light()
        var presence = Presence()
        var color = ColorGrading()
        var blackAndWhite = BlackAndWhite()
        var curves = Curves()
        var levels = Levels()
        var definition = Definition()
        var selectiveColor = SelectiveColor()
        var noiseReduction = NoiseReduction()
        var sharpen = Sharpen()
        var effects = Effects()

        var isActive: Bool { self != LocalSettings() }

        // Lightroom's local correction sliders (and masks saved before RAW-193), by name.

        /// Stops, -5…5.
        var exposure: Double {
            get { light.exposure }
            set { light.exposure = newValue }
        }
        var contrast: Double {
            get { light.contrast }
            set { light.contrast = newValue }
        }
        var highlights: Double {
            get { light.highlights }
            set { light.highlights = newValue }
        }
        var shadows: Double {
            get { light.shadows }
            set { light.shadows = newValue }
        }
        var whites: Double {
            get { light.whites }
            set { light.whites = newValue }
        }
        /// Positive lifts the blacks: the Black Point slider the other way round.
        var blacks: Double {
            get { -light.blackPoint }
            set { light.blackPoint = -newValue }
        }
        var saturation: Double {
            get { presence.saturation }
            set { presence.saturation = newValue }
        }
        var clarity: Double {
            get { presence.clarity }
            set { presence.clarity = newValue }
        }
        var texture: Double {
            get { presence.texture }
            set { presence.texture = newValue }
        }
        var dehaze: Double {
            get { presence.dehaze }
            set { presence.dehaze = newValue }
        }

        /// The sections as photo settings, for the Develop panel's controls and the pipeline's renderers.
        /// The white balance shift travels in `whiteBalance.temperature` and `tint`, as -1…1, not kelvin.
        var adjustments: PhotoAdjustments {
            var adjustments = PhotoAdjustments()
            adjustments.whiteBalance.isEnabled = isWhiteBalanceEnabled
            adjustments.whiteBalance.temperature = temperature == 0 ? nil : temperature
            adjustments.whiteBalance.tint = tint == 0 ? nil : tint
            adjustments.light = light
            adjustments.presence = presence
            adjustments.color = color
            adjustments.blackAndWhite = blackAndWhite
            adjustments.curves = curves
            adjustments.levels = levels
            adjustments.definition = definition
            adjustments.selectiveColor = selectiveColor
            adjustments.noiseReduction = noiseReduction
            adjustments.sharpen = sharpen
            adjustments.effects = effects
            return adjustments
        }

        init() {}

        /// The mask's sections from settings edited in the Develop panel's controls (see `adjustments`).
        init(_ adjustments: PhotoAdjustments) {
            let whiteBalance = adjustments.whiteBalance
            isWhiteBalanceEnabled = whiteBalance.isEnabled
            temperature = whiteBalance.temperature ?? 0
            tint = whiteBalance.tint ?? 0
            light = adjustments.light
            presence = adjustments.presence
            color = adjustments.color
            blackAndWhite = adjustments.blackAndWhite
            curves = adjustments.curves
            levels = adjustments.levels
            definition = adjustments.definition
            selectiveColor = adjustments.selectiveColor
            noiseReduction = adjustments.noiseReduction
            sharpen = adjustments.sharpen
            effects = adjustments.effects
        }
    }
}

nonisolated extension PhotoAdjustments.LocalAdjustment {
    // MARK: Refining a Subject or Background mask

    /// Whether the component at `index` refines the mask rather than shaping it: on a Subject or Background
    /// mask, the brush only adds to or takes away from what was found.
    func isRefinement(_ index: Int) -> Bool {
        usesSubject && components[index].shape.isBrush
    }

    /// Starts a brush stroke refining a Subject or Background mask: painting adds to the selection, erasing
    /// (`stroke.isErasing`) takes away. The stroke goes into an adding brush and, erasing, into a subtracting
    /// one (or the other way round), so wherever strokes cross, the latest wins.
    mutating func beginRefinement(_ stroke: PhotoAdjustments.BrushStroke) {
        let adding = refinementIndex(.add), subtracting = refinementIndex(.subtract)
        var paint = stroke, erase = stroke
        paint.isErasing = false
        erase.isErasing = true
        append(stroke.isErasing ? erase : paint, to: adding)
        append(stroke.isErasing ? paint : erase, to: subtracting)
    }

    /// Continues the refining stroke begun last.
    mutating func extendRefinement(to point: PhotoAdjustments.UnitPoint) {
        for index in components.indices where isRefinement(index) {
            guard case .brush(var brush) = components[index].shape, !brush.strokes.isEmpty else { continue }
            brush.strokes[brush.strokes.count - 1].points.append(point)
            components[index].shape = .brush(brush)
        }
    }

    /// Inverts the mask's shapes (Invert). A Subject or Background mask's refining brush isn't inverted: it
    /// still adds to and takes away from the inverted selection.
    mutating func setInverted(_ isInverted: Bool) {
        for index in components.indices where !isRefinement(index) { components[index].isInverted = isInverted }
    }

    /// The refining brush that adds (or subtracts), made the first time it's needed.
    private mutating func refinementIndex(_ mode: PhotoAdjustments.MaskComponent.Mode) -> Int {
        if let index = components.indices.first(where: { isRefinement($0) && components[$0].mode == mode }) { return index }
        components.append(.init(shape: .brush(.init()), mode: mode))
        return components.count - 1
    }

    private mutating func append(_ stroke: PhotoAdjustments.BrushStroke, to index: Int) {
        guard case .brush(var brush) = components[index].shape else { return }
        brush.strokes.append(stroke)
        components[index].shape = .brush(brush)
    }

    // MARK: Decoding


    private enum CodingKeys: String, CodingKey { case id, name, isEnabled, amount, components, settings }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? id
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? name
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? isEnabled
        amount = try container.decodeIfPresent(Double.self, forKey: .amount) ?? amount
        // A shape this version doesn't know (from a later one) is left out rather than losing the photo's settings.
        components = try container.decodeIfPresent([Lossy<PhotoAdjustments.MaskComponent>].self, forKey: .components)?
            .compactMap(\.value) ?? components
        settings = try container.decodeIfPresent(PhotoAdjustments.LocalSettings.self, forKey: .settings) ?? settings
    }
}

/// A value that decodes as nil instead of failing.
private nonisolated struct Lossy<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

nonisolated extension PhotoAdjustments.LocalSettings {
    private enum CodingKeys: String, CodingKey {
        case temperature, tint, isWhiteBalanceEnabled = "whiteBalanceEnabled", light, presence, color, blackAndWhite, curves, levels, definition, selectiveColor, noiseReduction, sharpen, effects
    }

    /// The flat sliders masks had before RAW-193.
    private enum LegacyKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, whites, blacks, saturation, clarity, texture, dehaze
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? temperature
        tint = try container.decodeIfPresent(Double.self, forKey: .tint) ?? tint
        isWhiteBalanceEnabled = try container.decodeIfPresent(Bool.self, forKey: .isWhiteBalanceEnabled) ?? isWhiteBalanceEnabled
        light = try container.decodeIfPresent(PhotoAdjustments.Light.self, forKey: .light) ?? light
        presence = try container.decodeIfPresent(PhotoAdjustments.Presence.self, forKey: .presence) ?? presence
        color = try container.decodeIfPresent(PhotoAdjustments.ColorGrading.self, forKey: .color) ?? color
        blackAndWhite = try container.decodeIfPresent(PhotoAdjustments.BlackAndWhite.self, forKey: .blackAndWhite) ?? blackAndWhite
        curves = try container.decodeIfPresent(PhotoAdjustments.Curves.self, forKey: .curves) ?? curves
        levels = try container.decodeIfPresent(PhotoAdjustments.Levels.self, forKey: .levels) ?? levels
        definition = try container.decodeIfPresent(PhotoAdjustments.Definition.self, forKey: .definition) ?? definition
        selectiveColor = try container.decodeIfPresent(PhotoAdjustments.SelectiveColor.self, forKey: .selectiveColor) ?? selectiveColor
        noiseReduction = try container.decodeIfPresent(PhotoAdjustments.NoiseReduction.self, forKey: .noiseReduction) ?? noiseReduction
        sharpen = try container.decodeIfPresent(PhotoAdjustments.Sharpen.self, forKey: .sharpen) ?? sharpen
        effects = try container.decodeIfPresent(PhotoAdjustments.Effects.self, forKey: .effects) ?? effects

        // A mask saved before RAW-193: its sliders, into the sections they now belong to.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let paths: [(LegacyKeys, WritableKeyPath<Self, Double>)] = [
            (.exposure, \.exposure), (.contrast, \.contrast), (.highlights, \.highlights), (.shadows, \.shadows), (.whites, \.whites),
            (.blacks, \.blacks), (.saturation, \.saturation), (.clarity, \.clarity), (.texture, \.texture), (.dehaze, \.dehaze),
        ]
        for (key, path) in paths {
            if let value = try legacy.decodeIfPresent(Double.self, forKey: key) { self[keyPath: path] = value }
        }
        // Their Shadows predates RAW-230, so it keeps the original process.
        if try legacy.decodeIfPresent(Double.self, forKey: .shadows) ?? 0 != 0 { light.shadowsProcess = .highlightShadowFilter }
    }

    /// Only what differs from the defaults, so an untouched section adds nothing to the catalog.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        func encode<Value: Encodable & Equatable>(_ path: KeyPath<Self, Value>, _ key: CodingKeys) throws {
            if self[keyPath: path] != defaults[keyPath: path] { try container.encode(self[keyPath: path], forKey: key) }
        }
        try encode(\.temperature, .temperature)
        try encode(\.tint, .tint)
        try encode(\.isWhiteBalanceEnabled, .isWhiteBalanceEnabled)
        try encode(\.light, .light)
        try encode(\.presence, .presence)
        try encode(\.color, .color)
        try encode(\.blackAndWhite, .blackAndWhite)
        try encode(\.curves, .curves)
        try encode(\.levels, .levels)
        try encode(\.definition, .definition)
        try encode(\.selectiveColor, .selectiveColor)
        try encode(\.noiseReduction, .noiseReduction)
        try encode(\.sharpen, .sharpen)
        try encode(\.effects, .effects)
    }
}
