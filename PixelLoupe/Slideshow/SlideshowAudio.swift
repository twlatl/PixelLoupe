import AVFAudio
import AVFoundation
import CoreMedia
import Foundation

/// A slideshow's music: what the sidebar says about the file and draws of it.
nonisolated struct SlideshowTrack: Sendable, Equatable {
    let url: URL
    let duration: Double
    let sampleRate: Double
    let channels: Int
    /// The loudest sample in each of `waveformBars` equal parts, 0…1.
    let waveform: [Float]

    static let waveformBars = 48

    var name: String { url.lastPathComponent }

    /// "AIFF · 3:24 · 44.1 kHz stereo".
    var summary: String {
        let layout = switch channels {
        case 1: String(localized: "mono")
        case 2: String(localized: "stereo")
        default: String(localized: "\(channels) channels")
        }
        let rate = (sampleRate / 1000).formatted(.number.precision(.fractionLength(0...1)))
        return "\(url.pathExtension.uppercased()) · \(SlideshowModel.time(duration)) · \(rate) kHz \(layout)"
    }

    /// Reads the file (MP3, M4A, WAV, AIFF and whatever else Core Audio reads). Throws for one it can't, such as a
    /// copy-protected song.
    @concurrent
    static func load(_ url: URL) async throws -> SlideshowTrack {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = file.length
        guard frames > 0, format.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536)
        else { throw CocoaError(.fileReadCorruptFile) }
        var peaks = [Float](repeating: 0, count: waveformBars)
        var position: AVAudioFramePosition = 0
        while position < frames {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData else { break }
            // Every 16th sample of the first channel is plenty for a few dozen bars.
            for offset in stride(from: 0, to: Int(buffer.frameLength), by: 16) {
                let bar = min(waveformBars - 1, Int((position + AVAudioFramePosition(offset)) * Int64(waveformBars) / frames))
                peaks[bar] = max(peaks[bar], abs(samples[0][offset]))
            }
            position += AVAudioFramePosition(buffer.frameLength)
        }
        let loudest = max(peaks.max() ?? 0, 0.001)
        return SlideshowTrack(url: url, duration: Double(frames) / format.sampleRate, sampleRate: format.sampleRate,
                              channels: Int(format.channelCount), waveform: peaks.map { $0 / loudest })
    }
}

/// How the music sits under a slideshow, the same in the preview and the video.
nonisolated struct SlideshowMix: Equatable, Sendable {
    var volume: Double
    var fades: Bool
    var loops: Bool
    /// The slideshow's length and the track's, in seconds.
    var duration: Double
    var trackDuration: Double

    /// Where the music stops: with the slideshow, or with a shorter track that doesn't loop.
    var end: Double { loops ? duration : min(duration, trackDuration) }

    /// The volume (0…1) at `time`, fading in at the start and out to `end`.
    func gain(at time: Double) -> Float {
        guard time >= 0, time < end else { return 0 }
        guard fades else { return Float(volume) }
        let fadeIn = min(1.5, end / 4), fadeOut = min(2.5, end / 4)
        var gain = 1.0
        if fadeIn > 0 { gain = min(gain, time / fadeIn) }
        if fadeOut > 0 { gain = min(gain, (end - time) / fadeOut) }
        return Float(volume * max(0, gain))
    }

    /// Where in the track `time` falls; nil once it has finished.
    func trackTime(at time: Double) -> Double? {
        guard time < end, trackDuration > 0 else { return nil }
        return loops ? time.truncatingRemainder(dividingBy: trackDuration) : time
    }
}

/// The video's sound: the track, looped or trimmed to the slideshow and faded, as 48 kHz stereo sample buffers.
nonisolated final class SlideshowSamples {
    static let sampleRate = 48_000.0
    private static let chunk: AVAudioFrameCount = 9_600

    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let mix: SlideshowMix
    private let formatDescription: CMAudioFormatDescription
    private let totalFrames: Int64
    private var written: Int64 = 0

    init(track: SlideshowTrack, mix: SlideshowMix) throws {
        file = try AVAudioFile(forReading: track.url)
        self.mix = mix
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 2,
                                         interleaved: true),
              let converter = AVAudioConverter(from: file.processingFormat, to: output)
        else { throw CocoaError(.fileReadCorruptFile) }
        // Mono plays on both sides; more than two channels are folded down.
        if file.processingFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        converter.downmix = file.processingFormat.channelCount > 2
        self.output = output
        self.converter = converter
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: output.streamDescription, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &description)
        guard let description else { throw CocoaError(.fileReadCorruptFile) }
        formatDescription = description
        totalFrames = Int64((mix.end * Self.sampleRate).rounded())
    }

    /// The next stretch of sound; nil at the end.
    func next() throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let wanted = AVAudioFrameCount(min(Int64(Self.chunk), totalFrames - written))
        guard wanted > 0, let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: wanted) else { return nil }
        var readError: (any Error)?
        var conversionError: NSError?
        converter.convert(to: buffer, error: &conversionError) { [self] packets, status in
            do {
                if file.framePosition >= file.length {
                    guard mix.loops else {
                        status.pointee = .endOfStream
                        return nil
                    }
                    file.framePosition = 0
                }
                guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: max(packets, 1_024))
                else {
                    status.pointee = .noDataNow
                    return nil
                }
                try file.read(into: input)
                status.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                return input.frameLength > 0 ? input : nil
            } catch {
                readError = error
                status.pointee = .endOfStream
                return nil
            }
        }
        if let error = readError ?? conversionError { throw error }
        let frames = Int(buffer.frameLength)
        guard frames > 0, let samples = buffer.floatChannelData?[0] else { return nil }
        for frame in 0..<frames {
            let gain = mix.gain(at: Double(written + Int64(frame)) / Self.sampleRate)
            samples[frame * 2] *= gain
            samples[frame * 2 + 1] *= gain
        }

        let bytes = frames * 2 * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw CocoaError(.fileWriteUnknown) }
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: formatDescription, sampleCount: frames,
            presentationTimeStamp: CMTime(value: written, timescale: CMTimeScale(Self.sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { throw CocoaError(.fileWriteUnknown) }
        written += Int64(frames)
        // Made here and not kept: nothing else holds it.
        nonisolated(unsafe) let finished = sample
        return CMReadySampleBuffer(unsafeBuffer: finished)
    }

    /// AAC, as every one of the video formats takes it.
    static var outputSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
         AVEncoderBitRateKey: 192_000]
    }
}
