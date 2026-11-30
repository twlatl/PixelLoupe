import CoreGraphics
import CoreML
import Foundation
import Vision

/// The semantic segmentation model Sky masks start from (RAW-318): DETR-ResNet50 trained on COCO panoptic (Facebook
/// Research, Apache-2.0), as Apple converted it to Core ML (huggingface.co/apple/coreml-detr-semantic-segmentation,
/// the Float16 package, revision 7c771f88). It labels every pixel of a 448 × 448 image with one of COCO's classes, one
/// of which is the sky. It isn't in the app: it's downloaded the first time a Sky mask is added (``DownloadedModel``),
/// from the `PLSkyModelURL` key in the app's Info.plist, checked against `PLSkyModelSHA256`
/// (`Scripts/package-sky-model.sh` makes the zip).
///
/// It knows what is sky (a white dome against white clouds isn't, a cloud is) but only at 448 px, so ``SkyFinder``
/// takes its sky as the place to look and finds the edge itself, pixel by pixel. Without the model, ``SkyFinder``
/// finds the sky on its own.
nonisolated final class SkyModel: @unchecked Sendable {
    static let shared = SkyModel()
    /// Posted on the main thread when the state changes (downloading progress, ready, failed).
    static let didChange = Notification.Name("PixelLoupe.SkyModel.didChange")

    private static let urlKey = "PLSkyModelURL", checksumKey = "PLSkyModelSHA256"
    /// COCO panoptic's sky ("sky (other)"), when the model's own labels don't say.
    static let defaultSkyClass = 187

    /// Where the model comes from and is kept.
    let file: DownloadedModel
    private let lock = NSLock()
    private var model: MLModel?

    init(downloadURL: URL? = DownloadedModel.infoURL(urlKey),
         checksum: String? = Bundle.main.object(forInfoDictionaryKey: checksumKey) as? String,
         directory: URL = SkyModel.defaultDirectory) {
        file = DownloadedModel(name: "Sky", downloadURL: downloadURL, checksum: checksum, directory: directory, didChange: Self.didChange)
        file.onInstall = { [weak self] in self?.forgetModel() }
    }

    /// Application Support's Models folder, or the folder `PL_SKY_MODEL_DIRECTORY` names (tests).
    static var defaultDirectory: URL { DownloadedModel.directory(override: "PL_SKY_MODEL_DIRECTORY") }

    var state: DownloadedModel.State { file.state }
    var isAvailable: Bool { file.isAvailable }
    /// Changes when a new model is installed (or the first one is), so skies found without it are found again.
    var identifier: String { isAvailable ? file.identifier : "none" }

    /// Starts downloading the model, unless it's there, downloading, or has nowhere to come from.
    func download() { file.download() }

    private func forgetModel() { lock.withLock { model = nil } }

    private func loadedModel() -> MLModel? {
        lock.withLock {
            if let model { return model }
            model = file.load(MLModelConfiguration())
            return model
        }
    }

    /// Where the model sees sky in `image`, as a matte at the model's size (white for sky); nil without the model or
    /// when it couldn't look.
    func sky(in image: CGImage) -> SubjectMatteStore.Matte? {
        guard isAvailable, let model = loadedModel(),
              let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
              let input = try? MLDictionaryFeatureProvider(dictionary: [
                  // The whole photo squeezed to the model's square, as it was trained to see it.
                  "image": MLFeatureValue(cgImage: image, pixelsWide: constraint.pixelsWide, pixelsHigh: constraint.pixelsHigh,
                                          pixelFormatType: kCVPixelFormatType_32BGRA,
                                          options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue]),
              ]),
              let output = try? model.prediction(from: input),
              let classes = output.featureValue(for: "semanticPredictions")?.multiArrayValue, classes.shape.count == 2
        else { return nil }
        let height = classes.shape[0].intValue, width = classes.shape[1].intValue
        let sky = Int32(Self.skyClass(of: model))
        var bytes = Data(count: width * height)
        classes.withUnsafeBufferPointer(ofType: Int32.self) { values in
            guard values.count >= width * height else { return }
            for i in 0..<(width * height) where values[i] == sky { bytes[i] = 255 }
        }
        return .init(width: width, height: height, bytes: bytes)
    }

    /// The sky's class: where "sky (other)" is in the labels Apple put in the model's metadata.
    static func skyClass(of model: MLModel) -> Int {
        let metadata = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        guard let json = metadata?["com.apple.coreml.model.preview.params"]?.data(using: .utf8),
              let params = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let labels = params["labels"] as? [String],
              let index = labels.firstIndex(where: { $0.hasPrefix("sky") }) else { return defaultSkyClass }
        return index
    }
}
