import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

/// Where a photo's pixels can come from: its original, and the Smart Preview that stands in for it
/// when the original can't be read (RAW-85). Resolved on the main actor
/// (``CatalogStore/sourceLocation(of:)``), opened off it.
nonisolated struct PhotoSourceLocation: Sendable, Equatable {
    var original: URL
    var smartPreview: URL?

    init(original: URL, smartPreview: URL? = nil) {
        self.original = original
        self.smartPreview = smartPreview
    }
}

/// A decoded photo that can be re-rendered with any `PhotoAdjustments`.
///
/// RAW files go through Apple's RAW engine (`CIRAWFilter`), which handles exposure, white
/// balance, noise reduction and sharpening at the demosaic stage for the best quality. Other
/// formats get the Core Image equivalents. The rest of the pipeline is shared.
///
/// A Smart Preview opened in place of its original passes for the original at reduced
/// resolution: it reports the original's size and takes scales relative to it, enlarging when
/// asked for more pixels than it has (soft, but where callers expect it).
///
/// Not thread-safe: use one instance per thread or task.
nonisolated final class DevelopSource {
    /// The file decoded: the original, or its Smart Preview.
    let url: URL
    let isRaw: Bool
    /// Size of the full-resolution image, after orientation. For a Smart Preview, its original's.
    let nativeSize: CGSize
    /// What the Smart Preview records, when that's what was opened.
    let smartPreview: SmartPreviewInfo?
    var isSmartPreview: Bool { smartPreview != nil }
    /// The decoded file's size relative to `nativeSize`: 1, or a Smart Preview's scale.
    private let fileScale: CGFloat

    private let rawFilter: CIRAWFilter?
    private let rawDefaults: RawDefaults?
    private let baseImage: CIImage?
    /// ``baseImage`` with its highlights above SDR white, for files that have them (a gain map, or an HDR color space),
    /// which are otherwise read as SDR. Opened the first time it's needed.
    private lazy var hdrBaseImage: CIImage? = CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true])
        .flatMap { $0.extent.size == baseImage?.extent.size ? $0 : baseImage } ?? baseImage
    private var scaledBase: (scale: CGFloat, isHDR: Bool, image: CIImage)?
    private var redEyeFilters: (scale: CGFloat, filters: [CIFilter])?
    /// Where Subject and Background masks find the photo's subject.
    var subjectMattes = SubjectMatteStore.shared
    /// Where Remove spots' fills are made and kept (RAW-260).
    var removeFills = RemoveFillStore.shared
    /// Where Portrait Lighting's Studio and Contour find the photo's faces.
    var faces = FaceStore.shared
    /// Where Blemish Removal finds the photo's blemishes (RAW-306).
    var blemishes = BlemishStore.shared
    /// Where a DNG camera profile the photo's settings name is found.
    var profiles = AdobeProfileLibrary.shared
    /// Where AI Denoise's denoised pixels are made and kept (RAW-316).
    var denoiser = DenoiseStore.shared

    private struct RawDefaults {
        var neutralTemperature: Float
        var neutralTint: Float
        var luminanceNoiseReduction: Float
        var colorNoiseReduction: Float
        var sharpness: Float
        var detail: Float
        /// Whether the RAW engine applies the camera's built-in lens profile unless asked to.
        var lensCorrection: Bool
        /// How much of the engine's own tone curve it applies.
        var boost: Float
        var extendedDynamicRange: Float

        init(_ raw: CIRAWFilter, lensCorrection: Bool) {
            neutralTemperature = raw.neutralTemperature
            neutralTint = raw.neutralTint
            luminanceNoiseReduction = raw.luminanceNoiseReductionAmount
            colorNoiseReduction = raw.colorNoiseReductionAmount
            sharpness = raw.sharpnessAmount
            detail = raw.detailAmount
            self.lensCorrection = lensCorrection
            boost = raw.boostAmount
            extendedDynamicRange = raw.extendedDynamicRangeAmount
        }
    }

    init?(url: URL) {
        // Core Image can go on decoding a file after it's gone while another filter has it open (seen on
        // CI's macOS image), so a missing original would never give way to its Smart Preview. Develop's
        // loader checks the same way.
        guard FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else { return nil }
        self.url = url
        smartPreview = nil
        fileScale = 1
        if SupportedImageTypes.isRaw(url), let raw = CIRAWFilter(imageURL: url), let output = raw.outputImage {
            isRaw = true
            rawFilter = raw
            // A Super Resolution DNG renders as its original does, with the original's engine settings (RAW-317).
            SuperResolutionInfo.read(from: url)?.apply(to: raw)
            // A rendered DNG shows its pixels as they are (RAW-355).
            if RenderedDNG.isRendered(url) { RenderedDNG.apply(to: raw) }
            rawDefaults = RawDefaults(raw, lensCorrection: raw.isLensCorrectionSupported && raw.isLensCorrectionEnabled)
            baseImage = nil
            nativeSize = output.extent.size
        } else if let image = Self.decodedImage(contentsOf: url) {
            isRaw = false
            rawFilter = nil
            rawDefaults = nil
            baseImage = image
            nativeSize = image.extent.size
        } else {
            return nil
        }
    }

    /// A Smart Preview standing in for its original (see ``SmartPreviewWriter``).
    init?(smartPreview url: URL) {
        guard let info = SmartPreviewInfo.read(from: url), info.scale > 0, info.originalWidth > 0, info.originalHeight > 0
        else { return nil }
        self.url = url
        smartPreview = info
        fileScale = CGFloat(info.scale)
        nativeSize = info.originalSize
        if info.kind != .image, let raw = CIRAWFilter(imageURL: url), raw.outputImage != nil {
            // The original's look, which the Smart Preview was decoded without.
            if let shadowBias = info.shadowBias { raw.shadowBias = shadowBias }
            if let localToneMapAmount = info.localToneMapAmount { raw.localToneMapAmount = localToneMapAmount }
            isRaw = true
            rawFilter = raw
            rawDefaults = RawDefaults(raw, lensCorrection: info.isBuiltInLensProfileApplied)
            baseImage = nil
        } else if info.kind == .image, let image = Self.decodedImage(contentsOf: url) {
            isRaw = false
            rawFilter = nil
            rawDefaults = nil
            baseImage = image
        } else {
            return nil
        }
    }

    /// A file the RAW engine doesn't decode, upright. Core Image reads most formats itself, but three-channel
    /// 16-bit pixels with no alpha (16-bit TIFFs such as Photoshop and Nik edits, 16-bit PNGs) it can't be trusted
    /// with: a render that doesn't cache intermediates (Library's loupe, Compare, export) and scales them down
    /// with Lanczos draws some tiles from the wrong rows, so part of the photo shows twice (RAW-325). Those are
    /// decoded here into 16-bit RGBA, which it renders correctly; every other file is read as before.
    static func decodedImage(contentsOf url: URL) -> CIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              cgImage.bitsPerComponent == 16, cgImage.bitsPerPixel == 48, cgImage.alphaInfo == .none,
              let colorSpace = cgImage.colorSpace, colorSpace.model == .rgb,
              let context = CGContext(
                  data: nil, width: cgImage.width, height: cgImage.height, bitsPerComponent: 16, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
              )
        else { return CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        guard let rgba = context.makeImage() else { return CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let image = CIImage(cgImage: rgba, options: [.properties: properties])
        let orientation = (properties[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:))
        return orientation.map { image.oriented($0) } ?? image
    }

    /// Opens `location`'s original, or its Smart Preview when the original can't be read.
    static func open(_ location: PhotoSourceLocation) -> DevelopSource? {
        DevelopSource(url: location.original) ?? location.smartPreview.flatMap { DevelopSource(smartPreview: $0) }
    }

    /// White balance the camera recorded. Non-RAW images are treated as already neutral (6500 K).
    var asShotWhiteBalance: (temperature: Double, tint: Double) {
        guard let rawDefaults else { return (6500, 0) }
        return (Double(rawDefaults.neutralTemperature), Double(rawDefaults.neutralTint))
    }

    /// Whether the file carries the camera's own lens profile (many mirrorless RAW formats), which
    /// Lens Corrections uses instead of a LensFun profile, as Lightroom does. For a Smart Preview,
    /// whether its original does.
    var hasBuiltInLensProfile: Bool {
        smartPreview?.hasBuiltInLensProfile ?? rawFilter?.isLensCorrectionSupported ?? false
    }

    /// Whether the built-in lens profile is applied: when Enable Profile Corrections is on, and
    /// always for cameras whose RAW files apply it by default. A Smart Preview has it in its pixels
    /// or not, whatever the setting.
    func isBuiltInLensProfileApplied(_ adjustments: PhotoAdjustments) -> Bool {
        if let smartPreview { return smartPreview.isBuiltInLensProfileApplied }
        return hasBuiltInLensProfile && (adjustments.lens.enableProfileCorrections || rawDefaults?.lensCorrection == true)
    }

    /// Whether noise reduction is left to the pipeline (Core Image's): for files the RAW engine
    /// doesn't decode, and Smart Previews it can't reduce noise in.
    var reducesNoiseInPipeline: Bool {
        guard let rawFilter else { return true }
        return isSmartPreview && !rawFilter.isLuminanceNoiseReductionSupported
    }

    /// Scale that fits the image's long edge in `pixels` (never upscales).
    func scale(toFit pixels: CGFloat) -> CGFloat {
        min(1, pixels / max(nativeSize.width, nativeSize.height, 1))
    }

    /// Full-resolution size of the photo's frame after Rotate/Flip (before cropping).
    func frameSize(_ adjustments: PhotoAdjustments) -> CGSize {
        adjustments.orientation.swapsDimensions ? CGSize(width: nativeSize.height, height: nativeSize.width) : nativeSize
    }

    /// Full-resolution size as shown: rotated or flipped, then cropped (straightening doesn't
    /// change the frame's size).
    func croppedSize(_ adjustments: PhotoAdjustments) -> CGSize {
        let frame = frameSize(adjustments)
        return CGSize(width: frame.width * adjustments.crop.rect.width, height: frame.height * adjustments.crop.rect.height)
    }

    /// Scale at which the photo *as shown* (oriented and cropped) fits `pixels` on its long edge
    /// (never upscales), so a cropped photo still renders at the size it's shown.
    func scale(toFit pixels: CGFloat, adjustments: PhotoAdjustments) -> CGFloat {
        let size = croppedSize(adjustments)
        return min(1, pixels / max(size.width, size.height, 1))
    }

    /// Applies Photo ▸ Rotate/Flip: mirror horizontally, then quarter turns counterclockwise. The
    /// result starts at the origin.
    static func orient(_ image: CIImage, _ orientation: PhotoAdjustments.Orientation) -> CIImage {
        guard !orientation.isIdentity, !image.extent.isInfinite else { return image }
        var result = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if orientation.isMirrored {
            result = result.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -result.extent.width, y: 0))
        }
        if orientation.quarterTurns != 0 {
            result = result.transformed(by: CGAffineTransform(rotationAngle: CGFloat(orientation.quarterTurns) * .pi / 2))
        }
        // Snap to whole pixels at the origin (rotation leaves tiny floating-point offsets).
        let extent = result.extent
        return result.transformed(by: CGAffineTransform(translationX: -extent.minX.rounded(), y: -extent.minY.rounded()))
    }

    /// Renders the photo at `scale` (1 = full resolution) with `adjustments` applied. A photo edited in HDR comes as its
    /// SDR rendition unless `dynamicRange` asks for high, so whatever can't show HDR gets pixels made for it.
    func image(with adjustments: PhotoAdjustments, scale: CGFloat, geometry: CropRendering = .cropped,
               dynamicRange: PhotoDynamicRange = .standard) -> CIImage {
        // Measured before decoding for the render, which it shares the RAW engine with.
        let shadowsReference = adjustments.usesGainShadows
            ? self.shadowsReference(exposure: adjustments.light.isEnabled ? adjustments.light.exposure : 0)
            : ColorLUT.Transform.defaultShadowsReference
        let image = AdjustmentPipeline.apply(adjustments, to: frameImage(with: adjustments, scale: scale), source: self, scale: scale,
                                             geometry: geometry, shadowsReference: shadowsReference)
        guard let stops = hdrStops(for: adjustments), !image.extent.isEmpty, !image.extent.isInfinite else { return image }
        let limit = min(adjustments.hdr.limit ?? stops, stops)
        let limited = limit < stops ? HDRRenderer.limit(image, stops: limit) : image
        return dynamicRange == .high ? limited : HDRRenderer.standardRendition(limited, adjustments.hdr, stops: limit)
    }

    /// How many stops above SDR white the photo covers with `adjustments`, as many as it has data for (``HDRTone``), or nil
    /// when it isn't edited in HDR. Its histogram, curves and HDR Limit go that far.
    func hdrStops(for adjustments: PhotoAdjustments) -> Double? {
        adjustments.hdr.isEnabled ? HDRTone.stops(peak: hdrData.peak, adjustments: adjustments) : nil
    }

    /// What the photo has above SDR white, measured once, the first time it's edited in HDR.
    private struct HDRData {
        /// Its brightest pixel as shot, in stops above SDR white.
        var peak = 0.0
        /// Stops added to the RAW engine's exposure so the midtones are as bright as in SDR.
        var exposure = 0.0
    }

    private var measuredHDRData: HDRData?
    private var hdrData: HDRData {
        if let measuredHDRData { return measuredHDRData }
        let data = measureHDRData()
        measuredHDRData = data
        return data
    }

    /// Measures what HDR needs now, rather than when it's switched on: off the main thread, it would hold up the preview there.
    func prepareHDR() { _ = hdrData }

    /// Takes the measurements of another decoder of the same photo.
    func takeHDRData(from other: DevelopSource) { measuredHDRData = measuredHDRData ?? other.measuredHDRData }

    private func measureHDRData() -> HDRData {
        var settings = PhotoAdjustments()
        let small = scale(toFit: 256)
        guard let standard = Self.linearPixels(baseImage(with: settings, scale: small, hdrExposure: 0)) else { return HDRData() }
        settings.hdr.isEnabled = true
        var data = HDRData()
        if isRaw, let high = Self.linearPixels(baseImage(with: settings, scale: small, hdrExposure: 0)), high.count == standard.count {
            // Asked for all its highlights, the engine renders some photos' midtones darker (ProRAW by up to 0.7 stops).
            let ratios = zip(standard, high).filter { (0.02...0.5).contains($0.0) && $0.1 > 0.001 }.map { log2(Double($0.0 / $0.1)) }.sorted()
            if ratios.count > 100 { data.exposure = ratios[ratios.count / 2].clamped(to: -1.5...1.5) }
        }
        // Larger, so small highlights aren't averaged away.
        let image = baseImage(with: settings, scale: scale(toFit: 1024), hdrExposure: data.exposure)
        if let brightest = Self.linearPixels(image.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)]))?.max() {
            data.peak = max(0, log2(Double(max(brightest, 1))))
        }
        return data
    }

    /// Each pixel's brightest channel, in linear light.
    private static func linearPixels(_ image: CIImage) -> [Float]? {
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite, extent.width * extent.height < 1_000_000 else { return nil }
        let width = Int(extent.width), height = Int(extent.height)
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        hdrMeasuringContext.render(image, toBitmap: &pixels, rowBytes: width * 16, bounds: extent, format: .RGBAf,
                                   colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        return pixels.map { max($0.x, $0.y, $0.z) }
    }

    /// In floating point throughout, as 16-bit highlights are.
    private static let hdrMeasuringContext = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf])

    /// The whole frame as masks see it (RAW-318): with every edit that comes before them, uncropped. Color and
    /// Luminance Range masks select from it, and their eyedroppers sample it.
    func maskedImage(with adjustments: PhotoAdjustments, scale: CGFloat) -> CIImage {
        let shadowsReference = adjustments.usesGainShadows
            ? self.shadowsReference(exposure: adjustments.light.isEnabled ? adjustments.light.exposure : 0)
            : ColorLUT.Transform.defaultShadowsReference
        return AdjustmentPipeline.apply(adjustments, to: frameImage(with: adjustments, scale: scale), source: self, scale: scale,
                                        shadowsReference: shadowsReference, stoppingBeforeMasks: true)
    }

    /// The whole frame spots and masks are placed on: decoded with `adjustments`' RAW settings, then Lens
    /// Corrections, Rotate/Flip and Transform, before the shared pipeline.
    func frameImage(with adjustments: PhotoAdjustments, scale: CGFloat) -> CIImage {
        let corrected = LensCorrector.apply(
            adjustments.lens, to: baseImage(with: adjustments, scale: scale),
            builtInApplied: isBuiltInLensProfileApplied(adjustments)
        )
        let oriented = Self.orient(corrected, adjustments.orientation)
        // Perspective correction works on the photo as shown, so after orientation and before the crop.
        return TransformRenderer.apply(adjustments.transform, to: oriented)
    }

    /// The photo's bright end at `exposure` (stops), for per-pixel Shadows (RAW-231): the 95th
    /// percentile of its encoded luminance, measured once on the photo as decoded and moved by the
    /// exposure, so it's the same at every zoom and for every mask.
    func shadowsReference(exposure: Double) -> Double {
        let linear = ColorLUT.Transform.decodeSRGB(decodedBrightEnd) * pow(2, exposure)
        return ColorLUT.Transform.encodeSRGB(min(linear, 1)).clamped(to: ColorLUT.Transform.shadowsReferenceRange)
    }

    private lazy var decodedBrightEnd: Double = {
        let image = baseImage(with: PhotoAdjustments(), scale: scale(toFit: 256))
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite, extent.width * extent.height < 1_000_000 else { return ColorLUT.Transform.defaultShadowsReference }
        let width = Int(extent.width), height = Int(extent.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        Self.measuringContext.render(image, toBitmap: &pixels, rowBytes: width * 16, bounds: extent, format: .RGBAf,
                                     colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        var brightness = (0..<(width * height)).map { i in
            ColorLUT.Transform.encodeSRGB(Double(0.2126 * pixels[i * 4] + 0.7152 * pixels[i * 4 + 1] + 0.0722 * pixels[i * 4 + 2]).clamped(to: 0...1))
        }
        brightness.sort()
        return brightness.isEmpty ? ColorLUT.Transform.defaultShadowsReference : brightness[min(brightness.count - 1, brightness.count * 95 / 100)]
    }()

    private static let measuringContext = CIContext(options: [.cacheIntermediates: false])

    /// The decoded image before Lens Corrections and the shared pipeline: RAW decoding settings
    /// applied for RAW files, a downscaled original otherwise.
    func baseImage(with adjustments: PhotoAdjustments, scale: CGFloat) -> CIImage {
        // Measured before decoding for the render, which it shares the RAW engine with.
        baseImage(with: adjustments, scale: scale, hdrExposure: adjustments.hdr.isEnabled ? hdrData.exposure : 0)
    }

    private func baseImage(with adjustments: PhotoAdjustments, scale: CGFloat, hdrExposure: Double) -> CIImage {
        // The scale to decode the file at, and how much to enlarge that (a Smart Preview asked for more than it has).
        let decodeScale = min(1, scale / fileScale), enlargement = max(1, scale / fileScale)
        if let rawFilter, let rawDefaults {
            rawFilter.scaleFactor = Float(decodeScale)
            rawFilter.extendedDynamicRangeAmount = adjustments.hdr.isEnabled ? Self.hdrAmount : rawDefaults.extendedDynamicRange

            let whiteBalance = adjustments.whiteBalance
            let temperature = whiteBalance.isActive
                ? Float(whiteBalance.temperature ?? Double(rawDefaults.neutralTemperature))
                : rawDefaults.neutralTemperature
            let tint = whiteBalance.isActive ? Float(whiteBalance.tint ?? Double(rawDefaults.neutralTint)) : rawDefaults.neutralTint
            rawFilter.neutralTemperature = temperature
            rawFilter.neutralTint = tint

            let light = adjustments.light
            // On a camera RAW file's Smart Preview, the brightness its white balance misses away from As Shot.
            let correction = smartPreview?.whiteBalance?.exposureCorrection(
                temperature: Double(temperature), tint: Double(tint),
                asShot: (Double(rawDefaults.neutralTemperature), Double(rawDefaults.neutralTint))
            ) ?? 0
            // A DNG camera profile takes the place of the engine's look: its look table and tone curve run in the
            // engine's linear stage, so Exposure and White Balance come before them and every other setting after,
            // as they do without one (RAW-126).
            let cameraProfile = self.cameraProfile(adjustments.profile, temperature: Double(temperature))
            // AI Denoise works in the same stage, before the profile (RAW-316): rendering off the main thread waits for the
            // denoised pixels, Develop's preview draws without them until they're ready.
            let denoised = denoiser.denoised(for: self, adjustments: adjustments, waiting: !Thread.isMainThread)
            rawFilter.linearSpaceFilter = denoised.map {
                DenoiseStageFilter(denoised: $0, strength: PhotoAdjustments.Denoise.strength(adjustments.denoise.amount), next: cameraProfile?.filter)
            } ?? cameraProfile?.filter
            rawFilter.boostAmount = cameraProfile?.replacesTone == true ? 0 : rawDefaults.boost
            rawFilter.exposure = (light.isEnabled ? Float(light.exposure) : 0) + Float(correction) + Float(cameraProfile?.exposureOffset ?? 0)
                + Float(hdrExposure)

            let noise = adjustments.noiseReduction
            // The engine's noise reduction comes before the stage, and the denoised pixels were made without it.
            if rawFilter.isLuminanceNoiseReductionSupported {
                rawFilter.luminanceNoiseReductionAmount = denoised != nil ? 0 : noise.isActive && noise.amount > 0
                    ? Float(noise.amount) : rawDefaults.luminanceNoiseReduction
            }
            if rawFilter.isColorNoiseReductionSupported {
                rawFilter.colorNoiseReductionAmount = denoised != nil ? 0 : noise.isActive && noise.color > 0
                    ? Float(noise.color) : rawDefaults.colorNoiseReduction
            }

            let sharpen = adjustments.sharpen
            // Active sharpening is done by the pipeline (it has Radius, Detail and Masking), so the
            // engine's own is switched off then to avoid sharpening twice.
            if rawFilter.isSharpnessSupported {
                rawFilter.sharpnessAmount = sharpen.isActive ? 0 : rawDefaults.sharpness
            }
            if rawFilter.isDetailSupported {
                rawFilter.detailAmount = sharpen.isActive ? 0 : rawDefaults.detail
            }
            if rawFilter.isLensCorrectionSupported {
                rawFilter.isLensCorrectionEnabled = isBuiltInLensProfileApplied(adjustments)
            }

            if let output = rawFilter.outputImage {
                return Self.enlarged(decodeScale < 1 ? Self.repairingEdges(output) : output, by: enlargement)
            }
        }
        return Self.enlarged(scaledBaseImage(scale: decodeScale, isHDR: adjustments.hdr.isEnabled), by: enlargement)
    }

    /// The RAW engine's linear stage, which AI Denoise works on (RAW-316): the file decoded at full size with As Shot
    /// white balance, no exposure and no noise reduction, before the engine's tone curve and the camera's orientation.
    /// `builtInLens` applies the camera's lens profile as the photo's settings do. Nil for files the engine doesn't decode.
    func denoiseStage(builtInLens: Bool) -> CIImage? {
        guard let rawFilter, let rawDefaults else { return nil }
        rawFilter.scaleFactor = 1
        rawFilter.extendedDynamicRangeAmount = rawDefaults.extendedDynamicRange
        rawFilter.neutralTemperature = rawDefaults.neutralTemperature
        rawFilter.neutralTint = rawDefaults.neutralTint
        rawFilter.exposure = 0
        if rawFilter.isLuminanceNoiseReductionSupported { rawFilter.luminanceNoiseReductionAmount = 0 }
        if rawFilter.isColorNoiseReductionSupported { rawFilter.colorNoiseReductionAmount = 0 }
        if rawFilter.isLensCorrectionSupported { rawFilter.isLensCorrectionEnabled = builtInLens }
        let capture = StageCapture()
        rawFilter.linearSpaceFilter = capture
        defer { rawFilter.linearSpaceFilter = nil }
        guard let output = rawFilter.outputImage, !output.extent.isEmpty else { return nil }
        return capture.captured
    }

    /// The photo as Super Resolution upscales it (RAW-317): a RAW file's linear decode at full size with `adjustments`'
    /// white balance, AI Denoise and built-in lens profile, and the engine's sharpening, but no exposure or tone, which
    /// stay editable on the result. Sharpening comes before the upscale: on the larger photo it does next to nothing,
    /// and the model has little to work with in an unsharpened decode. in linear Rec. 2020, after the camera's orientation. Nil for files the engine doesn't decode.
    /// Waits for Denoise's pixels, so call it off the main thread.
    func superResolutionInput(_ adjustments: PhotoAdjustments) -> (image: CIImage, info: SuperResolutionInfo, baselineExposure: Double)? {
        guard let rawDefaults, !isSmartPreview else { return nil }
        let denoised = denoiser.denoised(for: self, adjustments: adjustments, waiting: true)
        // Set aside what the decode below changes, so the info records the original's rendering.
        guard let engine = CIRAWFilter(imageURL: url) else { return nil }
        SuperResolutionInfo.read(from: url)?.apply(to: engine)
        let info = SuperResolutionInfo(engine)
        let baselineExposure = Double(engine.baselineExposure)

        engine.scaleFactor = 1
        let whiteBalance = adjustments.whiteBalance
        engine.neutralTemperature = whiteBalance.isActive
            ? Float(whiteBalance.temperature ?? Double(rawDefaults.neutralTemperature)) : rawDefaults.neutralTemperature
        engine.neutralTint = whiteBalance.isActive ? Float(whiteBalance.tint ?? Double(rawDefaults.neutralTint)) : rawDefaults.neutralTint
        engine.exposure = 0
        engine.baselineExposure = 0
        engine.boostAmount = 0
        engine.shadowBias = 0
        engine.localToneMapAmount = 0
        engine.isGamutMappingEnabled = false
        // As the photo renders: the engine's own sharpening, unless the pipeline's takes its place (which then stays on
        // the result).
        if adjustments.sharpen.isActive {
            if engine.isSharpnessSupported { engine.sharpnessAmount = 0 }
            if engine.isDetailSupported { engine.detailAmount = 0 }
        }
        if engine.isLensCorrectionSupported { engine.isLensCorrectionEnabled = isBuiltInLensProfileApplied(adjustments) }
        if let denoised {
            if engine.isLuminanceNoiseReductionSupported { engine.luminanceNoiseReductionAmount = 0 }
            if engine.isColorNoiseReductionSupported { engine.colorNoiseReductionAmount = 0 }
            engine.linearSpaceFilter = DenoiseStageFilter(
                denoised: denoised, strength: PhotoAdjustments.Denoise.strength(adjustments.denoise.amount), next: nil
            )
        }
        guard let output = engine.outputImage, !output.extent.isEmpty, !output.extent.isInfinite else { return nil }
        return (output, info, baselineExposure)
    }

    /// The camera the file says it's from: a camera profile's hue/saturation map is for its own camera only.
    private lazy var camera: (make: String?, model: String?) = {
        let metadata = ImageMetadata.read(from: url)
        return (metadata?.cameraMake, metadata?.cameraModel)
    }()

    /// The DNG camera profile `profile` names, ready for the RAW engine: its cube as a filter for the engine's linear
    /// stage, whether its own tone curve replaces the engine's, and its exposure offset in stops. Nil for any other
    /// profile, except an Adobe look that names a camera profile as its base.
    private func cameraProfile(_ profile: PhotoAdjustments.Profile, temperature: Double)
        -> (filter: CIFilter, replacesTone: Bool, exposureOffset: Double)? {
        guard profile.isEnabled, let chosen = profile.adobeID else { return nil }
        // An Adobe look built on a camera profile ("Camera Standard") renders on it, when it's imported for this
        // camera: the base whole, then the look at its amount, later in the pipeline.
        let base = profiles.baseCameraProfileID(forLook: chosen, cameraModel: camera.model)
        let id = base ?? chosen
        guard let cameraProfile = profiles.cameraProfile(id: id),
              let cube = profiles.cameraProfileCube(id: id, amount: base == nil ? profile.amount : 1, temperature: temperature,
                                                    cameraMake: camera.make, cameraModel: camera.model) else { return nil }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.cubeDimension = Float(cube.dimension)
        filter.cubeData = cube.data
        filter.colorSpace = CGColorSpace(name: cube.colorSpaceName as CFString)
        return (filter, cameraProfile.hasToneCurve, cameraProfile.baselineExposureOffset)
    }

    /// The RAW engine rounds a scaled-down photo's size up and mixes its outermost pixels with the black beyond
    /// the frame (opaque, so it shows as a dark line). They take the color of the pixels next to them instead;
    /// the size and everything inside stay as they are.
    static func repairingEdges(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, extent.width > 4, extent.height > 4 else { return image }
        return image.cropped(to: extent.insetBy(dx: 1, dy: 1)).clampedToExtent().cropped(to: extent)
    }

    private static func enlarged(_ image: CIImage, by factor: CGFloat) -> CIImage {
        guard factor > 1.001 else { return image }
        let extent = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY).scaledBy(x: factor, y: factor))
    }

    /// How much of the highlights the RAW engine puts above SDR white in HDR, 0…2: all it has.
    private static let hdrAmount: Float = 2

    private func scaledBaseImage(scale: CGFloat, isHDR: Bool) -> CIImage {
        guard let baseImage = isHDR ? hdrBaseImage : baseImage else { return CIImage.empty() }
        if let scaledBase, abs(scaledBase.scale - scale) < 0.001, scaledBase.isHDR == isHDR { return scaledBase.image }
        let image: CIImage
        if scale >= 0.999 {
            image = baseImage
        } else {
            let filter = CIFilter.lanczosScaleTransform()
            filter.inputImage = baseImage.transformed(
                by: CGAffineTransform(translationX: -baseImage.extent.minX, y: -baseImage.extent.minY)
            )
            filter.scale = Float(scale)
            filter.aspectRatio = 1
            image = filter.outputImage ?? baseImage
        }
        scaledBase = (scale, isHDR, image)
        return image
    }

    /// Red-eye correction filters, detected once per scale (face detection is expensive).
    func redEyeCorrections(for image: CIImage, scale: CGFloat) -> [CIFilter] {
        if let redEyeFilters, abs(redEyeFilters.scale - scale) < 0.001 { return redEyeFilters.filters }
        let filters = image.autoAdjustmentFilters(options: [.enhance: false, .redEye: true])
        redEyeFilters = (scale, filters)
        return filters
    }
}

/// The adjustments applied after decoding, in a fixed order.
nonisolated enum AdjustmentPipeline {
    static func apply(
        _ adjustments: PhotoAdjustments, to base: CIImage, source: DevelopSource, scale: CGFloat,
        geometry: CropRendering = .cropped, shadowsReference: Double = ColorLUT.Transform.defaultShadowsReference,
        stoppingBeforeMasks: Bool = false
    ) -> CIImage {
        var extent = base.extent
        guard !extent.isEmpty, !extent.isInfinite else { return base }
        // An Adobe profile's own settings render with it, out of sight of the sliders.
        let adjustments = AdobeProfileLook.withProfileSettings(adjustments)
        let hdrStops = source.hdrStops(for: adjustments), isHDR = hdrStops != nil
        // Remove spots' fills: rendering off the main thread waits for them, Develop's preview draws without
        // them until they're made (ADR 0004).
        let waiting = !Thread.isMainThread
        var image = RetouchRenderer.apply(spots: adjustments.spots, redEyes: adjustments.redEyes, to: base) { index in
            source.removeFills.fill(for: source, adjustments: adjustments, spotIndex: index, waiting: waiting)
        }
        // Blemish Removal's spots, once the blemishes are found and as their fills are made (RAW-306).
        if adjustments.blemishRemoval.isActive,
           let candidates = source.blemishes.candidates(for: source, adjustments: adjustments, waiting: waiting) {
            let spots = adjustments.blemishRemoval.spots(for: candidates)
            for fill in source.removeFills.blemishFills(for: source, adjustments: adjustments, spots: spots, waiting: waiting) {
                if let fill { image = RetouchRenderer.apply(fill, opacity: 1, to: image) }
            }
            image = image.cropped(to: extent)
        }

        if adjustments.redEye.isActive {
            for filter in source.redEyeCorrections(for: base, scale: scale) {
                filter.setValue(image, forKey: kCIInputImageKey)
                image = filter.outputImage ?? image
            }
        }

        if !source.isRaw {
            let light = adjustments.light
            if light.isEnabled, light.exposure != 0 {
                let filter = CIFilter.exposureAdjust()
                filter.inputImage = image
                filter.ev = Float(light.exposure)
                image = filter.outputImage ?? image
            }
            let whiteBalance = adjustments.whiteBalance
            if whiteBalance.isActive {
                let filter = CIFilter.temperatureAndTint()
                filter.inputImage = image
                // The temperature is the light the photo was lit by, as for RAW files: higher is warmer.
                filter.neutral = CIVector(x: whiteBalance.temperature ?? 6500, y: whiteBalance.tint ?? 0)
                filter.targetNeutral = CIVector(x: 6500, y: 0)
                image = filter.outputImage ?? image
            }
        }
        // Noise reduction where the RAW engine doesn't do it (on a Smart Preview of a RAW file the camera's
        // default is already in the pixels; this approximates the original's more), then tone and color.
        // AI Denoise takes the noise reduction's place on a RAW photo (RAW-316).
        let reducesNoise = source.reducesNoiseInPipeline && !(source.isRaw && adjustments.denoise.isActive)
        image = applyTone(adjustments, to: image, longEdge: max(extent.width, extent.height), reducesNoise: reducesNoise,
                          shadowsReference: shadowsReference, hdrStops: hdrStops)

        image = SharpenRenderer.apply(adjustments.sharpen, to: image, scale: scale)

        // What masks measure: the whole frame as it is here (Color and Luminance Range, and their eyedroppers).
        if stoppingBeforeMasks { return image.cropped(to: extent) }

        // Masks work on the whole frame, so before the crop moves it.
        // Subject, Background, Sky and Depth Range masks need what's found in the photo: off the main thread
        // (thumbnails, exports) wait for it to be found; Develop's preview draws without it until it's ready.
        let sources = source.subjectMattes.maskSources(for: source, adjustments: adjustments, waiting: !Thread.isMainThread)
        image = LocalAdjustmentRenderer.apply(adjustments.masks, to: image, sources: sources, scale: scale, shadowsReference: shadowsReference,
                                              hdrStops: hdrStops)

        // Portrait Lighting needs the people (refined onto the photo's edges), found and waited for the same way; before
        // Rim Light, so a rim lights the people after Stage has darkened what's behind them.
        // Studio and Contour light the faces, found the same way; someone with no face found is lit from the top of them.
        let portraitLighting = adjustments.portraitLighting
        if portraitLighting.isActive {
            let waiting = !Thread.isMainThread
            let people = source.subjectMattes.refinedMatte(for: source, adjustments: adjustments, kind: .person, waiting: waiting)
            var faces: [FaceStore.Face] = []
            // Until the faces are found (the preview doesn't wait) nothing is lit, rather than the stand-in first.
            if portraitLighting.effect.usesFaces, let people,
               let found = source.faces.faces(for: source, adjustments: adjustments, waiting: waiting) {
                faces = found.isEmpty ? PortraitLightingRenderer.standIn(for: people).map { [$0] } ?? [] : found
            }
            image = HDRRenderer.withinSDR(image, isHDR: isHDR) {
                PortraitLightingRenderer.apply(portraitLighting, to: $0, people: people?.image, faces: faces)
            }
        }

        // Rim Light lights the subject's edges, so it needs the subject too (refined onto the photo's edges), found and
        // waited for the same way; on the whole frame, before the crop.
        if adjustments.rimLight.isActive {
            let rimSubject = source.subjectMattes.refinedMatte(for: source, adjustments: adjustments, waiting: !Thread.isMainThread)
            image = HDRRenderer.withinSDR(image, isHDR: isHDR) {
                RimLightRenderer.apply(adjustments.rimLight, to: $0, subject: rimSubject?.image)
            }
        }

        // Straighten and crop before the vignette and grain, so they follow the crop (Lightroom's
        // post-crop vignette).
        image = CropRenderer.apply(adjustments.crop, to: image, frame: extent, rendering: geometry)
        extent = image.extent

        image = VignetteRenderer.apply(adjustments.vignette, to: image)

        image = applyGrain(adjustments.effects, to: image, extent: extent, scale: scale, isHDR: isHDR)

        return image.cropped(to: extent)
    }

    /// The tone and color sections, from noise reduction through Definition, in the pipeline's order: for the
    /// photo, and for a mask's own sections (``LocalAdjustmentRenderer``). Noise reduction runs here only when
    /// the RAW engine hasn't done it (`reducesNoise`).
    /// `shadowsReference` is the photo's bright end, for per-pixel Shadows (``DevelopSource/shadowsReference(exposure:)``).
    /// `hdrStops`: the photo is edited in HDR and covers these stops above SDR white, where nothing may clip.
    static func applyTone(_ adjustments: PhotoAdjustments, to input: CIImage, longEdge: CGFloat, reducesNoise: Bool,
                          shadowsReference: Double = ColorLUT.Transform.defaultShadowsReference, hdrStops: Double? = nil) -> CIImage {
        let isHDR = hdrStops != nil
        var image = input
        let noise = adjustments.noiseReduction
        if reducesNoise, noise.isActive {
            let filter = CIFilter.noiseReduction()
            filter.inputImage = image
            filter.noiseLevel = Float(0.005 + max(noise.amount, noise.color) * 0.06)
            filter.sharpness = Float(noise.detail * 0.8)
            image = filter.outputImage ?? image
        }

        let light = adjustments.light
        // Shadows under the per-pixel process renders in the color table instead (RAW-230).
        let filterShadows = light.shadowsProcess == .highlightShadowFilter ? light.shadows : 0
        // In HDR the filter only does shadows: pulling highlights above SDR white down, it makes them brighter, so the
        // color table does that.
        if light.isEnabled, light.brilliance != 0 || (light.highlights < 0 && !isHDR) || filterShadows != 0 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.shadowAmount = Float((filterShadows + 0.5 * light.brilliance).clamped(to: -1...1))
            filter.highlightAmount = isHDR ? 1 : Float((1 + min(light.highlights, 0) - 0.3 * max(light.brilliance, 0)).clamped(to: 0...1))
            image = filter.outputImage ?? image
        }

        // An Adobe profile: its look under everything that follows (curves, color, black and white).
        let profile = adjustments.profile
        if profile.isEnabled, profile.amount != 0, let id = profile.adobeID {
            let cubes = AdobeProfileLibrary.shared.cubes(id: id, amount: profile.amount)
            if !cubes.isEmpty {
                image = HDRRenderer.withinSDR(image, isHDR: isHDR) { input in
                    cubes.reduce(input) { image, cube in
                        let filter = CIFilter.colorCubeWithColorSpace()
                        filter.inputImage = image
                        filter.cubeDimension = Float(cube.dimension)
                        filter.cubeData = cube.data
                        filter.colorSpace = CGColorSpace(name: cube.colorSpaceName as CFString)
                        return filter.outputImage ?? image
                    }
                }
            }
        }

        if let key = ColorLUT.key(for: adjustments, shadowsReference: shadowsReference, hdrStops: hdrStops) {
            if isHDR {
                image = HDRRenderer.apply(key, to: image)
            } else {
                let filter = CIFilter.colorCubeWithColorSpace()
                filter.inputImage = image
                filter.cubeDimension = Float(ColorLUT.dimension)
                filter.cubeData = ColorLUT.cubeData(for: key)
                filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
                image = filter.outputImage ?? image
            }
        }

        image = PresenceRenderer.apply(adjustments.presence, to: image, longEdge: longEdge, isHDR: isHDR)

        if adjustments.definition.isActive {
            let filter = CIFilter.unsharpMask()
            filter.inputImage = image
            filter.radius = Float(longEdge * 0.012)
            filter.intensity = Float(adjustments.definition.intensity * 0.9)
            image = filter.outputImage ?? image
        }

        return image
    }

    /// `image` with the effects' grain, under its process: the photo's, or a mask's (``LocalAdjustmentRenderer``).
    static func applyGrain(_ effects: PhotoAdjustments.Effects, to image: CIImage, extent: CGRect, scale: CGFloat,
                           isHDR: Bool = false) -> CIImage {
        guard effects.isActive, effects.grain > 0, !extent.isInfinite else { return image }
        switch effects.grainProcess {
        case .fitted:
            return FittedGrainRenderer.apply(effects, to: image, extent: extent, scale: scale)
        case .overlay:
            guard let grain = grainLayer(effects, extent: extent, scale: scale) else { return image }
            return HDRRenderer.withinSDR(image, isHDR: isHDR) {
                grain.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: $0]).cropped(to: extent)
            }
        }
    }

    /// The original grain (before RAW-284). Film grain: neutral gray noise centered on 50% gray, for an Overlay blend (which leaves the
    /// image unchanged where the layer is 50% gray). Size is in pixels of the full-resolution
    /// photo, so the grain looks the same in a fitted preview and at 100%; roughness softens it;
    /// the seed moves the noise so each photo has its own pattern, the same every time.
    static func grainLayer(_ effects: PhotoAdjustments.Effects, extent: CGRect, scale: CGFloat) -> CIImage? {
        guard let noise = CIFilter.randomGenerator().outputImage else { return nil }
        let fullSize = 1 + effects.grainSize.clamped(to: 0...1) * 3
        let grainSize = max(fullSize * scale, 1)
        let noiseExtent = CGRect(x: 0, y: 0, width: extent.width / grainSize + 2, height: extent.height / grainSize + 2)
        // Each seed reads a different part of the (endless) random field.
        let seed = effects.grainSeed
        let shifted = noise.transformed(by: CGAffineTransform(translationX: CGFloat((seed &* 7919) % 4096), y: CGFloat((seed &* 104_729) % 4096)))
        // The generator's alpha is random too. Make it opaque first, or the color matrix (which
        // un-premultiplies) divides by near-zero alpha and the noise overwhelms the photo.
        var opaque = shifted.cropped(to: noiseExtent).settingAlphaOne(in: noiseExtent)
        let softness = 1 - effects.grainRoughness.clamped(to: 0...1)
        if softness > 0.05 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = opaque.clampedToExtent()
            blur.radius = Float(softness * 1.2)
            opaque = blur.outputImage?.cropped(to: noiseExtent) ?? opaque
        }
        // Blurring lowers the noise's contrast; make it up so Amount means the same at any roughness.
        let strength = CGFloat(effects.grain.clamped(to: 0...1)) * 0.5 * (1 + softness * 1.5)
        let gray = opaque.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: strength, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: strength, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: strength, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0.5 - strength / 2, y: 0.5 - strength / 2, z: 0.5 - strength / 2, w: 0),
        ])
        return gray
            .transformed(by: CGAffineTransform(scaleX: grainSize, y: grainSize))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    /// Suggested Light settings: exposure to bring average brightness to middle gray, plus the
    /// shadow/highlight balance Core Image's auto-enhance recommends. `region` (a unit rectangle,
    /// origin bottom left) limits what's measured.
    static func autoLight(for source: DevelopSource, current: PhotoAdjustments, context: CIContext, region: CGRect? = nil) -> PhotoAdjustments.Light {
        var neutral = current
        neutral.light = PhotoAdjustments.Light()
        let scale = source.scale(toFit: 512)
        let image = AutoDevelop.cropped(source.baseImage(with: neutral, scale: scale), to: region)

        var light = PhotoAdjustments.Light()
        if let averageFilter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent),
        ]), let average = averageFilter.outputImage {
            var pixel = [Float](repeating: 0, count: 4)
            context.render(
                average, toBitmap: &pixel, rowBytes: 16,
                bounds: average.extent, format: .RGBAf, colorSpace: nil
            )
            let luminance = Double(0.2126 * pixel[0] + 0.7152 * pixel[1] + 0.0722 * pixel[2])
            if luminance > 0.0001 {
                light.exposure = (log2(0.18 / luminance) * 20).rounded() / 20
                light.exposure = light.exposure.clamped(to: -2...2)
            }
        }
        for filter in image.autoAdjustmentFilters(options: [.enhance: true, .redEye: false])
        where filter.name == "CIHighlightShadowAdjust" {
            if let shadows = filter.value(forKey: "inputShadowAmount") as? Double {
                // The filter's amount, as the current process's.
                let amount = PhotoAdjustments.Light.shadows(shadows, from: .highlightShadowFilter, to: light.shadowsProcess)
                light.shadows = (amount * 100).rounded() / 100
            }
            if let highlights = filter.value(forKey: "inputHighlightAmount") as? Double {
                light.highlights = ((highlights - 1) * 100).rounded() / 100
            }
        }
        return light
    }
}

/// What an Adobe profile adds to the photo's own settings when it renders.
nonisolated enum AdobeProfileLook {
    /// `adjustments` plus the profile's hidden settings, at the profile's amount: sliders add to the
    /// photo's; curves, color wheels and the vignette apply where the photo has none of its own.
    static func withProfileSettings(_ adjustments: PhotoAdjustments, library: AdobeProfileLibrary = .shared) -> PhotoAdjustments {
        let profile = adjustments.profile
        guard profile.isEnabled, profile.amount != 0, let id = profile.adobeID, let hidden = library.hiddenSettings(id: id),
              hidden != PhotoAdjustments() else { return adjustments }
        let k = profile.amount
        var result = adjustments
        result.light.exposure += hidden.light.exposure * k
        result.light.contrast += hidden.light.contrast * k
        result.light.highlights += hidden.light.highlights * k
        result.light.shadows += PhotoAdjustments.Light.shadows(hidden.light.shadows, from: hidden.light.shadowsProcess, to: result.light.shadowsProcess) * k
        result.light.whites += hidden.light.whites * k
        result.light.blackPoint += hidden.light.blackPoint * k
        result.presence.texture += hidden.presence.texture * k
        result.presence.clarity += hidden.presence.clarity * k
        result.presence.dehaze += hidden.presence.dehaze * k
        result.presence.vibrance += hidden.presence.vibrance * k
        result.presence.saturation += hidden.presence.saturation * k
        if result.curves.rgb.isIdentity { result.curves.rgb = hidden.curves.rgb }
        if result.curves.red.isIdentity { result.curves.red = hidden.curves.red }
        if result.curves.green.isIdentity { result.curves.green = hidden.curves.green }
        if result.curves.blue.isIdentity { result.curves.blue = hidden.curves.blue }
        if result.curves.parametric.isIdentity { result.curves.parametric = hidden.curves.parametric }
        let none = PhotoAdjustments.ColorWheel()
        if result.color.shadows == none { result.color.shadows = hidden.color.shadows }
        if result.color.midtones == none { result.color.midtones = hidden.color.midtones }
        if result.color.highlights == none { result.color.highlights = hidden.color.highlights }
        if result.color.global == none { result.color.global = hidden.color.global }
        if result.color.balance == 0 { result.color.balance = hidden.color.balance }
        for range in PhotoAdjustments.SelectiveColorRange.allCases {
            result.selectiveColor[range].hue += hidden.selectiveColor[range].hue * k
            result.selectiveColor[range].saturation += hidden.selectiveColor[range].saturation * k
            result.selectiveColor[range].luminance += hidden.selectiveColor[range].luminance * k
        }
        if !result.vignette.isActive, hidden.vignette.isActive { result.vignette = hidden.vignette }
        return result
    }
}
