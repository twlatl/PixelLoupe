import Foundation

/// The parts of the settings a preset can hold, as Lightroom's New Develop Preset dialog lists them.
nonisolated enum PresetSection: String, CaseIterable, Codable, Sendable {
    case whiteBalance, basicTone, presence, toneCurve, colorMixer, colorGrading, blackAndWhite, detail, effects, lens, transform,
         calibration, profile, portraitLighting, rimLight, hdr, blemishRemoval

    var title: String {
        switch self {
        case .whiteBalance: String(localized: "White Balance")
        case .basicTone: String(localized: "Basic Tone")
        case .presence: String(localized: "Presence")
        case .toneCurve: String(localized: "Tone Curve")
        case .colorMixer: String(localized: "Color Mixer")
        case .colorGrading: String(localized: "Color Grading")
        case .blackAndWhite: String(localized: "Black & White")
        case .detail: String(localized: "Detail (Sharpening, Noise Reduction and Denoise)")
        case .effects: String(localized: "Effects (Vignette and Grain)")
        case .lens: String(localized: "Lens Corrections")
        case .transform: String(localized: "Transform")
        case .calibration: String(localized: "Calibration")
        case .profile: String(localized: "Profile")
        case .portraitLighting: String(localized: "Portrait Lighting")
        case .rimLight: String(localized: "Rim Light")
        case .hdr: String(localized: "HDR")
        case .blemishRemoval: String(localized: "Blemish Removal")
        }
    }

    /// Whether New Preset starts with it checked. Blemish Removal starts unchecked, as in Copy Settings and Sync: it's
    /// usually wanted on some portraits, not on every photo a preset is used on. So does HDR: a look shouldn't switch the
    /// photos it's used on into or out of it.
    var isCheckedByDefault: Bool { self != .blemishRemoval && self != .hdr }

    /// The sections written into an exported file's develop settings: all but Blemish Removal, which has no Lightroom
    /// equivalent and is meant for PixelLoupe's presets only (RAW-314).
    static let exported = Set(allCases).subtracting([.blemishRemoval])

    /// The Lightroom settings each section writes, so an existing preset's sections can be told from its keys.
    static func sections(of keys: Set<String>) -> Set<PresetSection> {
        Set(allCases.filter { section in
            let sample = PresetWriter.settings(for: PhotoAdjustments(), sections: [section]).keys
            return !keys.isDisjoint(with: sample)
        })
    }
}

/// Rim Light in a preset. Lightroom has nothing like it, so it's PixelLoupe's own setting, written as one attribute
/// holding its settings as JSON. Lightroom ignores it; PixelLoupe reads it back (``DevelopPreset/applied(to:isRaw:cameraModel:iso:profiles:)``).
nonisolated enum RimLightPreset {
    static let key = "PixelLoupeRimLight"

    static func text(_ rimLight: PhotoAdjustments.RimLight) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(rimLight)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func rimLight(_ text: String?) -> PhotoAdjustments.RimLight? {
        text.flatMap { try? JSONDecoder().decode(PhotoAdjustments.RimLight.self, from: Data($0.utf8)) }
    }
}

/// AI Denoise in a preset (RAW-316): Lightroom keeps Denoise out of its develop settings (it makes a new DNG), so
/// it's PixelLoupe's own setting, written with the Detail section as JSON like ``RimLightPreset``.
nonisolated enum DenoisePreset {
    static let key = "PixelLoupeDenoise"

    static func text(_ denoise: PhotoAdjustments.Denoise) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(denoise)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func denoise(_ text: String?) -> PhotoAdjustments.Denoise? {
        text.flatMap { try? JSONDecoder().decode(PhotoAdjustments.Denoise.self, from: Data($0.utf8)) }
    }
}

/// Portrait Lighting in a preset (RAW-214): PixelLoupe's own setting, written as JSON like ``RimLightPreset``.
nonisolated enum PortraitLightingPreset {
    static let key = "PixelLoupePortraitLighting"

    static func text(_ portraitLighting: PhotoAdjustments.PortraitLighting) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(portraitLighting)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func portraitLighting(_ text: String?) -> PhotoAdjustments.PortraitLighting? {
        text.flatMap { try? JSONDecoder().decode(PhotoAdjustments.PortraitLighting.self, from: Data($0.utf8)) }
    }
}

/// Blemish Removal in a preset (RAW-314): PixelLoupe's own setting, written as JSON like ``RimLightPreset``. Only the
/// switch and the sliders are carried; the marks put back belong to their photo, so they're never written, and a photo
/// the preset is applied to keeps its own.
nonisolated enum BlemishRemovalPreset {
    static let key = "PixelLoupeBlemishRemoval"

    static func text(_ blemishRemoval: PhotoAdjustments.BlemishRemoval) -> String? {
        var carried = blemishRemoval
        carried.excluded = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(carried)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// `text`'s settings applied over `current`, keeping `current`'s marks put back.
    static func applied(_ text: String?, to current: PhotoAdjustments.BlemishRemoval) -> PhotoAdjustments.BlemishRemoval? {
        guard var setting = text.flatMap({ try? JSONDecoder().decode(PhotoAdjustments.BlemishRemoval.self, from: Data($0.utf8)) }) else { return nil }
        setting.excluded = current.excluded
        return setting
    }
}

/// Tone curves with points above SDR white, made on a photo edited in HDR (RAW-350). How Lightroom stores those isn't
/// known, so its own curve settings get the points up to white, and PixelLoupe reads the whole curves from this, as JSON
/// like ``RimLightPreset``.
nonisolated enum HDRCurvesPreset {
    static let key = "PixelLoupeHDRToneCurve"

    static func text(_ curves: PhotoAdjustments.Curves) -> String? {
        guard PhotoAdjustments.CurveChannel.allCases.contains(where: { curves[$0].points.contains { $0.x > 1 || $0.y > 1 } }) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(curves)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func curves(_ text: String?) -> PhotoAdjustments.Curves? {
        text.flatMap { try? JSONDecoder().decode(PhotoAdjustments.Curves.self, from: Data($0.utf8)) }
    }
}

/// Writes PixelLoupe settings as a Lightroom / Camera Raw preset (`.xmp`): the inverse of the import's
/// mapping (``LightroomDevelopMapper`` with ``LightroomScales``), so a preset made here applies the same
/// in PixelLoupe and opens in Lightroom. Settings Lightroom has no equivalent for (Brilliance,
/// Brightness, Levels, Definition…) aren't written.
nonisolated enum PresetWriter {
    /// A Lightroom setting value: a number, text, a curve (points in 0…255), or a profile reference.
    enum Value: Equatable {
        case number(Double)
        case text(String)
        case curve([(Double, Double)])
        case look(name: String, amount: Double, uuid: String?)

        static func == (a: Value, b: Value) -> Bool {
            switch (a, b) {
            case let (.number(x), .number(y)): x == y
            case let (.text(x), .text(y)): x == y
            case let (.curve(x), .curve(y)): x.count == y.count && zip(x, y).allSatisfy { $0 == $1 }
            case let (.look(n1, a1, u1), .look(n2, a2, u2)): n1 == n2 && a1 == a2 && u1 == u2
            default: false
            }
        }
    }

    // MARK: - Settings

    /// The Lightroom settings for `sections` of `adjustments`. Every key of a section is written, at its
    /// default when PixelLoupe's is, so applying the preset resets what it covers (as Lightroom's do).
    static func settings(for adjustments: PhotoAdjustments, sections: Set<PresetSection>, profiles: AdobeProfileLibrary = .shared)
        -> [String: Value] {
        var out: [String: Value] = [:]
        func number(_ key: String, _ value: Double, places: Double = 0) {
            let scale = pow(10, places)
            out[key] = .number((value * scale).rounded() / scale)
        }
        let a = adjustments

        if sections.contains(.whiteBalance) {
            let wb = a.whiteBalance
            if wb.isActive {
                out["WhiteBalance"] = .text(wb.preset ?? "Custom")
                if let temperature = wb.temperature { number("Temperature", temperature) }
                if let tint = wb.tint { number("Tint", tint) }
            } else {
                out["WhiteBalance"] = .text("As Shot")
            }
        }
        if sections.contains(.basicTone) {
            number("Exposure2012", a.light.exposure, places: 2)
            number("Contrast2012", a.light.contrast * 100)
            number("Highlights2012", LightroomScales.lightroom(fromHighlights: a.light.highlights))
            number("Shadows2012", LightroomScales.lightroom(fromShadows: a.light.shadows, process: a.light.shadowsProcess))
            number("Whites2012", a.light.whites * 100)
            number("Blacks2012", -a.light.blackPoint * 100)
        }
        if sections.contains(.presence) {
            number("Texture", a.presence.texture * 100)
            number("Clarity2012", LightroomScales.lightroom(fromClarity: a.presence.clarity))
            number("Dehaze", a.presence.dehaze * 100)
            number("Vibrance", a.presence.vibrance * 100)
            number("Saturation", a.presence.saturation * 100)
        }
        if sections.contains(.toneCurve) {
            func curve(_ curve: ToneCurve) -> Value {
                // Up to SDR white, ending where the curve is there.
                var points = curve.points.filter { $0.x <= 1 }
                if points.count < curve.points.count, points.last?.x != 1 { points.append(.init(x: 1, y: curve.value(at: 1))) }
                return .curve(ToneCurve(points: points).points.map { (($0.x * 255).rounded(), ($0.y * 255).rounded()) })
            }
            if let text = HDRCurvesPreset.text(a.curves) { out[HDRCurvesPreset.key] = .text(text) }
            out["ToneCurveName2012"] = .text(a.curves.pointCurveName)
            out["ToneCurvePV2012"] = curve(a.curves.rgb)
            out["ToneCurvePV2012Red"] = curve(a.curves.red)
            out["ToneCurvePV2012Green"] = curve(a.curves.green)
            out["ToneCurvePV2012Blue"] = curve(a.curves.blue)
            let parametric = a.curves.parametric
            number("ParametricShadows", LightroomScales.lightroom(fromParametric: parametric.shadows))
            number("ParametricDarks", LightroomScales.lightroom(fromParametric: parametric.darks))
            number("ParametricLights", LightroomScales.lightroom(fromParametric: parametric.lights))
            number("ParametricHighlights", LightroomScales.lightroom(fromParametric: parametric.highlights))
            number("ParametricShadowSplit", parametric.shadowSplit * 100)
            number("ParametricMidtoneSplit", parametric.midtoneSplit * 100)
            number("ParametricHighlightSplit", parametric.highlightSplit * 100)
        }
        if sections.contains(.colorMixer) {
            for range in PhotoAdjustments.SelectiveColorRange.allCases {
                number("HueAdjustment\(range.storedName)", a.selectiveColor[range].hue * 100)
                number("SaturationAdjustment\(range.storedName)", a.selectiveColor[range].saturation * 100)
                number("LuminanceAdjustment\(range.storedName)", a.selectiveColor[range].luminance * 100)
            }
        }
        if sections.contains(.colorGrading) {
            // Lightroom reads the Shadows and Highlights wheels' hue and saturation only under their Split Toning names.
            for (name, wheel) in [("Shadow", a.color.shadows), ("Midtone", a.color.midtones), ("Highlight", a.color.highlights), ("Global", a.color.global)] {
                let splitToning = name == "Shadow" || name == "Highlight"
                number(splitToning ? "SplitToning\(name)Hue" : "ColorGrade\(name)Hue", wheel.hue * 360)
                number(splitToning ? "SplitToning\(name)Saturation" : "ColorGrade\(name)Sat", wheel.amount * 100)
                number("ColorGrade\(name)Lum", wheel.luminance * 100)
            }
            number("ColorGradeBlending", a.color.blending * 100)
            number("SplitToningBalance", a.color.balance * 100)
        }
        if sections.contains(.blackAndWhite) {
            out["ConvertToGrayscale"] = .text(a.blackAndWhite.isEnabled ? "True" : "False")
            for range in PhotoAdjustments.SelectiveColorRange.allCases { number("GrayMixer\(range.storedName)", a.blackAndWhite[range] * 100) }
        }
        if sections.contains(.detail) {
            number("Sharpness", a.sharpen.intensity * 150)
            number("SharpenRadius", a.sharpen.radius, places: 1)
            number("SharpenDetail", a.sharpen.detail * 100)
            number("SharpenEdgeMasking", a.sharpen.masking * 100)
            number("LuminanceSmoothing", a.noiseReduction.amount * 100)
            number("ColorNoiseReduction", a.noiseReduction.color * 100)
            number("LuminanceNoiseReductionDetail", a.noiseReduction.detail * 100)
            if let text = DenoisePreset.text(a.denoise) { out[DenoisePreset.key] = .text(text) }
        }
        if sections.contains(.effects) {
            let vignette = a.vignette
            number("PostCropVignetteAmount", -vignette.strength * 100)
            number("PostCropVignetteMidpoint", vignette.radius * 100)
            number("PostCropVignetteFeather", vignette.softness * 100)
            number("PostCropVignetteRoundness", vignette.roundness * 100)
            number("PostCropVignetteHighlightContrast", vignette.highlightContrast * 100)
            let style: Double = switch vignette.style {
            case .highlightPriority: 1
            case .colorPriority: 2
            case .paintOverlay: 3
            }
            number("PostCropVignetteStyle", style)
            number("GrainAmount", a.effects.grain * 100)
            number("GrainSize", a.effects.grainSize * 100)
            number("GrainFrequency", a.effects.grainRoughness * 100)
        }
        if sections.contains(.lens) {
            let lens = a.lens
            number("LensProfileEnable", lens.enableProfileCorrections ? 1 : 0)
            out["LensProfileSetup"] = .text(lens.setup == .custom ? "Custom" : "LensDefaults")
            number("LensProfileDistortionScale", lens.distortionAmount * 100)
            number("LensProfileVignettingScale", lens.vignettingAmount * 100)
            number("AutoLateralCA", lens.removeChromaticAberration ? 1 : 0)
            number("LensManualDistortionAmount", lens.manualDistortion * 100)
            number("DefringePurpleAmount", lens.purpleAmount * 20)
            number("DefringePurpleHueLo", lens.purpleHue.lower * 100)
            number("DefringePurpleHueHi", lens.purpleHue.upper * 100)
            number("DefringeGreenAmount", lens.greenAmount * 20)
            number("DefringeGreenHueLo", lens.greenHue.lower * 100)
            number("DefringeGreenHueHi", lens.greenHue.upper * 100)
            number("VignetteAmount", lens.manualVignetting * 100)
            number("VignetteMidpoint", lens.vignettingMidpoint * 100)
        }
        if sections.contains(.transform) {
            let transform = a.transform
            number("PerspectiveVertical", transform.vertical * 100)
            number("PerspectiveHorizontal", transform.horizontal * 100)
            number("PerspectiveRotate", transform.rotate, places: 1)
            number("PerspectiveAspect", transform.aspect * 100)
            number("PerspectiveScale", transform.scale * 100)
            number("PerspectiveX", transform.offsetX * 100, places: 1)
            number("PerspectiveY", transform.offsetY * 100, places: 1)
        }
        if sections.contains(.calibration) {
            let c = a.calibration
            for (key, value) in [("ShadowTint", c.shadowTint), ("RedHue", c.redHue), ("RedSaturation", c.redSaturation), ("GreenHue", c.greenHue),
                                 ("GreenSaturation", c.greenSaturation), ("BlueHue", c.blueHue), ("BlueSaturation", c.blueSaturation)] {
                number(key, value * 100)
            }
        }
        if sections.contains(.profile) {
            let profile = a.profile
            if let id = profile.adobeID {
                out["Look"] = .look(name: profiles.entry(id: id)?.name ?? profile.importedName ?? "Adobe Color", amount: profile.amount, uuid: id)
            } else {
                let name = switch profile.kind {
                case .standard: "Adobe Color"
                case .neutral: "Adobe Neutral"
                case .vivid: "Adobe Vivid"
                case .landscape: "Adobe Landscape"
                case .portrait: "Adobe Portrait"
                case .monochrome: "Adobe Monochrome"
                }
                out["Look"] = .look(name: name, amount: profile.amount, uuid: nil)
            }
        }
        if sections.contains(.portraitLighting), let text = PortraitLightingPreset.text(a.portraitLighting) {
            out[PortraitLightingPreset.key] = .text(text)
        }
        if sections.contains(.rimLight), let text = RimLightPreset.text(a.rimLight) {
            out[RimLightPreset.key] = .text(text)
        }
        if sections.contains(.hdr) {
            number("HDREditMode", a.hdr.isEnabled ? 1 : 0)
            // Without a limit there's none to write: the photo goes as far as it has data for.
            if let limit = a.hdr.limit { number("HDRMaxValue", limit, places: 2) }
            let sdr = a.hdr.sdr.isEnabled ? a.hdr.sdr : PhotoAdjustments.SDRRendition()
            for (key, value) in [("SDRBrightness", sdr.brightness), ("SDRContrast", sdr.contrast), ("SDRClarity", sdr.clarity),
                                 ("SDRHighlights", sdr.highlights), ("SDRShadows", sdr.shadows), ("SDRWhites", sdr.whites),
                                 ("SDRBlend", sdr.highlightSaturation)] {
                number(key, value * 100)
            }
        }
        if sections.contains(.blemishRemoval), let text = BlemishRemovalPreset.text(a.blemishRemoval) {
            out[BlemishRemovalPreset.key] = .text(text)
        }
        return out
    }

    // MARK: - XMP

    /// Settings that are never negative, which Lightroom writes without a sign.
    static func unsigned(_ key: String) -> Bool {
        let exact: Set<String> = [
            "ColorGradeBlending", "Sharpness", "SharpenRadius", "SharpenDetail", "SharpenEdgeMasking", "LuminanceSmoothing",
            "ColorNoiseReduction", "LuminanceNoiseReductionDetail", "PostCropVignetteMidpoint", "PostCropVignetteFeather",
            "PostCropVignetteStyle", "GrainAmount", "GrainSize", "GrainFrequency", "Temperature", "LensProfileEnable",
            "LensProfileDistortionScale", "LensProfileVignettingScale", "AutoLateralCA", "VignetteMidpoint", "PerspectiveScale",
            "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit",
        ]
        return exact.contains(key) || key.hasPrefix("Defringe") || (key.hasPrefix("ColorGrade") && (key.hasSuffix("Hue") || key.hasSuffix("Sat")))
            || (key.hasPrefix("SplitToning") && (key.hasSuffix("Hue") || key.hasSuffix("Saturation")))
    }

    /// The photo's develop settings as Camera Raw's XMP, for an exported file (Catalog Settings ▸ Metadata ▸
    /// Include Develop Settings, RAW-268): every section's settings with `crs:HasSettings`, without a preset's name
    /// and support flags. Blemish Removal isn't written: Lightroom has nothing like it (RAW-314).
    static func developSettingsXMP(for adjustments: PhotoAdjustments, profiles: AdobeProfileLibrary = .shared) -> Data {
        xmp(name: "", group: "", settings: settings(for: adjustments, sections: PresetSection.exported, profiles: profiles), isPreset: false)
    }

    /// A complete preset file; with `isPreset` false, only the settings (for a photo's metadata).
    static func xmp(name: String, group: String, settings: [String: Value], uuid: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                    isPreset: Bool = true) -> Data {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        /// Lightroom signs only the settings whose sliders go below zero ("+20" contrast, "25" grain).
        func format(_ key: String, _ value: Double) -> String {
            let text = value == value.rounded() ? String(Int(value)) : String(value)
            return value > 0 && !unsigned(key) ? "+" + text : text
        }
        var attributes: [(String, String)] = !isPreset ? [("Version", "15.0"), ("ProcessVersion", "11.0")] : [
            ("PresetType", "Normal"), ("Cluster", ""), ("UUID", uuid), ("SupportsAmount", "True"), ("SupportsColor", "True"),
            ("SupportsMonochrome", "True"), ("SupportsHighDynamicRange", "True"), ("SupportsNormalDynamicRange", "True"),
            ("SupportsSceneReferred", "True"), ("SupportsOutputReferred", "True"), ("CameraModelRestriction", ""), ("Copyright", ""),
            ("ContactInfo", ""), ("Version", "15.0"), ("ProcessVersion", "11.0"),
        ]
        // A setting given (a converted preset's process version) replaces the default.
        attributes.removeAll { settings[$0.0] != nil }
        var elements: [String] = []
        for key in settings.keys.sorted() {
            switch settings[key]! {
            case .number(let value): attributes.append((key, format(key, value)))
            case .text(let value): attributes.append((key, value))
            case .curve(let points):
                let items = points.map { "     <rdf:li>\(Int($0.0)), \(Int($0.1))</rdf:li>" }.joined(separator: "\n")
                elements.append("   <crs:\(key)>\n    <rdf:Seq>\n\(items)\n    </rdf:Seq>\n   </crs:\(key)>")
            case .look(let lookName, let amount, let id):
                let uuid = id.map { " crs:UUID=\"\(escaped($0))\"" } ?? ""
                elements.append("   <crs:Look>\n    <rdf:Description crs:Name=\"\(escaped(lookName))\" crs:Amount=\"\(amount)\"\(uuid)/>\n   </crs:Look>")
            }
        }
        attributes.append(("HasSettings", "True"))
        func alt(_ element: String, _ text: String) -> String {
            text.isEmpty
                ? "   <crs:\(element)>\n    <rdf:Alt>\n     <rdf:li xml:lang=\"x-default\"/>\n    </rdf:Alt>\n   </crs:\(element)>"
                : "   <crs:\(element)>\n    <rdf:Alt>\n     <rdf:li xml:lang=\"x-default\">\(escaped(text))</rdf:li>\n    </rdf:Alt>\n   </crs:\(element)>"
        }
        let text = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="PixelLoupe">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        \(attributes.map { "   crs:\($0.0)=\"\(escaped($0.1))\"" }.joined(separator: "\n"))>
        \((isPreset ? [alt("Name", name), alt("ShortName", ""), alt("SortName", ""), alt("Group", group), alt("Description", "")] : [])
            .joined(separator: "\n"))
        \(elements.joined(separator: "\n"))
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>

        """
        return Data(text.utf8)
    }
}

nonisolated extension PhotoAdjustments.SelectiveColorRange {
    /// The English color name Lightroom's preset keys are built from (`HueAdjustmentRed`). Never localized; `title` is the
    /// name shown to the user.
    var storedName: String {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .aqua: "Aqua"
        case .blue: "Blue"
        case .purple: "Purple"
        case .magenta: "Magenta"
        }
    }
}
