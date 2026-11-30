import CoreImage
import Foundation
import simd
import Testing
@testable import PixelLoupe

/// A stand-in for the model: a 5 × 5 box blur of each plane, which takes most of the noise out of a flat field.
nonisolated struct BoxBlurTiles: TileDenoising {
    var tileSide = 64
    /// Counts the tiles denoised, across copies.
    let calls = Counter()

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    func denoise(_ tile: UnsafeMutableBufferPointer<Float>) -> Bool {
        calls.add()
        let n = tileSide, source = Array(tile)
        for c in 0..<3 {
            for y in 0..<n {
                for x in 0..<n {
                    var sum: Float = 0, count: Float = 0
                    for dy in -2...2 {
                        for dx in -2...2 {
                            let sx = x + dx, sy = y + dy
                            guard sx >= 0, sx < n, sy >= 0, sy < n else { continue }
                            sum += source[c * n * n + sy * n + sx]
                            count += 1
                        }
                    }
                    tile[c * n * n + y * n + x] = sum / count
                }
            }
        }
        return true
    }
}

/// A seeded random number generator, so noisy fixtures are the same every run.
nonisolated struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Leaves tiles as they are, to check the tiling puts every pixel back where it came from.
nonisolated struct IdentityTiles: TileDenoising {
    var tileSide = 32
    func denoise(_ tile: UnsafeMutableBufferPointer<Float>) -> Bool { true }
}

@Suite("AI Denoise (RAW-316)")
struct DenoiseTests {
    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false])
    private var context: CIContext { Self.context }

    // MARK: Settings

    @Test("Denoise is off by default, round-trips, and older settings decode without it")
    func settings() throws {
        #expect(!PhotoAdjustments.Denoise().isActive)
        var edited = PhotoAdjustments()
        edited.denoise.amount = 0.5
        #expect(edited.denoise.isActive)
        let data = try #require(edited.encoded)
        #expect(PhotoAdjustments(data: data) == edited)
        let older = try JSONDecoder().decode(PhotoAdjustments.self, from: Data(#"{"sharpen":{"intensity":0.3}}"#.utf8))
        #expect(older.denoise == PhotoAdjustments.Denoise())
        let partial = try JSONDecoder().decode(PhotoAdjustments.self, from: Data(#"{"denoise":{"amount":0.4}}"#.utf8))
        #expect(partial.denoise.isEnabled && partial.denoise.amount == 0.4)
        edited.denoise.isEnabled = false
        #expect(!edited.denoise.isActive)
    }

    @Test("Amount's strength: none at 0, three quarters at 50, all at 100")
    func strength() {
        #expect(PhotoAdjustments.Denoise.strength(0) == 0)
        #expect(PhotoAdjustments.Denoise.strength(0.5) == 0.75)
        #expect(PhotoAdjustments.Denoise.strength(1) == 1)
        #expect(PhotoAdjustments.Denoise.strength(2) == 1)
        #expect(PhotoAdjustments.Denoise.strength(0.2) > 0.2)
    }

    @Test("Copy Settings lists Denoise under Detail and carries it")
    func copySettings() {
        let detail = DevelopSetting.groups.first { $0.title == "Detail" }
        #expect(detail?.settings == [.sharpening, .noiseReduction, .denoise])
        #expect(DevelopSetting.defaultSelection.contains(.denoise))
        var source = PhotoAdjustments()
        source.denoise.amount = 0.6
        #expect(DevelopSetting.apply([.denoise], from: source, to: PhotoAdjustments()).denoise.amount == 0.6)
        #expect(DevelopSetting.apply([.sharpening], from: source, to: PhotoAdjustments()).denoise.amount == 0)
    }

    @Test("A preset's Detail section carries Denoise in PixelLoupe's own setting")
    func preset() throws {
        var adjustments = PhotoAdjustments()
        adjustments.denoise.amount = 0.7
        let settings = PresetWriter.settings(for: adjustments, sections: [.detail])
        guard case .text(let text)? = settings[DenoisePreset.key] else { Issue.record("not written"); return }
        #expect(DenoisePreset.denoise(text) == adjustments.denoise)
        #expect(PresetWriter.settings(for: adjustments, sections: [.effects])[DenoisePreset.key] == nil)

        let data = PresetWriter.xmp(name: "Clean", group: "User Presets", settings: settings)
        let preset = try #require(DevelopPreset.parse(data, url: URL(filePath: "/tmp/Clean.xmp"), defaultGroup: "User Presets"))
        #expect(PresetSection.sections(of: preset.settingKeys) == [.detail])
        var photo = PhotoAdjustments()
        photo.light.exposure = 0.5
        let applied = preset.applied(to: photo, isRaw: true)
        #expect(applied.denoise == adjustments.denoise && applied.light.exposure == 0.5)
    }

    @Test("The Denoise note says where the model and the photo stand")
    func note() {
        typealias Panel = AdjustmentsPanelViewController
        #expect(Panel.denoiseNote(.notRaw, isApplied: false) == "Denoise works on RAW photos.")
        #expect(Panel.denoiseNote(.denoising(progress: 0.3), isApplied: true) == "Denoising…")
        #expect(Panel.denoiseNote(.denoising(progress: 0.3), isApplied: false) == nil)
        // The bar beside the title: filled as far as the download or the denoising has got, hidden otherwise.
        #expect(Panel.denoiseProgress(.denoising(progress: 0.3), isApplied: true) == 0.3)
        #expect(Panel.denoiseProgress(.downloading(progress: 0.6), isApplied: true) == 0.6)
        #expect(Panel.denoiseProgress(.denoising(progress: 0.3), isApplied: false) == nil)
        #expect(Panel.denoiseProgress(.denoised, isApplied: true) == nil)
        #expect(Panel.denoiseProgress(.notRaw, isApplied: true) == nil)
        #expect(Panel.denoiseNote(.downloading(progress: 0.42), isApplied: true) == "Downloading the denoise model… 42%")
        #expect(Panel.denoiseNote(.denoised, isApplied: true) == nil)
        #expect(Panel.denoiseNote(nil, isApplied: true) == nil)
    }

    // MARK: Tiling

    @Test("Tiles cover the photo, the last flush with the edge, and their ramps add up to 1")
    func tiling() {
        #expect(AIDenoiser.positions(100, side: 64, overlap: 8) == [0, 36])
        #expect(AIDenoiser.positions(40, side: 64, overlap: 8) == [0])
        #expect(AIDenoiser.positions(200, side: 64, overlap: 8) == [0, 56, 112, 136])
        let left = AIDenoiser.ramp(side: 64, overlap: 8, first: true, last: false)
        let right = AIDenoiser.ramp(side: 64, overlap: 8, first: false, last: true)
        #expect(left[0] == 1 && right[63] == 1)
        // Neighbours 56 apart overlap by 8: the weights there sum to 1.
        for t in 56..<64 { #expect(abs(left[t] + right[t - 56] - 1) < 1e-6) }
    }

    /// A linear stage with a gradient across and down (its data from the top row), so a flip or a misplaced tile shows.
    private func gradient(width: Int, height: Int) -> CIImage {
        var data = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                data[i] = 0.05 + 0.4 * Float(x) / Float(width)
                data[i + 1] = 0.05 + 0.4 * Float(y) / Float(height)
                data[i + 2] = 0.2
                data[i + 3] = 1
            }
        }
        return CIImage(bitmapData: data.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
    }

    @Test("A model that changes nothing gives the stage back, every pixel in its place")
    func identity() throws {
        let stage = gradient(width: 150, height: 90)
        let result = try #require(AIDenoiser.run(stage, denoiser: IdentityTiles(), context: context))
        #expect(result.width == 150 && result.height == 90)
        // Back to the stage's linear values: decode sRGB, divide by the encoding scale. Rows are from the top.
        func linear(_ x: Int, _ yFromTop: Int, _ c: Int) -> Float {
            let e = Float(result.pixels[(yFromTop * 150 + x) * 3 + c]) / 65535
            let l = e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4)
            return l / result.encodingScale
        }
        for (x, y) in [(0, 0), (149, 0), (31, 45), (32, 45), (75, 89), (149, 89)] {
            // The fixture's data starts at its top row, as the result's does.
            let expectedRed = 0.05 + 0.4 * Float(x) / 150, expectedGreen = 0.05 + 0.4 * Float(y) / 90
            #expect(abs(linear(x, y, 0) - expectedRed) < 0.002, "red at \(x), \(y)")
            #expect(abs(linear(x, y, 1) - expectedGreen) < 0.002, "green at \(x), \(y)")
        }
        // Nothing changed, so no correction.
        #expect(simd_length(result.referenceMean - AIDenoiser.mean(of: stage, context: context)) < 1e-3)
    }

    @Test("The encoding fits the bright end in 1, leaving only the brightest pixels to clip")
    func encodingScale() {
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let stage = CIImage(color: CIColor(red: 0.2, green: 0.1, blue: 0.05, colorSpace: linear)!).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        #expect(abs(AIDenoiser.brightEnd(of: stage, context: context) - 0.2) < 1e-3)
    }

    // MARK: On a RAW file

    /// A noisy linear DNG: mid gray with a seeded speckle, and a brighter patch on the right.
    private func noisyRaw(in directory: TemporaryDirectory, size: Int = 160) throws -> URL {
        var generator = SplitMix(seed: 7)
        let image = DNGFixtures.image(width: size, height: size) { x, _ in
            let base: Float = x < size / 2 ? 0.12 : 0.3
            func noise() -> Float { Float.random(in: -0.04...0.04, using: &generator) }
            return SIMD3(base + noise(), base + noise(), base + noise())
        }
        let url = directory.url.appending(path: "noisy-\(UUID().uuidString).dng")
        try LinearDNGWriter.write(image, metadata: DNGMetadata(make: "Sony", model: "ILCE-7M4", captureDate: Date(timeIntervalSince1970: 1_700_000_000)), to: url)
        return url
    }

    /// The standard deviation of the rendered photo's green channel over a flat square.
    nonisolated private static func roughness(_ image: CIImage, in rect: CGRect) -> Double {
        let width = Int(rect.width), height = Int(rect.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(image, toBitmap: &pixels, rowBytes: width * 16, bounds: rect, format: .RGBAf, colorSpace: nil)
        let greens = (0..<(width * height)).map { Double(pixels[$0 * 4 + 1]) }
        let mean = greens.reduce(0, +) / Double(greens.count)
        return (greens.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(greens.count)).squareRoot()
    }

    nonisolated private static func meanGreen(_ image: CIImage, in rect: CGRect) -> Double {
        Double(AIDenoiser.mean(of: image.cropped(to: rect), context: context).y)
    }

    @Test("Denoise takes the noise out of a RAW photo, by Amount, keeping its brightness and following exposure")
    func rawPhoto() async throws {
        let directory = try TemporaryDirectory()
        let url = try noisyRaw(in: directory)
        let cache = directory.url.appending(path: "Denoised")
        let blur = BoxBlurTiles()
        let results = try await Task.detached { () -> [String: Double] in
            let source = try #require(DevelopSource(url: url))
            let store = DenoiseStore(directory: cache, model: DenoiseModel(downloadURL: nil, checksum: nil, directory: cache), denoiser: blur)
            source.denoiser = store
            let flat = CGRect(x: 10, y: 40, width: 50, height: 80)
            var settings = PhotoAdjustments()
            var out: [String: Double] = [:]
            let plain = source.image(with: settings, scale: 1)
            out["plain"] = Self.roughness(plain, in: flat)
            out["plainMean"] = Self.meanGreen(plain, in: flat)
            #expect(store.status(for: source, adjustments: settings) == .denoising(progress: 0))
            settings.denoise.amount = 1
            let full = source.image(with: settings, scale: 1)
            out["full"] = Self.roughness(full, in: flat)
            out["fullMean"] = Self.meanGreen(full, in: flat)
            #expect(store.status(for: source, adjustments: settings) == .denoised)
            settings.denoise.amount = 0.2
            out["light"] = Self.roughness(source.image(with: settings, scale: 1), in: flat)
            // Exposure applies before the stage: the denoised photo follows it without denoising again.
            settings.denoise.amount = 1
            settings.light.exposure = 1
            out["brighterMean"] = Self.meanGreen(source.image(with: settings, scale: 1), in: flat)
            settings.denoise.amount = 0
            out["brighterPlainMean"] = Self.meanGreen(source.image(with: settings, scale: 1), in: flat)
            return out
        }.value
        let plain = try #require(results["plain"]), full = try #require(results["full"]), light = try #require(results["light"])
        #expect(full < plain * 0.6, "denoised: \(full) vs \(plain)")
        #expect(light < plain && light > full, "Amount 20 is in between: \(light)")
        let plainMean = try #require(results["plainMean"]), fullMean = try #require(results["fullMean"])
        #expect(abs(fullMean - plainMean) < plainMean * 0.03, "brightness kept: \(fullMean) vs \(plainMean)")
        let brighter = try #require(results["brighterMean"]), brighterPlain = try #require(results["brighterPlainMean"])
        #expect(abs(brighter - brighterPlain) < brighterPlain * 0.03, "exposure followed: \(brighter) vs \(brighterPlain)")
        // Each render after the first used the denoised stage it kept: the photo was denoised once.
        let tilesPerRun = AIDenoiser.positions(160, side: 64, overlap: 8).count * AIDenoiser.positions(160, side: 64, overlap: 8).count
        #expect(blur.calls.count == tilesPerRun)
    }

    @Test("The preview doesn't wait: it draws without Denoise, then with it once the photo is denoised") @MainActor
    func preview() async throws {
        let directory = try TemporaryDirectory()
        let url = try noisyRaw(in: directory)
        let cache = directory.url.appending(path: "Denoised")
        let store = DenoiseStore(directory: cache, model: DenoiseModel(downloadURL: nil, checksum: nil, directory: cache), denoiser: BoxBlurTiles())
        let source = try #require(DevelopSource(url: url))
        source.denoiser = store
        var settings = PhotoAdjustments()
        settings.denoise.amount = 1
        let flat = CGRect(x: 10, y: 40, width: 50, height: 80)
        let denoised = NotificationCenter.default.notifications(named: DenoiseStore.didDenoise)
        let before = Self.roughness(source.image(with: settings, scale: 1), in: flat)
        #expect(store.status(for: source, adjustments: settings) == .denoising(progress: 0))
        for await _ in denoised { break }
        #expect(store.status(for: source, adjustments: settings) == .denoised)
        let after = Self.roughness(source.image(with: settings, scale: 1), in: flat)
        #expect(after < before * 0.6, "\(after) vs \(before)")
    }

    @Test("The denoised stage is kept on disk and read back by another store")
    func diskCache() async throws {
        let directory = try TemporaryDirectory()
        let url = try noisyRaw(in: directory, size: 96)
        let cache = directory.url.appending(path: "Denoised")
        let blur = BoxBlurTiles()
        try await Task.detached {
            var settings = PhotoAdjustments()
            settings.denoise.amount = 1
            let model = DenoiseModel(downloadURL: nil, checksum: nil, directory: cache)
            let first = try #require(DevelopSource(url: url))
            first.denoiser = DenoiseStore(directory: cache, model: model, denoiser: blur)
            _ = first.image(with: settings, scale: 1)
            let second = try #require(DevelopSource(url: url))
            let store = DenoiseStore(directory: cache, model: model, denoiser: blur)
            second.denoiser = store
            #expect(store.denoised(for: second, adjustments: settings, waiting: true) != nil)
        }.value
        #expect(blur.calls.count == 4, "denoised once")
        let files = try FileManager.default.contentsOfDirectory(atPath: cache.path).sorted()
        #expect(files.count == 2 && files.contains { $0.hasSuffix(".heic") } && files.contains { $0.hasSuffix(".json") })
    }

    @Test("Denoise leaves other files alone")
    func notRaw() async throws {
        let directory = try TemporaryDirectory()
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Design/WelcomeScreen.jpg")
        let cache = directory.url.appending(path: "Denoised")
        let blur = BoxBlurTiles()
        try await Task.detached {
            let source = try #require(DevelopSource(url: url))
            let store = DenoiseStore(directory: cache, model: DenoiseModel(downloadURL: nil, checksum: nil, directory: cache), denoiser: blur)
            source.denoiser = store
            var settings = PhotoAdjustments()
            settings.denoise.amount = 1
            #expect(store.status(for: source, adjustments: settings) == .notRaw)
            #expect(store.denoised(for: source, adjustments: settings, waiting: true) == nil)
        }.value
        #expect(blur.calls.count == 0)
    }

    @Test("Without the model downloaded or a place to download it from, Denoise says so")
    func unavailable() throws {
        let directory = try TemporaryDirectory()
        let model = DenoiseModel(downloadURL: nil, checksum: nil, directory: directory.url.appending(path: "None"))
        #expect(model.state == .unavailable)
        let waiting = DenoiseModel(downloadURL: URL(string: "https://example.invalid/Denoise.zip"), checksum: nil,
                                   directory: directory.url.appending(path: "None"))
        #expect(waiting.state == .notDownloaded)
    }
}

/// The real model, when it's installed: `PL_DENOISE_MODEL_DIRECTORY` names a folder holding `Denoise.mlmodelc` (set
/// `TEST_RUNNER_PL_DENOISE_MODEL_DIRECTORY` for xcodebuild).
@Suite("AI Denoise with the model (RAW-316)", .enabled(if: ProcessInfo.processInfo.environment["PL_DENOISE_MODEL_DIRECTORY"] != nil))
struct DenoiseModelTests {
    @Test("The model takes noise out of a tile and keeps its level")
    func tile() throws {
        let model = DenoiseModel(downloadURL: nil, checksum: nil,
                                 directory: URL(filePath: try #require(ProcessInfo.processInfo.environment["PL_DENOISE_MODEL_DIRECTORY"])))
        #expect(model.isAvailable)
        let side = model.tileSide
        var generator = SplitMix(seed: 3)
        var tile = (0..<(3 * side * side)).map { _ in 0.5 + Float.random(in: -0.1...0.1, using: &generator) }
        func deviation(_ values: [Float]) -> Float {
            let mean = values.reduce(0, +) / Float(values.count)
            return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count)).squareRoot()
        }
        let before = deviation(tile)
        #expect(tile.withUnsafeMutableBufferPointer { model.denoise($0) })
        #expect(deviation(tile) < before / 3)
        #expect(abs(tile.reduce(0, +) / Float(tile.count) - 0.5) < 0.02)
    }
}
