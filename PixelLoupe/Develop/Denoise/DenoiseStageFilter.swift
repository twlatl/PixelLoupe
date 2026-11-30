import CoreImage
import Foundation

/// AI Denoise in the RAW engine's linear stage (`CIRAWFilter.linearSpaceFilter`, RAW-316): moves the stage toward the
/// photo's denoised stage by Amount's strength, then hands it to the filter that was there before (a DNG camera
/// profile's look), if any.
///
/// The stage comes after white balance and exposure, and the denoised stage was made at As Shot and no exposure, so
/// it's scaled per channel by the ratio of the two stages' averages before it's blended. The ratio is measured on the
/// GPU as part of the render.
nonisolated final class DenoiseStageFilter: CIFilter {
    @objc dynamic var inputImage: CIImage?
    let denoised: DenoiseStore.Denoised
    /// The share of the noise taken out (``PhotoAdjustments/Denoise/strength(_:)``).
    let strength: Double
    let next: CIFilter?

    init(denoised: DenoiseStore.Denoised, strength: Double, next: CIFilter?) {
        self.denoised = denoised
        self.strength = strength
        self.next = next
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var outputImage: CIImage? {
        guard let input = inputImage else { return nil }
        let blended = Self.blend(input, denoised: denoised, strength: strength)
        guard let next else { return blended }
        next.setValue(blended, forKey: kCIInputImageKey)
        return next.outputImage
    }

    /// `input` moved toward `denoised` by `strength`.
    static func blend(_ input: CIImage, denoised: DenoiseStore.Denoised, strength: Double) -> CIImage {
        let extent = input.extent
        guard strength > 0, !extent.isEmpty, !extent.isInfinite else { return input }
        let mean = input.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: extent)]).clampedToExtent()
        let reference = denoised.referenceMean
        return kernel.apply(extent: extent, arguments: [
            input, denoised.image(for: extent), mean, CIVector(x: CGFloat(reference.x), y: CGFloat(reference.y), z: CGFloat(reference.z)),
            denoised.encodingScale, strength,
        ]) ?? input
    }

    private static let library: Data? = Bundle.main.url(forResource: "default", withExtension: "metallib")
        .flatMap { try? Data(contentsOf: $0) }

    private static let kernel: CIColorKernel = {
        guard let library, let kernel = try? CIColorKernel(functionName: "denoiseBlend", fromMetalLibraryData: library) else {
            fatalError("The Core Image kernel denoiseBlend is missing from the app's Metal library.")
        }
        return kernel
    }()
}

/// Keeps the image a RAW engine's linear stage is given, so AI Denoise can render it on its own.
nonisolated final class StageCapture: CIFilter {
    @objc dynamic var inputImage: CIImage?
    private(set) var captured: CIImage?

    override var outputImage: CIImage? {
        captured = inputImage
        return inputImage
    }
}
