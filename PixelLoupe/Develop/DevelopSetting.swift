import Foundation

/// One setting Copy Settings and Sync Settings can carry from one photo to others, as listed (with
/// a checkbox each) in Lightroom's Copy Settings dialog.
nonisolated enum DevelopSetting: String, CaseIterable, Codable, Sendable {
    case whiteBalance
    case exposure, contrast, highlights, shadows, whites, blacks, brilliance, brightness
    case texture, clarity, dehaze, vibrance, saturation
    case hdr
    case toneCurve, levels, definition
    case colorMixer, colorGrading
    case blackAndWhite
    case sharpening, noiseReduction, denoise
    case lensCorrections, transform
    case vignette, grain
    case portraitLighting, rimLight
    case profile, calibration
    case redEye, spotRemoval, blemishRemoval, masking, crop

    var title: String {
        switch self {
        case .whiteBalance: String(localized: "White Balance")
        case .exposure: String(localized: "Exposure")
        case .contrast: String(localized: "Contrast")
        case .highlights: String(localized: "Highlights")
        case .shadows: String(localized: "Shadows")
        case .whites: String(localized: "Whites")
        case .blacks: String(localized: "Blacks")
        case .brilliance: String(localized: "Brilliance")
        case .brightness: String(localized: "Brightness")
        case .texture: String(localized: "Texture")
        case .clarity: String(localized: "Clarity")
        case .dehaze: String(localized: "Dehaze")
        case .vibrance: String(localized: "Vibrance")
        case .saturation: String(localized: "Saturation")
        case .hdr: String(localized: "HDR")
        case .toneCurve: String(localized: "Tone Curve")
        case .levels: String(localized: "Levels")
        case .definition: String(localized: "Definition")
        case .colorMixer: String(localized: "Color Mixer")
        case .colorGrading: String(localized: "Color Grading")
        case .blackAndWhite: String(localized: "Black & White")
        case .sharpening: String(localized: "Sharpening")
        case .noiseReduction: String(localized: "Noise Reduction")
        case .denoise: String(localized: "Denoise")
        case .lensCorrections: String(localized: "Lens Corrections")
        case .transform: String(localized: "Transform")
        case .vignette: String(localized: "Vignette")
        case .grain: String(localized: "Grain")
        case .portraitLighting: String(localized: "Portrait Lighting")
        case .rimLight: String(localized: "Rim Light")
        case .profile: String(localized: "Profile")
        case .calibration: String(localized: "Calibration")
        case .redEye: String(localized: "Red Eye")
        case .spotRemoval: String(localized: "Spot Removal")
        case .blemishRemoval: String(localized: "Blemish Removal")
        case .masking: String(localized: "Masking")
        case .crop: String(localized: "Crop & Straighten")
        }
    }

    /// The dialog's groups. A group of one is a single checkbox; larger groups have a checkbox for the
    /// group and one for each setting in it.
    struct Group: Identifiable, Sendable {
        var title: String
        var settings: [DevelopSetting]
        var id: String { title }
    }

    static let groups: [Group] = [
        Group(title: String(localized: "White Balance"), settings: [.whiteBalance]),
        Group(title: String(localized: "Basic Tone"), settings: [.exposure, .contrast, .highlights, .shadows, .whites, .blacks, .brilliance, .brightness]),
        Group(title: String(localized: "Presence"), settings: [.texture, .clarity, .dehaze, .vibrance, .saturation]),
        Group(title: String(localized: "HDR"), settings: [.hdr]),
        Group(title: String(localized: "Tone"), settings: [.toneCurve, .levels, .definition]),
        Group(title: String(localized: "Color"), settings: [.colorMixer, .colorGrading]),
        Group(title: String(localized: "Black & White"), settings: [.blackAndWhite]),
        Group(title: String(localized: "Detail"), settings: [.sharpening, .noiseReduction, .denoise]),
        Group(title: String(localized: "Lens Corrections"), settings: [.lensCorrections]),
        Group(title: String(localized: "Transform"), settings: [.transform]),
        Group(title: String(localized: "Effects"), settings: [.vignette, .grain]),
        Group(title: String(localized: "Portrait Lighting"), settings: [.portraitLighting]),
        Group(title: String(localized: "Rim Light"), settings: [.rimLight]),
        Group(title: String(localized: "Profile"), settings: [.profile]),
        Group(title: String(localized: "Calibration"), settings: [.calibration]),
        Group(title: String(localized: "Red Eye"), settings: [.redEye]),
        Group(title: String(localized: "Spot Removal"), settings: [.spotRemoval]),
        Group(title: String(localized: "Blemish Removal"), settings: [.blemishRemoval]),
        Group(title: String(localized: "Masking"), settings: [.masking]),
        Group(title: String(localized: "Crop & Straighten"), settings: [.crop]),
    ]

    /// Checked when the dialog opens: everything but what's placed on one photo (red eye, spots,
    /// blemishes, masks and the crop), as in Lightroom.
    static let defaultSelection: Set<DevelopSetting> = Set(allCases).subtracting([.redEye, .spotRemoval, .blemishRemoval, .masking, .crop])

    /// `target` with the `settings` taken from `source`. A section's on/off switch comes along with
    /// any of its settings.
    static func apply(_ settings: Set<DevelopSetting>, from source: PhotoAdjustments, to target: PhotoAdjustments) -> PhotoAdjustments {
        var result = target
        func copy<Value>(_ keyPath: WritableKeyPath<PhotoAdjustments, Value>) {
            result[keyPath: keyPath] = source[keyPath: keyPath]
        }
        for setting in settings {
            switch setting {
            case .whiteBalance: copy(\.whiteBalance)
            case .exposure: copy(\.light.exposure)
            case .contrast: copy(\.light.contrast)
            case .highlights: copy(\.light.highlights)
            case .shadows: copy(\.light.shadows); copy(\.light.shadowsProcess)
            case .whites: copy(\.light.whites)
            case .blacks: copy(\.light.blackPoint)
            case .brilliance: copy(\.light.brilliance)
            case .brightness: copy(\.light.brightness)
            case .texture: copy(\.presence.texture)
            case .clarity: copy(\.presence.clarity)
            case .dehaze: copy(\.presence.dehaze)
            case .vibrance: copy(\.presence.vibrance)
            case .saturation: copy(\.presence.saturation)
            case .hdr: copy(\.hdr)
            case .toneCurve: copy(\.curves)
            case .levels: copy(\.levels)
            case .definition: copy(\.definition)
            case .colorMixer: copy(\.selectiveColor)
            case .colorGrading: copy(\.color)
            case .blackAndWhite: copy(\.blackAndWhite)
            case .sharpening: copy(\.sharpen)
            case .noiseReduction: copy(\.noiseReduction)
            case .denoise: copy(\.denoise)
            case .lensCorrections: copy(\.lens)
            case .transform: copy(\.transform)
            case .vignette: copy(\.vignette)
            case .grain: copy(\.effects)
            case .portraitLighting: copy(\.portraitLighting)
            case .rimLight: copy(\.rimLight)
            case .profile: copy(\.profile)
            case .calibration: copy(\.calibration)
            case .redEye:
                copy(\.redEye)
                copy(\.redEyes)
            case .spotRemoval: copy(\.spots)
            case .blemishRemoval:
                // The blemishes put back are the photo's own: they aren't carried, and the target keeps its own.
                let excluded = target.blemishRemoval.excluded
                copy(\.blemishRemoval)
                result.blemishRemoval.excluded = excluded
            case .masking: copy(\.masks)
            case .crop:
                copy(\.crop)
                copy(\.orientation)
            }
        }
        if !settings.isDisjoint(with: groups[1].settings) { copy(\.light.isEnabled) }
        if !settings.isDisjoint(with: groups[2].settings) { copy(\.presence.isEnabled) }
        return result
    }
}

nonisolated extension PhotoAdjustments {
    /// Lightroom's Delete All Empty Masks: masks with nothing in them (every component removed, or a
    /// brush never painted).
    var hasEmptyMasks: Bool { masks.contains(where: \.isEmpty) }

    mutating func deleteEmptyMasks() {
        masks.removeAll(where: \.isEmpty)
    }

    /// Convert to Black & White: the Black & White section's Auto, as in the panel.
    static let autoBlackAndWhite = BlackAndWhite(isEnabled: true, tone: 0.2)
}
