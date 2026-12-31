import Foundation

/// What an AI provider answers for a Develop instruction: the adjustments to change, by name.
///
/// The provider returns JSON with only the fields it wants to move, in the units of
/// `PhotoAdjustments`. `applying(to:)` starts from the photo's current settings, so a prompt
/// that says "brighten a little" leaves everything else alone, and clamps every value to its
/// section's range before anything is drawn or saved.
nonisolated struct AIEditPlan: Decodable, Equatable, Sendable {
    var exposure: Double?
    var brilliance: Double?
    var highlights: Double?
    var shadows: Double?
    var whites: Double?
    var brightness: Double?
    var contrast: Double?
    var blackPoint: Double?
    var texture: Double?
    var clarity: Double?
    var dehaze: Double?
    var vibrance: Double?
    var saturation: Double?
    var temperature: Double?
    var tint: Double?
    var definition: Double?
    var vignetteStrength: Double?
    var sharpening: Double?
    var noiseReduction: Double?
    var blackAndWhite: Bool?
    var blackAndWhiteIntensity: Double?
    var profile: String?

    /// The system instruction asking for exactly this shape. Shared by every provider.
    static let systemPrompt = """
        You are the Develop engine of a photo editor. You are shown the photo as it looks now, its \
        current adjustment values as JSON, and the user's instruction. Answer with JSON only: an \
        object holding just the fields to change, each with its new value (not a difference from \
        the current one). Use only these fields, in their units: exposure (stops, -5 to 5); \
        brilliance, highlights, shadows, whites, brightness, contrast, blackPoint, texture, clarity, \
        dehaze, vibrance, saturation, vignetteStrength (-1 to 1); temperature (Kelvin, 2000 to 50000; \
        higher is warmer); tint (-150 to 150; higher is more magenta); definition, sharpening, \
        noiseReduction, blackAndWhiteIntensity (0 to 1); blackAndWhite (true or false); profile \
        ("standard", "neutral", "vivid", "landscape", "portrait" or "monochrome"). Edits should look \
        natural unless the instruction asks otherwise. If these fields can't do what's asked (removing \
        an object, changing only part of the picture), answer {}.
        """

    /// The photo's current values, in the plan's own fields, so the provider can move from where the
    /// photo is. `asShot` stands in for a white balance that hasn't been changed.
    static func describe(_ settings: PhotoAdjustments, asShot: (temperature: Double, tint: Double)) -> String {
        let light = settings.light.isEnabled ? settings.light : .init()
        let presence = settings.presence.isEnabled ? settings.presence : .init()
        var values: [String: Any] = [
            "exposure": light.exposure, "brilliance": light.brilliance, "highlights": light.highlights,
            "shadows": light.shadows, "whites": light.whites, "brightness": light.brightness,
            "contrast": light.contrast, "blackPoint": light.blackPoint,
            "texture": presence.texture, "clarity": presence.clarity, "dehaze": presence.dehaze,
            "vibrance": presence.vibrance, "saturation": presence.saturation,
            "temperature": settings.whiteBalance.temperature ?? asShot.temperature,
            "tint": settings.whiteBalance.tint ?? asShot.tint,
            "blackAndWhite": settings.blackAndWhite.isActive,
        ]
        if settings.definition.isEnabled { values["definition"] = settings.definition.intensity }
        if settings.vignette.isEnabled { values["vignetteStrength"] = settings.vignette.strength }
        if settings.sharpen.isEnabled { values["sharpening"] = settings.sharpen.intensity }
        if settings.noiseReduction.isEnabled { values["noiseReduction"] = settings.noiseReduction.amount }
        let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The plan decoded from a provider's answer, or `nil` if it isn't the JSON promised.
    static func parse(_ text: String) -> AIEditPlan? {
        AIAnswer.decode(AIEditPlan.self, from: text)
    }

    /// The photo's settings with this plan applied. Fields the plan doesn't mention keep their
    /// current values; out-of-range values are clamped, and a section a plan turns on is enabled.
    func applying(to settings: PhotoAdjustments) -> PhotoAdjustments {
        var result = settings
        if let exposure { result.light.isEnabled = true; result.light.exposure = exposure.clamped(to: -5...5) }
        if let brilliance { result.light.isEnabled = true; result.light.brilliance = brilliance.clamped(to: -1...1) }
        if let highlights { result.light.isEnabled = true; result.light.highlights = highlights.clamped(to: -1...1) }
        if let shadows { result.light.isEnabled = true; result.light.shadows = shadows.clamped(to: -1...1) }
        if let whites { result.light.isEnabled = true; result.light.whites = whites.clamped(to: -1...1) }
        if let brightness { result.light.isEnabled = true; result.light.brightness = brightness.clamped(to: -1...1) }
        if let contrast { result.light.isEnabled = true; result.light.contrast = contrast.clamped(to: -1...1) }
        if let blackPoint { result.light.isEnabled = true; result.light.blackPoint = blackPoint.clamped(to: -1...1) }
        if let texture { result.presence.isEnabled = true; result.presence.texture = texture.clamped(to: -1...1) }
        if let clarity { result.presence.isEnabled = true; result.presence.clarity = clarity.clamped(to: -1...1) }
        if let dehaze { result.presence.isEnabled = true; result.presence.dehaze = dehaze.clamped(to: -1...1) }
        if let vibrance { result.presence.isEnabled = true; result.presence.vibrance = vibrance.clamped(to: -1...1) }
        if let saturation { result.presence.isEnabled = true; result.presence.saturation = saturation.clamped(to: -1...1) }
        if let temperature { result.whiteBalance.isEnabled = true; result.whiteBalance.temperature = temperature.clamped(to: 2000...50000); result.whiteBalance.preset = nil }
        if let tint { result.whiteBalance.isEnabled = true; result.whiteBalance.tint = tint.clamped(to: -150...150); result.whiteBalance.preset = nil }
        if let definition { result.definition.isEnabled = true; result.definition.intensity = definition.clamped(to: 0...1) }
        if let vignetteStrength { result.vignette.isEnabled = true; result.vignette.strength = vignetteStrength.clamped(to: -1...1) }
        if let sharpening { result.sharpen.isEnabled = true; result.sharpen.intensity = sharpening.clamped(to: 0...1) }
        if let noiseReduction { result.noiseReduction.isEnabled = true; result.noiseReduction.amount = noiseReduction.clamped(to: 0...1) }
        if let blackAndWhite { result.blackAndWhite.isEnabled = blackAndWhite }
        if let blackAndWhiteIntensity { result.blackAndWhite.isEnabled = true; result.blackAndWhite.intensity = blackAndWhiteIntensity.clamped(to: 0...1) }
        if let profile, let kind = PhotoAdjustments.Profile.Kind(rawValue: profile) {
            result.profile.isEnabled = true
            result.profile.kind = kind
            result.profile.amount = 1
            result.profile.adobeID = nil
        }
        return result
    }
}
