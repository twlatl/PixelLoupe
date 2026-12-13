import CoreImage
import Foundation

/// What a Super Resolution DNG (RAW-317) records about how its original is rendered, in `DNGPrivateData`: the RAW
/// engine's settings that a linear DNG doesn't get by default. Without them the upscaled photo would render with
/// darker shadows and its own sharpening.
nonisolated struct SuperResolutionInfo: Codable, Sendable, Equatable {
    var shadowBias: Float
    var localToneMapAmount: Float

    /// The creator name the `DNGPrivateData` starts with, before the info's JSON.
    static let creator = "PixelLoupeSR"

    init(shadowBias: Float, localToneMapAmount: Float) {
        self.shadowBias = shadowBias
        self.localToneMapAmount = localToneMapAmount
    }

    /// The original's settings, as `raw` has them before anything is changed.
    init(_ raw: CIRAWFilter) {
        self.init(shadowBias: raw.shadowBias, localToneMapAmount: raw.localToneMapAmount)
    }

    /// The info for a DNG whose pixels were divided by `peak` to fit 0…1. The engine takes the shadow bias off the
    /// stored values, before `BaselineExposure` brings them back up, so it has to shrink with them.
    func scaled(peak: Float) -> SuperResolutionInfo {
        var info = self
        info.shadowBias /= max(peak, 1)
        return info
    }

    /// Sets `raw`, opened on the DNG, up as its original. The original's sharpening and noise reduction are in the
    /// pixels already.
    func apply(to raw: CIRAWFilter) {
        raw.shadowBias = shadowBias
        raw.localToneMapAmount = localToneMapAmount
        if raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
        if raw.isDetailSupported { raw.detailAmount = 0 }
        if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0 }
        if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 0 }
    }

    func dngPrivateData() throws -> [UInt8] {
        Array(Self.creator.utf8) + [0] + Array(try JSONEncoder().encode(self))
    }

    /// Reads the info back, or nil when `url` isn't a Super Resolution DNG.
    static func read(from url: URL) -> SuperResolutionInfo? {
        guard url.pathExtension.lowercased() == "dng", let file = TIFFFile(contentsOf: url), let entry = file.ifd0[50740],
              let bytes = file.bytes(entry), let zero = bytes.firstIndex(of: 0),
              String(decoding: bytes[bytes.startIndex..<zero], as: UTF8.self) == creator
        else { return nil }
        return try? JSONDecoder().decode(SuperResolutionInfo.self, from: bytes[(zero + 1)...])
    }
}
