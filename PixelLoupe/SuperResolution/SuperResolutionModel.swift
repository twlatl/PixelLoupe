import Accelerate
import CoreML
import Foundation

/// Upscales one square tile to twice its size: planar RGB (all red, then green, then blue), sRGB-encoded 0…1, rows from
/// the top. Super Resolution's model (``SuperResolutionModel``), or a stand-in in tests.
nonisolated protocol TileUpscaling: Sendable {
    /// The input tile's width and height in pixels; the output's are twice that.
    var tileSide: Int { get }
    /// `output` has four times `input`'s values. False when the tile couldn't be upscaled (the whole run is given up).
    func upscale(_ input: UnsafeMutableBufferPointer<Float>, into output: UnsafeMutableBufferPointer<Float>) -> Bool
}

/// Super Resolution's on-device model (RAW-317): a 2× upscaler converted to Core ML at a fixed square tile. It isn't in
/// the app: it's downloaded the first time it's wanted (``DownloadedModel``), from the `PLSuperResolutionModelURL` key in
/// the app's Info.plist, checked against `PLSuperResolutionModelSHA256`.
///
/// It takes `input` ([1, 3, side, side], sRGB-encoded RGB 0…1) and returns `output` ([1, 3, 2 side, 2 side]). Like
/// AI Denoise's, it runs on the CPU and GPU, never the Neural Engine.
nonisolated final class SuperResolutionModel: TileUpscaling, @unchecked Sendable {
    static let shared = SuperResolutionModel()
    /// Posted on the main thread when the state changes (downloading progress, ready, failed).
    static let didChange = Notification.Name("PixelLoupe.SuperResolutionModel.didChange")

    private static let urlKey = "PLSuperResolutionModelURL", checksumKey = "PLSuperResolutionModelSHA256"

    /// Where the model comes from and is kept.
    let file: DownloadedModel
    private let lock = NSLock()
    private var model: MLModel?

    init(downloadURL: URL? = DownloadedModel.infoURL(urlKey),
         checksum: String? = Bundle.main.object(forInfoDictionaryKey: checksumKey) as? String,
         directory: URL = SuperResolutionModel.defaultDirectory) {
        file = DownloadedModel(name: "SuperResolution", downloadURL: downloadURL, checksum: checksum, directory: directory,
                               didChange: Self.didChange)
        file.onInstall = { [weak self] in self?.forgetModel() }
    }

    /// Application Support's Models folder, or the folder `PL_SUPER_RESOLUTION_MODEL_DIRECTORY` names (tests).
    static var defaultDirectory: URL { DownloadedModel.directory(override: "PL_SUPER_RESOLUTION_MODEL_DIRECTORY") }

    var state: DownloadedModel.State { file.state }
    var isAvailable: Bool { file.isAvailable }

    /// Starts downloading the model, unless it's there, downloading, or has nowhere to come from.
    func download() { file.download() }

    private func forgetModel() { lock.withLock { model = nil } }

    private func loadedModel() -> MLModel? {
        lock.withLock {
            if let model { return model }
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndGPU
            model = file.load(configuration)
            return model
        }
    }

    /// Lets go of the loaded model once a run is over.
    func unload() { forgetModel() }

    // MARK: - Upscaling

    var tileSide: Int {
        guard let model = loadedModel(),
              let shape = model.modelDescription.inputDescriptionsByName["input"]?.multiArrayConstraint?.shape, shape.count == 4
        else { return 256 }
        return shape[3].intValue
    }

    func upscale(_ input: UnsafeMutableBufferPointer<Float>, into output: UnsafeMutableBufferPointer<Float>) -> Bool {
        guard let model = loadedModel() else { return false }
        let side = tileSide
        guard input.count == 3 * side * side, output.count == 4 * input.count, let base = input.baseAddress else { return false }
        let shape = [1, 3, side, side].map { NSNumber(value: $0) }
        let strides = [3 * side * side, side * side, side, 1].map { NSNumber(value: $0) }
        guard let array = try? MLMultiArray(dataPointer: base, shape: shape, dataType: .float32, strides: strides),
              let features = try? MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: array)]),
              let result = try? model.prediction(from: features).featureValue(for: "output")?.multiArrayValue,
              result.count == output.count
        else { return false }
        return Self.copy(result, into: output, side: 2 * side)
    }

    /// The model's output ([1, 3, side, side], 16- or 32-bit floats, possibly with padded rows) into `tile`'s planes.
    private static func copy(_ array: MLMultiArray, into tile: UnsafeMutableBufferPointer<Float>, side: Int) -> Bool {
        let strides = array.strides.map(\.intValue)
        guard strides.count == 4, strides[3] == 1 else { return false }
        return array.withUnsafeBytes { raw in
            guard let source = raw.baseAddress else { return false }
            for c in 0..<3 {
                for y in 0..<side {
                    let offset = c * strides[1] + y * strides[2]
                    let destination = tile.baseAddress! + c * side * side + y * side
                    switch array.dataType {
                    case .float32:
                        destination.update(from: source.assumingMemoryBound(to: Float.self) + offset, count: side)
                    case .float16:
                        var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source + offset * 2), height: 1,
                                                 width: vImagePixelCount(side), rowBytes: side * 2)
                        var to = vImage_Buffer(data: destination, height: 1, width: vImagePixelCount(side), rowBytes: side * 4)
                        vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
                    default:
                        return false
                    }
                }
            }
            return true
        }
    }
}
