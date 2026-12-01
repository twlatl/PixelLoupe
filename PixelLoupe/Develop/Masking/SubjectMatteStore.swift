import Accelerate
import CoreImage
import CryptoKit
import Foundation
import Vision

/// The subject Vision finds in a photo, for Subject and Background masks (see ADR 0003), the people in it, for
/// Portrait Lighting (RAW-213), and its sky and depth, for Sky and Depth Range masks (RAW-318).
///
/// Finding it takes a moment, so it is found once per photo and kept: in memory, and on disk in the app's
/// caches, never in the catalog. It is found on the photo after Lens Corrections, Rotate/Flip and Transform
/// (the frame masks are placed on) and before any tone or color edits, so it is keyed by the file and those
/// settings: changing Exposure leaves it alone, changing the geometry finds it again. Settings pasted onto
/// another photo find that photo's subject, since the file is part of the key.
///
/// Rendering off the main thread (thumbnails, exports, the Navigator) waits for it, so they always show the
/// mask. Develop's preview draws on the main thread, so it asks without waiting: the subject is found in the
/// background and `didFind` is posted when it's ready, to draw again.
nonisolated final class SubjectMatteStore: @unchecked Sendable {
    /// Posted on the main thread when a photo's subject has been found (or found to be missing).
    static let didFind = Notification.Name("PixelLoupe.SubjectMatteStore.didFind")

    static let shared = SubjectMatteStore(directory: defaultDirectory)

    static var defaultDirectory: URL {
        URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "PixelLoupe").appending(path: "SubjectMattes")
    }

    /// The long edge of the image Vision looks at; the mask is scaled from it to whatever size renders.
    static let detectionLongEdge: CGFloat = 1536

    /// Where the subject is: white over the subject, black elsewhere. Rows are from the top.
    /// Immutable once made (`CIImage` is), so it can be handed between threads.
    struct Matte: @unchecked Sendable {
        var width: Int
        var height: Int
        var bytes: Data
        /// The matte as an image `width` × `height` from the origin; nil when no subject was found.
        let image: CIImage?

        init(width: Int, height: Int, bytes: Data) {
            self.width = width
            self.height = height
            self.bytes = bytes
            image = width > 0 && height > 0 && bytes.count == width * height
                ? CIImage(bitmapData: bytes, bytesPerRow: width, size: CGSize(width: width, height: height), format: .L8, colorSpace: nil)
                : nil
        }

        static let noSubject = Matte(width: 0, height: 0, bytes: Data())
        var hasSubject: Bool { image != nil }
    }

    enum Status: Equatable, Sendable {
        case finding, found, noSubject
    }

    /// What's found: every foreground subject (people, pets, things), only the people, the sky (``SkyFinder``), or
    /// the depth: estimated (``DepthMap``) or the camera's own from the file.
    enum Kind: Sendable {
        case subject, person, sky, depth, deviceDepth

        /// In the key for everything but the subject, so subjects keep the keys (and files) they had before the
        /// others were found; with the finder's version where it has one.
        var keyName: String? {
            switch self {
            case .subject: nil
            case .person: "person"
            case .sky: "sky-\(SkyFinder.version)-\(SkyModel.shared.identifier)"
            case .depth: "depth-\(DepthMap.version)-sky-\(SkyFinder.version)-\(SkyModel.shared.identifier)"
            case .deviceDepth: "deviceDepth-\(DepthMap.version)"
            }
        }
    }

    let directory: URL
    private let detect: @Sendable (CGImage) -> Matte?
    private let detectPeople: @Sendable (CGImage) -> Matte?
    private let detectSky: @Sendable (CGImage, Matte?, Matte?) -> Matte?
    private let estimateDepth: @Sendable (CGImage, Matte?) -> Matte?
    private let lock = NSLock()
    private var mattes: [String: Matte] = [:]
    /// Keys most recently used last, to keep memory to a few dozen photos.
    private var recent: [String] = []
    private var finding: [String: DispatchGroup] = [:]
    /// Keys being found in the background, so a preview that redraws meanwhile doesn't ask again.
    private var scheduled: Set<String> = []
    /// Where background finds run: Vision blocks its thread, and finds that blocked Swift's cooperative pool, one per
    /// redraw waiting on the first, filled it until Vision (and MapKit, and the app) stalled, as AI Denoise's did.
    private static let queue = RenderQueue(label: "net.pixegen.PixelLoupe.render.subject-mattes")
    private static let memoryLimit = 24

    /// `detect` finds the subject in an image, `detectPeople` the people, `detectSky` the sky (given the subject and the
    /// sky model's sky) and
    /// `estimateDepth` the depth (given the sky), or return nil when they couldn't look (which isn't kept, so it's tried again).
    init(directory: URL, detect: @escaping @Sendable (CGImage) -> Matte? = SubjectMatteStore.detectWithVision,
         detectPeople: @escaping @Sendable (CGImage) -> Matte? = SubjectMatteStore.detectPeopleWithVision,
         detectSky: @escaping @Sendable (CGImage, Matte?, Matte?) -> Matte? = SkyFinder.find(in:subject:model:),
         estimateDepth: @escaping @Sendable (CGImage, Matte?) -> Matte? = DepthMap.estimate(in:sky:)) {
        self.directory = directory
        self.detect = detect
        self.detectPeople = detectPeople
        self.detectSky = detectSky
        self.estimateDepth = estimateDepth
    }

    // MARK: - Asking

    /// The subject of `source`'s photo with `adjustments`' geometry. Waiting finds it now if it must (off the
    /// main thread); otherwise nil until it's found in the background.
    func matte(for source: DevelopSource, adjustments: PhotoAdjustments, kind: Kind = .subject, waiting: Bool) -> Matte? {
        let request = Request(source: source, adjustments: adjustments, kind: kind)
        if let matte = remembered(request.key) { return matte }
        if waiting { return find(request) }
        findInBackground(key: request.key) { [self] in _ = find(request) }
        return nil
    }

    /// The subject pulled onto the photo's own edges (``GuidedMatte``), for Rim Light (RAW-203), so hair and fine
    /// edges are lit rather than the blur around them. Found after the plain matte, and kept the same way.
    func refinedMatte(for source: DevelopSource, adjustments: PhotoAdjustments, kind: Kind = .subject, waiting: Bool) -> Matte? {
        let request = Request(source: source, adjustments: adjustments, kind: kind)
        if let matte = remembered(Self.refinedKey(request)) { return matte }
        if waiting { return findRefined(request) }
        findInBackground(key: Self.refinedKey(request)) { [self] in _ = findRefined(request) }
        return nil
    }

    /// Runs `find` on ``queue``, once per key however often it's asked meanwhile, then tells the views it's found.
    private func findInBackground(key: String, _ find: @escaping @Sendable () -> Void) {
        guard lock.withLock({ scheduled.insert(key).inserted }) else { return }
        Task.detached(priority: .userInitiated) { [self] in
            _ = try? await Self.queue.run { [self] in
                find()
                lock.withLock { _ = scheduled.remove(key) }
            }
            await MainActor.run { NotificationCenter.default.post(name: Self.didFind, object: self) }
        }
    }

    /// Whether the subject is known yet, for the Masking and Lighting panels (doesn't wait, or start finding it).
    func status(for source: DevelopSource, adjustments: PhotoAdjustments, kind: Kind = .subject, refined: Bool = false) -> Status {
        let request = Request(source: source, adjustments: adjustments, kind: kind)
        guard let matte = remembered(refined ? Self.refinedKey(request) : request.key) else { return .finding }
        return matte.hasSubject ? .found : .noSubject
    }

    private static func refinedKey(_ request: Request) -> String { request.key + "-refined" }

    private func remembered(_ key: String) -> Matte? {
        lock.withLock {
            guard let matte = mattes[key] else { return nil }
            recent.removeAll { $0 == key }
            recent.append(key)
            return matte
        }
    }

    private func remember(_ matte: Matte, for key: String) {
        lock.withLock {
            mattes[key] = matte
            recent.removeAll { $0 == key }
            recent.append(key)
            while recent.count > Self.memoryLimit { mattes[recent.removeFirst()] = nil }
        }
    }

    // MARK: - Finding

    /// What identifies a subject: the file, the geometry it's found on, and what's looked for.
    struct Request: Sendable {
        var url: URL
        var isSmartPreview: Bool
        var geometry: PhotoAdjustments
        var kind: Kind

        init(source: DevelopSource, adjustments: PhotoAdjustments, kind: Kind = .subject) {
            self.kind = kind
            url = source.url
            isSmartPreview = source.isSmartPreview
            var geometry = PhotoAdjustments()
            geometry.lens = adjustments.lens
            geometry.orientation = adjustments.orientation
            geometry.transform = adjustments.transform
            self.geometry = geometry
        }

        var key: String {
            struct Identity: Encodable {
                var version = 1
                var path: String
                var isSmartPreview: Bool
                var lens: PhotoAdjustments.LensCorrections
                var orientation: PhotoAdjustments.Orientation
                var transform: PhotoAdjustments.Transform
                /// Not for subjects, so they keep the keys (and files) they had before people were found.
                var kind: String?
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let identity = Identity(path: url.path(percentEncoded: false), isSmartPreview: isSmartPreview,
                                    lens: geometry.lens, orientation: geometry.orientation, transform: geometry.transform,
                                    kind: kind.keyName)
            let data = (try? encoder.encode(identity)) ?? Data(url.path(percentEncoded: false).utf8)
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Finds the subject (or reads it from disk), once however many renders ask at the same time.
    private func find(_ request: Request) -> Matte? {
        find(key: request.key) { [self] in
            if request.kind == .deviceDepth { return Self.deviceDepth(for: request) }
            guard let image = Self.detectionImage(for: request) else { return nil }
            switch request.kind {
            case .subject: return detect(image)
            case .person: return detectPeople(image)
            case .sky:
                // Found with the subject, which is never sky (found first, and kept for Subject masks).
                var subjectRequest = request
                subjectRequest.kind = .subject
                let subject = find(subjectRequest)
                // And with the sky model's sky, once it's been downloaded.
                return detectSky(image, subject?.hasSubject == true ? subject : nil, SkyModel.shared.sky(in: image))
            case .depth:
                // Estimated with the sky, which is found first (and kept for Sky masks).
                var skyRequest = request
                skyRequest.kind = .sky
                guard let sky = find(skyRequest) else { return nil }
                return estimateDepth(image, sky.hasSubject ? sky : nil)
            case .deviceDepth: return nil
            }
        }
    }

    /// The file's own depth map on the detection frame, or `.noSubject` when it has none.
    private static func deviceDepth(for request: Request) -> Matte? {
        guard !request.isSmartPreview, DepthMap.hasDeviceDepth(request.url),
              let source = DevelopSource(url: request.url) else { return .noSubject }
        let frame = source.frameSize(request.geometry), scale = source.scale(toFit: detectionLongEdge)
        let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        return DepthMap.deviceDepth(url: request.url, geometry: request.geometry, size: size) ?? .noSubject
    }

    // MARK: - Masks

    /// What `adjustments`' masks need found in the photo, placed for ``LocalAdjustmentRenderer``: waiting finds
    /// them now if it must; otherwise those not yet found are left out and found in the background.
    func maskSources(for source: DevelopSource, adjustments: PhotoAdjustments, waiting: Bool) -> LocalAdjustmentRenderer.Sources {
        let needs = adjustments.masks.filter(\.isActive).reduce(into: PhotoAdjustments.MaskNeeds()) { $0.formUnion($1.needs) }
        return maskSources(for: source, adjustments: adjustments, needs: needs, waiting: waiting)
    }

    func maskSources(for source: DevelopSource, adjustments: PhotoAdjustments, needs: PhotoAdjustments.MaskNeeds,
                     waiting: Bool) -> LocalAdjustmentRenderer.Sources {
        func image(_ kind: Kind) -> CIImage? { matte(for: source, adjustments: adjustments, kind: kind, waiting: waiting)?.image }
        var sources = LocalAdjustmentRenderer.Sources()
        if needs.contains(.subject) { sources.subject = image(.subject) }
        if needs.contains(.sky) { sources.sky = image(.sky) }
        if needs.contains(.depth) { sources.depth = image(.depth) }
        if needs.contains(.deviceDepth), !source.isSmartPreview, DepthMap.hasDeviceDepth(source.url) { sources.deviceDepth = image(.deviceDepth) }
        return sources
    }

    /// The refined subject: the plain one pulled onto the detection image's edges.
    private func findRefined(_ request: Request) -> Matte? {
        find(key: Self.refinedKey(request)) { [self] in
            guard let matte = find(request) else { return nil }
            guard matte.hasSubject else { return matte }
            guard let guide = Self.detectionImage(for: request) else { return nil }
            return Self.refined(matte, guide: guide)
        }
    }

    /// `matte` refined against `guide` (the image it was found in), at the matte's size.
    static func refined(_ matte: Matte, guide: CGImage) -> Matte? {
        let width = matte.width, height = matte.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(guide, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Both rows from the top: the context's memory starts at the image's top row, as the matte's bytes do.
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        var levels = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { levels[y * width + x] = Float(pixels[y * context.bytesPerRow + x]) / 255 }
        }
        let mask = matte.bytes.map { Float($0) / 255 }
        let radius = max(2, Int((Double(max(width, height)) * 0.008).rounded()))
        let filtered = GuidedMatte.filter(mask: mask, guide: levels, width: width, height: height, radius: radius, epsilon: 1e-4)
        return Matte(width: width, height: height, bytes: Data(filtered.map { UInt8(min(255, max(0, $0 * 255 + 0.5))) }))
    }

    /// Finds the matte for `key` with `make` (or reads it from disk), once however many renders ask at the same time.
    private func find(key: String, make: () -> Matte?) -> Matte? {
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
        if let matte = remembered(key) { return matte }
        if let matte = read(key) {
            remember(matte, for: key)
            return matte
        }
        guard let matte = make() else { return nil }
        write(matte, for: key)
        remember(matte, for: key)
        return matte
    }

    /// The photo with only its geometry applied, `detectionLongEdge` on its long edge.
    static func detectionImage(for request: Request) -> CGImage? {
        let source = request.isSmartPreview ? DevelopSource(smartPreview: request.url) : DevelopSource(url: request.url)
        guard let source else { return nil }
        let image = source.image(with: request.geometry, scale: source.scale(toFit: detectionLongEdge))
        guard !image.extent.isEmpty, !image.extent.isInfinite, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return PhotoRenderer.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
    }

    /// Vision's foreground instance mask: every subject it finds, together.
    @Sendable static func detectWithVision(_ image: CGImage) -> Matte? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty,
              let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        else { return .noSubject }
        return matte(from: buffer)
    }

    /// Vision's person segmentation (the model behind Core Image's person segmentation), at its most accurate,
    /// scaled to the image. A mask with hardly anyone in it is no person.
    @Sendable static func detectPeopleWithVision(_ image: CGImage) -> Matte? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent32Float
        let handler = VNImageRequestHandler(cgImage: image)
        do { try handler.perform([request]) } catch { return nil }
        guard let buffer = request.results?.first?.pixelBuffer, let mask = matte(from: buffer),
              let matte = scaled(mask, width: image.width, height: image.height) else { return nil }
        return hasPerson(matte) ? matte : .noSubject
    }

    /// The share of the frame a person must cover to count as found.
    static let minimumPersonShare = 0.001

    /// Whether at least `minimumPersonShare` of `matte` is more person than not.
    static func hasPerson(_ matte: Matte) -> Bool {
        guard matte.hasSubject else { return false }
        let covered = matte.bytes.reduce(0) { $0 + ($1 >= 128 ? 1 : 0) }
        return Double(covered) >= Double(matte.bytes.count) * minimumPersonShare
    }

    /// `matte` resampled to `width` × `height`.
    static func scaled(_ matte: Matte, width: Int, height: Int) -> Matte? {
        guard matte.hasSubject, width > 0, height > 0 else { return nil }
        if matte.width == width, matte.height == height { return matte }
        var input = matte.bytes
        var output = Data(count: width * height)
        let error = input.withUnsafeMutableBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                var source = vImage_Buffer(data: inputBytes.baseAddress, height: vImagePixelCount(matte.height),
                                           width: vImagePixelCount(matte.width), rowBytes: matte.width)
                var destination = vImage_Buffer(data: outputBytes.baseAddress, height: vImagePixelCount(height),
                                                width: vImagePixelCount(width), rowBytes: width)
                return vImageScale_Planar8(&source, &destination, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return error == kvImageNoError ? Matte(width: width, height: height, bytes: output) : nil
    }

    /// A one-component float mask (rows from the top) as 8-bit gray.
    static func matte(from buffer: CVPixelBuffer) -> Matte? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), width > 0, height > 0 else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var bytes = Data(capacity: width * height)
        var row = [Float](repeating: 0, count: width), gray = [UInt8](repeating: 0, count: width)
        for y in 0..<height {
            let source = UnsafeBufferPointer(start: (base + y * rowBytes).assumingMemoryBound(to: Float.self), count: width)
            vDSP.multiply(255, vDSP.clip(source, to: 0...1), result: &row)
            vDSP.convertElements(of: row, to: &gray, rounding: .towardNearestInteger)
            bytes.append(contentsOf: gray)
        }
        return Matte(width: width, height: height, bytes: bytes)
    }

    // MARK: - Disk

    /// A matte file: width and height (32-bit little-endian), then the gray bytes; compressed (LZFSE).
    private func url(for key: String) -> URL { directory.appending(path: "\(key).matte") }

    private func read(_ key: String) -> Matte? {
        guard let compressed = try? Data(contentsOf: url(for: key)),
              let data = try? (compressed as NSData).decompressed(using: .lzfse) as Data, data.count >= 8
        else { return nil }
        let width = Int(data[0..<4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
        let height = Int(data[4..<8].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
        guard data.count == 8 + width * height else { return nil }
        return width == 0 ? .noSubject : Matte(width: width, height: height, bytes: data.subdata(in: 8..<data.count))
    }

    private func write(_ matte: Matte, for key: String) {
        var data = Data()
        withUnsafeBytes(of: UInt32(matte.width).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(matte.height).littleEndian) { data.append(contentsOf: $0) }
        data.append(matte.bytes)
        guard let compressed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? compressed.write(to: url(for: key), options: .atomic)
    }
}
