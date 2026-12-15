import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/// Writes a slideshow as a video (Export Slideshow), each frame drawn as the preview draws it.
///
/// Frames are drawn on a thread of their own: rendering RAW files blocks.
nonisolated enum SlideshowExporter {
    struct Job: Sendable {
        var slides: [ContactSheetPhoto]
        var settings: SlideshowSettings
        var slideDuration: Double
        var track: SlideshowTrack?
    }

    enum Failure: LocalizedError {
        case unreadable(String)
        case unwritable(String?)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): String(localized: "“\(name)” couldn't be read.")
            case .unwritable(let reason): reason ?? String(localized: "The video couldn't be written.")
            }
        }
    }

    private static let queue = RenderQueue(label: "net.pixegen.PixelLoupe.render.slideshow-export")

    /// Whether the photo's original or its Smart Preview is there to be read.
    @concurrent
    static func unreadable(_ slides: [ContactSheetPhoto]) async -> [ContactSheetPhoto] {
        slides.filter { slide in
            ![slide.source.original, slide.source.smartPreview].compactMap(\.self).contains {
                FileManager.default.isReadableFile(atPath: $0.path(percentEncoded: false))
            }
        }
    }

    private static func fileType(_ format: SlideshowSettings.Format) -> AVFileType {
        switch format {
        case .h264, .hevc: .mp4
        case .proRes: .mov
        case .m4v: .m4v
        }
    }

    static func videoSettings(_ settings: SlideshowSettings) -> [String: Any] {
        let size = settings.outputSize
        let codec: AVVideoCodecType = switch settings.format {
        case .h264, .m4v: .h264
        case .hevc: .hevc
        case .proRes: .proRes422
        }
        var output: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        // ProRes sets its own rate.
        if settings.format != .proRes {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: Int(settings.videoBitRate),
                AVVideoExpectedSourceFrameRateKey: settings.frameRate.rawValue,
            ]
            if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            output[AVVideoCompressionPropertiesKey] = compression
        }
        return output
    }

    /// Writes `job`'s video to `url` (which mustn't exist), reporting the fraction done on the main actor. Throws
    /// `CancellationError` when the task is cancelled, leaving a partial file for the caller to remove.
    @concurrent
    static func write(_ job: Job, to url: URL, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        let size = job.settings.outputSize
        let source = FrameSource(job)

        let writer = try AVAssetWriter(outputURL: url, fileType: fileType(job.settings.format))
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(job.settings))
        guard writer.canAdd(video) else { throw Failure.unwritable(nil) }
        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: Int(size.width), height: Int(size.height)), compatibility: .metalTexture)
        let receiver = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: attributes)
        var audio: (samples: SlideshowSamples, receiver: AVAssetWriterInput.SampleBufferReceiver)?
        if let track = job.track {
            let mix = SlideshowMix(volume: job.settings.volume, fades: job.settings.fadesAudio,
                                   loops: job.settings.loopsAudio,
                                   duration: Double(source.frameCount) / Double(source.framesPerSecond),
                                   trackDuration: track.duration)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: SlideshowSamples.outputSettings)
            guard writer.canAdd(input) else { throw Failure.unwritable(nil) }
            audio = (try SlideshowSamples(track: track, mix: mix), writer.inputReceiver(for: input))
        }
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let sound = audio.map(Handover.init), pictures = Handover(value: receiver)
        do {
            // Side by side: the writer takes each as the other catches up.
            try await withThrowingTaskGroup(of: Void.self) { group in
                if let sound {
                    group.addTask {
                        while let sample = try sound.value.samples.next() {
                            try Task.checkCancellation()
                            try await sound.value.receiver.append(sample)
                        }
                        sound.value.receiver.finish()
                    }
                }
                group.addTask {
                    let receiver = pictures.value
                    guard let pool = receiver.pixelBufferPool else { throw Failure.unwritable(nil) }
                    let fps = source.framesPerSecond
                    for frame in 0..<source.frameCount {
                        try Task.checkCancellation()
                        let buffer = try await queue.run { Result { try source.buffer(frame: frame, from: pool) } }.get()
                        try await receiver.append(buffer, with: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                        if frame % max(1, fps / 3) == 0 {
                            await progress(Double(frame) / Double(source.frameCount))
                        }
                    }
                    receiver.finish()
                }
                try await group.waitForAll()
            }
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(source.frameCount), timescale: CMTimeScale(source.framesPerSecond)))
            await writer.finishWriting()
            guard writer.status == .completed else { throw Failure.unwritable(writer.error?.localizedDescription) }
        } catch {
            writer.cancelWriting()
            throw error
        }
    }

    /// Hands a value to the one task that uses it from then on.
    private struct Handover<Value>: @unchecked Sendable {
        let value: Value
    }

    /// Draws the video's frames. Only used on the export's render queue, one frame at a time.
    private final class FrameSource: @unchecked Sendable {
        let framesPerSecond: Int
        let frameCount: Int
        private let slides: [ContactSheetPhoto]
        private let settings: SlideshowSettings
        private let layout: SlideshowLayout
        private let timeline: SlideshowTimeline
        private let overlay: CIImage?
        private let context = CIContext(options: [.cacheIntermediates: false])
        private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        /// Only the slides on screen: the one arriving and the one it replaces.
        private var pictures: [Int: (picture: SlideshowRenderer.Picture, text: CIImage?)] = [:]

        init(_ job: Job) {
            slides = job.slides
            settings = job.settings
            let layout = SlideshowLayout(settings: job.settings, frame: job.settings.outputSize)
            self.layout = layout
            timeline = SlideshowTimeline(count: job.slides.count, slideDuration: job.slideDuration, settings: job.settings)
            overlay = SlideshowRenderer.overlay(
                graphic: SlideshowRenderer.graphic(job.settings, frame: job.settings.outputSize),
                persistentText: SlideshowRenderer.persistentText(job.settings, layout: layout))
            framesPerSecond = job.settings.frameRate.rawValue
            frameCount = max(1, Int((timeline.duration * Double(framesPerSecond)).rounded()))
        }

        func buffer(frame: Int, from pool: CVMutablePixelBuffer.Pool) throws -> CVReadOnlyPixelBuffer {
            let time = Double(frame) / Double(framesPerSecond)
            let index = timeline.index(at: time)
            let shown = timeline.transition(at: time) == nil ? [index] : [index - 1, index]
            pictures = pictures.filter { shown.contains($0.key) }
            for index in shown { try load(index) }
            return try autoreleasepool {
                let image = SlideshowRenderer.frame(
                    at: time, timeline: timeline, slides: slides, settings: settings, layout: layout, overlay: overlay,
                    picture: { pictures[$0]?.picture ?? SlideshowRenderer.Picture() }, text: { pictures[$0]?.text })
                let buffer = try pool.makeMutablePixelBuffer()
                buffer.withUnsafeBuffer {
                    context.render(image, to: $0, bounds: CGRect(origin: .zero, size: layout.frame), colorSpace: colorSpace)
                }
                return CVReadOnlyPixelBuffer(buffer)
            }
        }

        private func load(_ index: Int) throws {
            guard slides.indices.contains(index), pictures[index] == nil else { return }
            let slide = slides[index]
            let kenBurns = settings.transitionMode == .kenBurns
            try autoreleasepool {
                let edge = layout.renderEdge(aspect: slide.aspect, zoom: kenBurns ? SlideshowMotion.maximumZoom : 1)
                guard let image = SlideshowPhotoCache.render(slide, edge: edge) else { throw Failure.unreadable(slide.fileName) }
                let focus = kenBurns && settings.pansTowardFaces ? SlideshowPhotoCache.focus(in: image) : nil
                pictures[index] = (SlideshowRenderer.Picture(image: CIImage(cgImage: image), focus: focus),
                                   SlideshowRenderer.text(for: slide, settings: settings, layout: layout))
            }
        }
    }
}
