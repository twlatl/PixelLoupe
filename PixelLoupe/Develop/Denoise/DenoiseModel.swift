import Accelerate
import CoreML
import Foundation

/// AI Denoise's on-device model (RAW-316): NAFNet trained on SIDD (megvii-research/NAFNet, MIT), width 32, converted
/// to Core ML at a fixed square tile (512 × 512) in 16-bit floats. It isn't in the app: it's downloaded the first time
/// Denoise is used (``DownloadedModel``), from the `PLDenoiseModelURL` key in the app's Info.plist, checked against
/// `PLDenoiseModelSHA256`.
///
/// It takes `input` ([1, 3, side, side], sRGB-encoded RGB 0…1) and returns `output` the same shape: the image with
/// its noise taken out. It runs on the CPU and GPU, never the Neural Engine, whose 16-bit arithmetic isn't what the
/// conversion was checked against.
nonisolated final class DenoiseModel: TileDenoising, @unchecked Sendable {
    static let shared = DenoiseModel()
    /// Posted on the main thread when the state changes (downloading progress, ready, failed).
    static let didChange = Notification.Name("PixelLoupe.DenoiseModel.didChange")

    private static let urlKey = "PLDenoiseModelURL", checksumKey = "PLDenoiseModelSHA256"

    /// Where the model comes from and is kept.
    let file: DownloadedModel
    private let lock = NSLock()
    private var model: MLModel?

    init(downloadURL: URL? = DownloadedModel.infoURL(urlKey),
         checksum: String? = Bundle.main.object(forInfoDictionaryKey: checksumKey) as? String,
         directory: URL = DenoiseModel.defaultDirectory) {
        file = DownloadedModel(name: "Denoise", downloadURL: downloadURL, checksum: checksum, directory: directory, didChange: Self.didChange)
        file.onInstall = { [weak self] in self?.forgetModel() }
    }

    /// Application Support's Models folder, or the folder `PL_DENOISE_MODEL_DIRECTORY` names (tests).
    static var defaultDirectory: URL { DownloadedModel.directory(override: "PL_DENOISE_MODEL_DIRECTORY") }

    var state: DownloadedModel.State { file.state }
    var isAvailable: Bool { file.isAvailable }
    /// Changes when a new model is installed, so photos denoised with an older one are denoised again.
    var identifier: String { file.identifier }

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

    // MARK: - Denoising

    var tileSide: Int {
        guard let model = loadedModel(),
              let shape = model.modelDescription.inputDescriptionsByName["input"]?.multiArrayConstraint?.shape, shape.count == 4
        else { return 512 }
        return shape[3].intValue
    }

    func denoise(_ tile: UnsafeMutableBufferPointer<Float>) -> Bool {
        guard let model = loadedModel() else { return false }
        let side = tileSide
        guard tile.count == 3 * side * side, let base = tile.baseAddress else { return false }
        let shape = [1, 3, side, side].map { NSNumber(value: $0) }
        let strides = [3 * side * side, side * side, side, 1].map { NSNumber(value: $0) }
        guard let input = try? MLMultiArray(dataPointer: base, shape: shape, dataType: .float32, strides: strides),
              let features = try? MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]),
              let result = try? model.prediction(from: features).featureValue(for: "output")?.multiArrayValue,
              result.count == tile.count
        else { return false }
        return Self.copy(result, into: tile, side: side)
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
