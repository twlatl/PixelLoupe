import CoreGraphics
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
    var grain: Double?
    var grainSize: Double?
    var grainRoughness: Double?
    /// Degrees to turn the picture from how it looks now; positive is counterclockwise.
    var straighten: Double?
    /// The part of the picture to keep, as the provider sees it.
    var crop: CropBox?
    /// What the request asked for that these fields can't do.
    var note: String?

    /// A box in the picture shown to the provider: 0 is its left or top edge, 1 its right or bottom.
    nonisolated struct CropBox: Decodable, Equatable, Sendable {
        var left: Double
        var top: Double
        var right: Double
        var bottom: Double
    }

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
        ("standard", "neutral", "vivid", "landscape", "portrait" or "monochrome"); grain (film grain \
        amount, 0 to 1; a little is about 0.25), grainSize (0 to 1, usually 0.25), grainRoughness \
        (0 to 1, usually 0.5); crop ({"left", "top", "right", "bottom"}: the part of the picture you \
        are shown to keep, as fractions of its width from the left and of its height from the top, so \
        the whole picture is 0, 0, 1, 1); straighten (degrees to turn the picture from how it looks \
        now, -45 to 45; positive is counterclockwise). Do every part of the instruction that these \
        fields can. Edits should look natural unless the instruction asks otherwise. If part of it \
        can't be done with them (removing an object, changing only part of the picture), say which in \
        note, in one short sentence in the instruction's language.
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
            "grain": settings.effects.isEnabled ? settings.effects.grain : 0,
            "grainSize": settings.effects.grainSize,
            "grainRoughness": settings.effects.grainRoughness,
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
    /// `frameSize` is the photo's full size as oriented, which the crop has to stay inside.
    func applying(to settings: PhotoAdjustments, frameSize: CGSize) -> PhotoAdjustments {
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
        if grain != nil || grainSize != nil || grainRoughness != nil {
            result.effects.isEnabled = true
            if let grain { result.effects.grain = grain.clamped(to: 0...1) }
            if let grainSize { result.effects.grainSize = grainSize.clamped(to: 0...1) }
            if let grainRoughness { result.effects.grainRoughness = grainRoughness.clamped(to: 0...1) }
            // A seed of its own, as moving the Grain slider gives it.
            if result.effects.grain > 0, result.effects.grainSeed == 0 { result.effects.grainSeed = Int.random(in: 1...1_000_000) }
        }
        applyCrop(to: &result.crop, frameSize: frameSize)
        return result
    }

    private func applyCrop(to result: inout PhotoAdjustments.Crop, frameSize: CGSize) {
        var rect = result.rect
        if let crop {
            let left = crop.left.clamped(to: 0...1), right = crop.right.clamped(to: 0...1)
            let top = crop.top.clamped(to: 0...1), bottom = crop.bottom.clamped(to: 0...1)
            // The picture shown is the current crop, so the box is inside it. A box covering all of it
            // (or an empty one) asks for no change.
            if right > left, bottom > top, right - left < 0.999 || bottom - top < 0.999 {
                // The crop rectangle's origin is bottom-left; the box's is top-left.
                rect = CropGeometry.clampToFrame(CGRect(
                    x: rect.minX + left * rect.width, y: rect.minY + (1 - bottom) * rect.height,
                    width: (right - left) * rect.width, height: (bottom - top) * rect.height
                ))
                result.aspect = .custom
                result.isAspectLocked = false
            }
        }
        let angle = straighten.map { (result.angle + $0).clamped(to: CropGeometry.angleRange) } ?? result.angle
        guard rect != result.rect || angle != result.angle else { return }
        result.angle = angle
        result.rect = result.constrainToImage ? CropGeometry.fit(rect, angle: angle, imageSize: frameSize) : rect
    }
}
