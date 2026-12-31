import CoreImage
import Foundation

/// Which rendering of a photo is wanted. A photo that isn't edited in HDR renders the same either way.
nonisolated enum PhotoDynamicRange: Sendable {
    /// Nothing brighter than SDR white: an HDR photo's SDR rendition.
    case standard
    /// With highlights above SDR white, for HDR displays and HDR files.
    case high
}

/// The tones of a photo edited in HDR (RAW-350): 0…1 is SDR, sRGB-encoded as everywhere else, and from there each stop
/// above SDR white adds a quarter. A stop is the same size whatever the photo, so a curve point keeps its meaning, and a
/// value of 1 or less means what it does in SDR.
///
/// How far up a photo goes depends on the data it has (``DevelopSource/hdrStops(for:)``). The histogram, the curves and the
/// color table each give SDR one half and that photo's stops the other (``fraction(of:stops:)``). The kernels have the
/// same functions.
nonisolated enum HDRTone {
    static let stopsPerUnit = 4.0
    /// The fewest stops HDR covers, so a photo with little above SDR white still has room to be pushed into.
    static let minimumStops = 4.0
    /// More than any photo holds, merged ones included: where arithmetic stops.
    static let ceilingStops = 16.0
    static let ceiling = maximum(stops: ceilingStops)

    /// The tone `stops` above SDR white.
    static func maximum(stops: Double) -> Double { 1 + stops / stopsPerUnit }

    static func stops(_ x: Double) -> Double { (x - 1) * stopsPerUnit }

    static func encode(_ linear: Double) -> Double {
        linear <= 1 ? ColorLUT.Transform.encodeSRGB(max(linear, 0)) : min(maximum(stops: log2(linear)), ceiling)
    }

    static func decode(_ x: Double) -> Double {
        x <= 1 ? ColorLUT.Transform.decodeSRGB(max(x, 0)) : pow(2, stops(x))
    }

    /// Where tone `x` falls across a plot or table that gives SDR one half and `stops` of HDR the other, 0…1.
    static func fraction(of x: Double, stops: Double) -> Double {
        (x <= 1 ? x / 2 : 0.5 + self.stops(x) / stops / 2).clamped(to: 0...1)
    }

    /// The tone at `fraction` across it.
    static func tone(at fraction: Double, stops: Double) -> Double {
        fraction <= 0.5 ? fraction * 2 : maximum(stops: (fraction * 2 - 1) * stops)
    }

    /// The whole stops a photo needs when its brightest pixel is `peak` stops above SDR white as shot, with
    /// `adjustments`: those it has data for, moved by Exposure and by what Light, Levels, the curves and masks do to it.
    static func stops(peak: Double, adjustments: PhotoAdjustments) -> Double {
        func edited(_ x: Double, _ light: PhotoAdjustments.Light, _ levels: PhotoAdjustments.Levels, _ curves: PhotoAdjustments.Curves) -> Double {
            var x = x
            if light.isEnabled {
                x = encode(decode(x) * pow(2, light.exposure))
                x = max(x, ColorLUT.Transform.hdrLightTone(x, light))
            }
            if levels.isActive { x = max(x, ColorLUT.Transform.level(x, levels, upTo: ceiling)) }
            if curves.isActive {
                x = max(x, curves.rgb.value(at: x, upTo: ceiling))
                x = max(curves.red.value(at: x, upTo: ceiling), curves.green.value(at: x, upTo: ceiling), curves.blue.value(at: x, upTo: ceiling), x)
            }
            return x
        }
        var top = edited(encode(pow(2, peak)), adjustments.light, adjustments.levels, adjustments.curves)
        for mask in adjustments.masks where mask.isActive {
            let settings = mask.settings.adjustments
            var light = settings.light
            light.exposure = mask.settings.light.exposure
            top = max(top, edited(top, light, settings.levels, settings.curves))
        }
        // A hair over a whole stop doesn't need another.
        return (stops(top) - 0.05).rounded(.up).clamped(to: minimumStops...ceilingStops)
    }
}

/// The Core Image side of HDR editing.
nonisolated enum HDRRenderer {
    private static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// Runs `kernel` on `image` in `space`, whatever the context's working space.
    private static func run(_ kernel: CIColorKernel, on image: CIImage, _ arguments: [Any] = [], in space: CGColorSpace = linearP3) -> CIImage {
        guard let input = image.matchedFromWorkingSpace(to: space),
              let output = kernel.apply(extent: image.extent, arguments: [input] + arguments) else { return image }
        return output.matchedToWorkingSpace(from: space) ?? output
    }

    /// `image`, an HDR photo, with the color table's settings. Core Image's own color cubes aren't used: they keep 8 bits
    /// of each value.
    static func apply(_ key: ColorLUT.Key, to image: CIImage) -> CIImage {
        guard let stops = key.hdrStops, var result = image.matchedFromWorkingSpace(to: linearSRGB) else { return image }
        let stages = key.stages
        /// Runs `kernel` with its table, `width` values across.
        func run(_ kernel: CIKernel, _ data: Data, width: Int, _ arguments: [Any]) {
            let table = CIImage(bitmapData: data, bytesPerRow: width * 16, size: CGSize(width: width, height: data.count / 16 / width),
                                format: .RGBAf, colorSpace: nil)
            result = kernel.apply(
                extent: image.extent, roiCallback: { index, rect in index == 0 ? rect : table.extent },
                arguments: [result, table.samplingNearest(), width] + arguments
            ) ?? result
        }
        if let before = stages.before { run(HDRToneKernels.colorTable, ColorLUT.cubeData(for: before), width: ColorLUT.dimension, []) }
        if let tone = stages.tone { run(HDRToneKernels.toneTable, ColorLUT.toneData(for: tone), width: ColorLUT.toneCount, [stops]) }
        if let after = stages.after { run(HDRToneKernels.colorTable, ColorLUT.cubeData(for: after), width: ColorLUT.dimension, []) }
        return result.matchedToWorkingSpace(from: linearSRGB) ?? image
    }

    /// Each channel of `image` as its place across SDR and `stops` of HDR, 0…1, in Display P3's primaries, for the histogram.
    static func encoded(_ image: CIImage, stops: Double) -> CIImage? {
        image.matchedFromWorkingSpace(to: linearP3).flatMap { HDRToneKernels.encode.apply(extent: image.extent, arguments: [$0, stops]) }
    }

    /// Applies `effect`, which clips at SDR white, to a photo that may be brighter: each pixel is brought down to white
    /// for it, and back up after. Within SDR it's just `effect`.
    static func withinSDR(_ image: CIImage, isHDR: Bool, _ effect: (CIImage) -> CIImage) -> CIImage {
        guard isHDR, let gain = HDRToneKernels.gain.apply(extent: image.extent, arguments: [image]),
              let base = HDRToneKernels.divide.apply(extent: image.extent, arguments: [image, gain]) else { return effect(image) }
        let result = effect(base)
        return HDRToneKernels.multiply.apply(extent: result.extent, arguments: [result, gain]) ?? result
    }

    /// `image` with nothing brighter than SDR white, keeping each color's hue and saturation (for the vectorscope).
    static func normalized(_ image: CIImage) -> CIImage {
        guard let gain = HDRToneKernels.gain.apply(extent: image.extent, arguments: [image]) else { return image }
        return HDRToneKernels.divide.apply(extent: image.extent, arguments: [image, gain]) ?? image
    }

    static func limit(_ image: CIImage, stops: Double) -> CIImage {
        run(HDRToneKernels.limit, on: image, [stops.clamped(to: 0...HDRTone.ceilingStops)])
    }

    static func dehaze(_ image: CIImage, veil: CIImage) -> CIImage {
        HDRToneKernels.dehaze.apply(extent: image.extent, arguments: [image, veil]) ?? image
    }

    /// What's clipped in `image`, on its own: shadows on white, or highlights on black. `displayHeadroom`: the stops above
    /// SDR white the display shows, for an HDR photo; nil for SDR.
    static func clipping(_ image: CIImage, shadows: Bool, displayHeadroom: Double?) -> CIImage {
        run(HDRToneKernels.clipping, on: image, [CIVector(x: shadows ? 1 : 0, y: displayHeadroom.map { pow(2, $0) } ?? 0)])
    }

    static func visualize(_ image: CIImage) -> CIImage { run(HDRToneKernels.visualize, on: image) }

    /// An HDR photo tone mapped for an SDR display, print or file, with its SDR Rendition settings. `stops`: the brightest
    /// it gets.
    static func standardRendition(_ image: CIImage, _ hdr: PhotoAdjustments.HDR, stops: Double) -> CIImage {
        let settings = hdr.sdr.isEnabled ? hdr.sdr : PhotoAdjustments.SDRRendition()
        let extent = image.extent
        let mapped = run(HDRToneKernels.toSDR, on: image, [
            CIVector(x: settings.brightness, y: settings.contrast, z: settings.highlights, w: settings.shadows),
            CIVector(x: settings.whites, y: settings.highlightSaturation, z: stops.clamped(to: 0...HDRTone.ceilingStops), w: 0),
        ])
        guard settings.clarity != 0, !extent.isInfinite else { return mapped }
        return PresenceRenderer.localContrast(mapped, amount: settings.clarity, radius: max(extent.width, extent.height) * 0.015, strength: 0.9)
            .cropped(to: extent)
    }
}

nonisolated enum HDRToneKernels {
    static let encode = load("hdrAxisEncode")
    static let toneTable = loadGeneral("hdrToneTable")
    static let colorTable = loadGeneral("hdrColorTable")
    static let gain = load("hdrGain")
    static let divide = load("hdrDivide")
    static let multiply = load("hdrMultiply")
    static let limit = load("hdrLimit")
    static let dehaze = load("hdrDehaze")
    static let toSDR = load("hdrToSDR")
    static let visualize = load("hdrVisualize")
    static let clipping = load("hdrClipping")

    private static let library: Data? = Bundle.main.url(forResource: "default", withExtension: "metallib")
        .flatMap { try? Data(contentsOf: $0) }

    /// A kernel that also reads a table.
    private static func loadGeneral(_ name: String) -> CIKernel {
        guard let library, let kernel = try? CIKernel(functionName: name, fromMetalLibraryData: library) else {
            fatalError("The Core Image kernel \(name) is missing from the app's Metal library.")
        }
        return kernel
    }

    private static func load(_ name: String) -> CIColorKernel {
        guard let library, let kernel = try? CIColorKernel(functionName: name, fromMetalLibraryData: library) else {
            fatalError("The Core Image kernel \(name) is missing from the app's Metal library.")
        }
        return kernel
    }
}
