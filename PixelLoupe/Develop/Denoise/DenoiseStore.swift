import CoreImage
import CryptoKit
import Foundation
import ImageIO

/// AI Denoise's denoised pixels (RAW-316), made once per photo and kept in the app's caches, never in the catalog
/// (see ADR 0005).
///
/// The model runs on the RAW engine's linear stage as decoded at As Shot white balance, no exposure and no noise
/// reduction, at full resolution. White balance and exposure are applied before that stage, so the stage filter carries
/// the denoised pixels to the photo's own settings (``DenoiseStageFilter``), and Amount only blends: no edit runs the
/// model again. It's keyed by the file, whether it's the Smart Preview, whether the camera's lens profile is applied
/// (which may change the stage's geometry), and the model.
///
/// Rendering off the main thread (thumbnails, exports) waits for it once the model is downloaded. Develop's preview
/// doesn't: it draws without it, the photo is denoised in the background, and `didDenoise` makes it draw again.
nonisolated final class DenoiseStore: @unchecked Sendable {
    /// Posted on the main thread when a photo has been denoised, or couldn't be.
    static let didDenoise = Notification.Name("PixelLoupe.DenoiseStore.didDenoise")
    /// Posted on the main thread as a photo's denoising gets further (every few percent).
    static let didProgress = Notification.Name("PixelLoupe.DenoiseStore.didProgress")

    static let shared = DenoiseStore(directory: defaultDirectory, model: .shared)

    static var defaultDirectory: URL {
        URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "PixelLoupe").appending(path: "Denoised")
    }

    /// The disk cache is trimmed to this, oldest first.
    static let diskLimit: Int64 = 4 << 30
    /// The long edge of the copy kept in memory for renders that small or smaller.
    static let previewLongEdge: CGFloat = 2048
    private static let memoryLimit = 3

    /// A photo's denoised stage, ready for the stage filter: linear, multiplied by `encodingScale` (so 1 is where the
    /// model's input clipped). Immutable, so it can be handed between threads.
    struct Denoised: @unchecked Sendable {
        /// At the stage's full size, from the origin.
        let full: CIImage
        /// The same, at most ``previewLongEdge`` on its long edge, in memory.
        let preview: CIImage
        let encodingScale: Float
        let referenceMean: SIMD3<Float>

        /// The denoised stage at the size of a stage with `extent`.
        func image(for extent: CGRect) -> CIImage {
            let source = extent.width <= preview.extent.width && extent.height <= preview.extent.height ? preview : full
            let sx = extent.width / source.extent.width, sy = extent.height / source.extent.height
            let scaled: CIImage
            if sx < 0.5 {
                // Shrinking a lot: Lanczos, so the smooth result doesn't alias.
                let filter = CIFilter(name: "CILanczosScaleTransform", parameters: [
                    kCIInputImageKey: source, kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy,
                ])
                scaled = filter?.outputImage ?? source.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            } else {
                scaled = source.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            }
            let placed = scaled.transformed(by: CGAffineTransform(translationX: extent.minX - scaled.extent.minX, y: extent.minY - scaled.extent.minY))
            return placed.clampedToExtent().cropped(to: extent)
        }
    }

    enum Status: Equatable, Sendable {
        /// Not a RAW photo: Denoise doesn't apply.
        case notRaw
        /// The app has nowhere to download the model from.
        case unavailable
        case downloading(progress: Double)
        case modelFailed(String)
        /// `progress` is the share of the photo done, 0…1.
        case denoising(progress: Double)
        case denoised
        case failed
    }

    let directory: URL
    let model: DenoiseModel
    /// The tile denoiser the model runs as; the model itself unless a test swaps it.
    var denoiser: any TileDenoising
    private let lock = NSLock()
    /// Only one photo is denoised at a time: it takes the GPU and a few hundred megabytes.
    private let runLock = NSLock()
    private var images: [String: Denoised] = [:]
    private var recent: [String] = []
    private var finding: [String: DispatchGroup] = [:]
    /// Photos that couldn't be denoised, so renders don't keep trying.
    private var failures: Set<String> = []
    /// Photos waiting to be denoised in the background for the preview.
    private var scheduled: Set<String> = []
    /// How far the photos being denoised have got, 0…1.
    private var progress: [String: Double] = [:]
    /// Where the preview's photos are denoised: one at a time, off the cooperative pool.
    private static let queue = RenderQueue(label: "net.pixegen.PixelLoupe.render.denoise")
    private static let context = CIContext(options: [.cacheIntermediates: false])

    init(directory: URL, model: DenoiseModel, denoiser: (any TileDenoising)? = nil) {
        self.directory = directory
        self.model = model
        self.denoiser = denoiser ?? model
    }

    /// Whether denoising can go ahead: the model is downloaded, or a test's stand-in is used.
    private var isReady: Bool { !(denoiser is DenoiseModel) || model.isAvailable }

    // MARK: - Asking

    /// `source`'s denoised stage, when `adjustments` apply Denoise to a RAW photo. Waiting denoises it now if it must (off
    /// the main thread); otherwise nil until it's ready. Starts downloading the model if it isn't there.
    func denoised(for source: DevelopSource, adjustments: PhotoAdjustments, waiting: Bool) -> Denoised? {
        guard source.isRaw, adjustments.denoise.isActive else { return nil }
        guard isReady else {
            if model.state == .notDownloaded { model.download() }
            return nil
        }
        let request = Request(source: source, adjustments: adjustments, model: model.identifier)
        let key = request.key
        if let denoised = remembered(key) { return denoised }
        if lock.withLock({ failures.contains(key) }) { return nil }
        if waiting { return find(request) }
        // Once per photo, however often the preview redraws meanwhile, and on a thread of its own: tasks that blocked
        // until it was done filled Swift's cooperative pool, and Core ML's GPU work and the app then stalled (as RAW-256's
        // renders did).
        guard lock.withLock({ scheduled.insert(key).inserted }) else { return nil }
        Task.detached(priority: .userInitiated) { [self] in
            _ = try? await Self.queue.run { [self] in
                _ = find(request)
                lock.withLock { _ = scheduled.remove(key) }
            }
            await MainActor.run { NotificationCenter.default.post(name: Self.didDenoise, object: self) }
        }
        return nil
    }

    /// Where `source`'s photo stands, for the Denoise section (doesn't wait, or start denoising).
    func status(for source: DevelopSource, adjustments: PhotoAdjustments) -> Status {
        guard source.isRaw else { return .notRaw }
        if denoiser is DenoiseModel {
            switch model.state {
            case .unavailable: return .unavailable
            case .notDownloaded: return .downloading(progress: 0)
            case .downloading(let progress): return .downloading(progress: progress)
            case .failed(let message): return .modelFailed(message)
            case .ready: break
            }
        }
        let key = Request(source: source, adjustments: adjustments, model: model.identifier).key
        if remembered(key) != nil { return .denoised }
        return lock.withLock { failures.contains(key) ? .failed : .denoising(progress: progress[key] ?? 0) }
    }

    private func remembered(_ key: String) -> Denoised? {
        lock.withLock {
            guard let denoised = images[key] else { return nil }
            recent.removeAll { $0 == key }
            recent.append(key)
            return denoised
        }
    }

    private func remember(_ denoised: Denoised, for key: String) {
        lock.withLock {
            images[key] = denoised
            recent.removeAll { $0 == key }
            recent.append(key)
            while recent.count > Self.memoryLimit { images[recent.removeFirst()] = nil }
        }
    }

    // MARK: - Denoising

    /// What identifies a photo's denoised stage.
    struct Request: Sendable {
        var url: URL
        var isSmartPreview: Bool
        var builtInLens: Bool
        var model: String

        init(source: DevelopSource, adjustments: PhotoAdjustments, model: String) {
            url = source.url
            isSmartPreview = source.isSmartPreview
            builtInLens = source.isBuiltInLensProfileApplied(adjustments)
            self.model = model
        }

        var key: String {
            struct Identity: Encodable {
                var version = 1
                var path: String
                var isSmartPreview: Bool
                var builtInLens: Bool
                var model: String
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let identity = Identity(path: url.path(percentEncoded: false), isSmartPreview: isSmartPreview, builtInLens: builtInLens, model: model)
            let data = (try? encoder.encode(identity)) ?? Data(url.path(percentEncoded: false).utf8)
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Denoises the photo (or reads it from disk), once however many renders ask at the same time.
    private func find(_ request: Request) -> Denoised? {
        let key = request.key
        let (group, isFinding) = lock.withLock { () -> (DispatchGroup, Bool) in
            if let group = finding[key] { return (group, false) }
            let group = DispatchGroup()
            group.enter()
            finding[key] = group
            return (group, true)
        }
        guard isFinding else {
            group.wait()
            return remembered(key)
        }
        defer {
            lock.withLock { finding[key] = nil }
            group.leave()
        }
        if let denoised = remembered(key) { return denoised }
        if let denoised = read(key) {
            remember(denoised, for: key)
            return denoised
        }
        defer { lock.withLock { progress[key] = nil } }
        guard let result = runLock.withLock({ LargeStack.run { denoise(request, key: key) } }), write(result, for: key), let denoised = read(key) else {
            _ = lock.withLock { failures.insert(key) }
            return nil
        }
        remember(denoised, for: key)
        return denoised
    }

    /// Runs the model over the photo's stage, telling the Denoise section how far it's got.
    private func denoise(_ request: Request, key: String) -> AIDenoiser.Result? {
        let source = request.isSmartPreview ? DevelopSource(smartPreview: request.url) : DevelopSource(url: request.url)
        guard let stage = source?.denoiseStage(builtInLens: request.builtInLens) else { return nil }
        var posted = 0.0
        return AIDenoiser.run(stage, denoiser: denoiser, context: Self.context, progress: { [self] done in
            lock.withLock { progress[key] = done }
            guard done - posted >= 0.02 || done >= 1 else { return }
            posted = done
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didProgress, object: self) }
        })
    }

    // MARK: - Disk

    /// The model's output as a 10-bit HEIF (sRGB-encoded, as the model made it), and what it was made from as JSON.
    private func imageURL(for key: String) -> URL { directory.appending(path: "\(key).heic") }
    private func infoURL(for key: String) -> URL { directory.appending(path: "\(key).json") }

    private struct Info: Codable {
        var encodingScale: Float
        var referenceMean: [Float]
    }

    private func write(_ result: AIDenoiser.Result, for key: String) -> Bool {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB), let image = AIDenoiser.cgImage(of: result) else { return false }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let heif = try? Self.context.heif10Representation(of: CIImage(cgImage: image), colorSpace: sRGB, options: [quality: 0.95]),
              let info = try? JSONEncoder().encode(Info(encodingScale: result.encodingScale,
                                                        referenceMean: [result.referenceMean.x, result.referenceMean.y, result.referenceMean.z]))
        else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try heif.write(to: imageURL(for: key), options: .atomic)
            try info.write(to: infoURL(for: key), options: .atomic)
        } catch {
            return false
        }
        trim()
        return true
    }

    private func read(_ key: String) -> Denoised? {
        guard let data = try? Data(contentsOf: infoURL(for: key)), let info = try? JSONDecoder().decode(Info.self, from: data),
              info.referenceMean.count == 3, info.encodingScale > 0,
              let full = CIImage(contentsOf: imageURL(for: key)), !full.extent.isEmpty
        else { return nil }
        // Linear, as the stage is: Core Image decodes the sRGB file into its working space.
        let image = full.transformed(by: CGAffineTransform(translationX: -full.extent.minX, y: -full.extent.minY))
        guard let preview = Self.preview(of: image) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: imageURL(for: key).path)
        return Denoised(full: image, preview: preview, encodingScale: info.encodingScale,
                        referenceMean: SIMD3(info.referenceMean[0], info.referenceMean[1], info.referenceMean[2]))
    }

    /// `image` at most ``previewLongEdge`` on its long edge, rendered into memory (half floats, working space).
    private static func preview(of image: CIImage) -> CIImage? {
        let extent = image.extent
        let scale = min(1, previewLongEdge / max(extent.width, extent.height))
        let small = scale < 1
            ? image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            : image
        let bounds = small.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        guard width > 0, height > 0 else { return nil }
        var pixels = Data(count: width * height * 8)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(small, toBitmap: buffer.baseAddress!, rowBytes: width * 8, bounds: bounds, format: .RGBAh, colorSpace: nil)
        }
        return CIImage(bitmapData: pixels, bytesPerRow: width * 8, size: CGSize(width: width, height: height), format: .RGBAh, colorSpace: nil)
    }

    /// Deletes the least recently used denoised photos until the cache is within ``diskLimit``.
    private func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
            .filter({ $0.pathExtension == "heic" }) else { return }
        var entries = files.compactMap { url -> (url: URL, size: Int64, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        entries.sort { $0.date < $1.date }
        while total > Self.diskLimit, entries.count > 1 {
            let oldest = entries.removeFirst()
            try? FileManager.default.removeItem(at: oldest.url)
            try? FileManager.default.removeItem(at: oldest.url.deletingPathExtension().appendingPathExtension("json"))
            total -= oldest.size
        }
    }
}
