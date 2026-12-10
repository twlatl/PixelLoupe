import CoreGraphics
import Foundation

/// What Develop's Histogram / Vectorscope panel shows, chosen from its right-click menu (like
/// Lightroom Classic's). Remembered across launches.
nonisolated struct HistogramSettings: Codable, Equatable, Sendable {
    /// The clipping triangles in the histogram's top corners.
    var showsClippingIndicators = true
    /// Hovering a triangle previews its clipping on the photo.
    var showsClippingOnIndicatorHover = true
    /// The shooting settings and photo source under the histogram, and the color under the pointer.
    var showsInfo = true
    /// Which values the color under the pointer is given in (Lightroom's Show RGB / Show Lab Color Values).
    var colorValues = ColorValues.rgb
    /// RGB values as percentages (Lightroom's default) rather than 0–255.
    var showsValuesAsPercentages = true
    var showsHistogram = true
    var showsVectorscope = true
    /// The color space the vectorscope plots in (the pop-up in its corner), and RGB values are given in.
    var vectorscopeColorSpace = VectorscopeColorSpace.sRGB

    enum ColorValues: String, Codable, Sendable {
        case rgb, lab
    }

    init() {}

    /// Settings saved by an older build may lack newer keys; those keep their defaults.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HistogramSettings()
        showsClippingIndicators = try container.decodeIfPresent(Bool.self, forKey: .showsClippingIndicators) ?? defaults.showsClippingIndicators
        showsClippingOnIndicatorHover = try container.decodeIfPresent(Bool.self, forKey: .showsClippingOnIndicatorHover) ?? defaults.showsClippingOnIndicatorHover
        showsInfo = try container.decodeIfPresent(Bool.self, forKey: .showsInfo) ?? defaults.showsInfo
        colorValues = (try? container.decodeIfPresent(ColorValues.self, forKey: .colorValues)) ?? defaults.colorValues
        showsValuesAsPercentages = try container.decodeIfPresent(Bool.self, forKey: .showsValuesAsPercentages) ?? defaults.showsValuesAsPercentages
        showsHistogram = try container.decodeIfPresent(Bool.self, forKey: .showsHistogram) ?? defaults.showsHistogram
        showsVectorscope = try container.decodeIfPresent(Bool.self, forKey: .showsVectorscope) ?? defaults.showsVectorscope
        vectorscopeColorSpace = (try? container.decodeIfPresent(VectorscopeColorSpace.self, forKey: .vectorscopeColorSpace)) ?? defaults.vectorscopeColorSpace
        // At least one of the two plots is always shown, so there's something to right-click.
        if !showsHistogram && !showsVectorscope { showsHistogram = true }
    }

    private static let defaultsKey = "HistogramSettings"

    static func load(from defaults: UserDefaults = Defaults.store) -> HistogramSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(HistogramSettings.self, from: data) else { return HistogramSettings() }
        return settings
    }

    func save(to defaults: UserDefaults = Defaults.store) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }
}

/// The color spaces the vectorscope can plot in, as Lightroom Classic offers them.
nonisolated enum VectorscopeColorSpace: String, CaseIterable, Codable, Sendable {
    case sRGB, adobeRGB, displayP3, rec2020, proPhoto

    var title: String {
        switch self {
        case .sRGB: String(localized: "sRGB")
        case .adobeRGB: String(localized: "Adobe RGB (1998)")
        case .displayP3: String(localized: "Display P3")
        case .rec2020: String(localized: "Rec. 2020")
        case .proPhoto: String(localized: "ProPhoto")
        }
    }

    /// The space's encoded (gamma) values. Extended where Core Graphics has an extended form, so
    /// colors outside the space keep their negative or over-1 values instead of piling up on its edge.
    var colorSpace: CGColorSpace {
        let name = switch self {
        case .sRGB: CGColorSpace.extendedSRGB
        case .adobeRGB: CGColorSpace.adobeRGB1998
        case .displayP3: CGColorSpace.extendedDisplayP3
        case .rec2020: CGColorSpace.extendedITUR_2020
        case .proPhoto: CGColorSpace.rommrgb
        }
        return CGColorSpace(name: name)!
    }

    /// The space itself (not extended), to tag 8-bit images of its values with.
    var imageColorSpace: CGColorSpace {
        let name = switch self {
        case .sRGB: CGColorSpace.sRGB
        case .adobeRGB: CGColorSpace.adobeRGB1998
        case .displayP3: CGColorSpace.displayP3
        case .rec2020: CGColorSpace.itur_2020
        case .proPhoto: CGColorSpace.rommrgb
        }
        return CGColorSpace(name: name)!
    }

    /// How much red and blue contribute to luminance (the Y row of the space's RGB → XYZ matrix);
    /// green is the rest. Used to split colors into luma and chroma (Y′CbCr) for the plot.
    var lumaCoefficients: (red: Double, blue: Double) {
        switch self {
        case .sRGB: (0.2126, 0.0722)
        case .adobeRGB: (0.2974, 0.0753)
        case .displayP3: (0.2290, 0.0793)
        case .rec2020: (0.2627, 0.0593)
        case .proPhoto: (0.2880, 0.0001)
        }
    }
}
