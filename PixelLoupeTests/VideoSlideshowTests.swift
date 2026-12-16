import AppKit
import AVFoundation
import CoreImage
import Testing
@testable import PixelLoupe

private func slidePhoto(_ index: Int, file: URL? = nil, title: String? = nil, caption: String? = nil) -> ContactSheetPhoto {
    ContactSheetPhoto(source: PhotoSourceLocation(original: file ?? URL(filePath: "/missing/IMG_\(index).jpg")),
                      fileName: "IMG_\(index).jpg", title: title, caption: caption,
                      captureDate: Date(timeIntervalSince1970: 1_700_000_000))
}

/// The red, green, blue and alpha (0…255) of the pixel at `x`, `y` from the bottom left.
private func pixel(_ image: CIImage, _ x: CGFloat, _ y: CGFloat) -> [Int] {
    var bytes = [UInt8](repeating: 0, count: 4)
    CIContext().render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    return bytes.map(Int.init)
}

private func solid(_ color: CIColor, _ size: CGSize) -> CIImage {
    CIImage(color: color).cropped(to: CGRect(origin: .zero, size: size))
}

private func writeLogo(to url: URL, width: Int = 100, height: Int = 50) throws -> URL {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

/// A second of a 440 Hz tone, mono.
private func writeTone(to url: URL, seconds: Double = 1) throws -> URL {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let frames = AVAudioFrameCount(44_100 * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    for frame in 0..<Int(frames) {
        buffer.floatChannelData![0][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 44_100) * 0.5)
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    return url
}

@Suite("Video slideshow settings")
struct VideoSlideshowSettingsTests {
    @Test func oldAndUnknownValuesKeepTheDefaults() throws {
        let data = Data(#"{"scaling":"stretch","slideDuration":400,"slideText":{"typeface":"No Such Font","fontSize":500},"showsDate":false}"#.utf8)
        let settings = try JSONDecoder().decode(SlideshowSettings.self, from: data)
        #expect(settings.scaling == .fit)
        #expect(settings.slideDuration == 15, "held to the slider's range")
        #expect(settings.slideText.typeface == SlideshowSettings.systemTypeface)
        #expect(settings.slideText.fontSize == SlideshowSettings.fontSizeRange.upperBound)
        #expect(!settings.showsDate)
        #expect(settings.graphic == SlideshowSettings.noGraphic)
    }

    @Test func theGraphicIsRemembered() throws {
        var settings = SlideshowSettings()
        settings.graphic.imageName = "logo.png"
        settings.graphicCenter = CGPoint(x: 0.2, y: 0.7)
        settings.graphic.opacity = 40
        settings.graphicFileName = "Studio.png"
        settings.slideText.position = CGPoint(x: 0.3, y: 0.4)
        settings.persistentContent = "© Studio"
        settings.persistentText.showsBackground = true
        settings.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        let decoded = try JSONDecoder().decode(SlideshowSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test func theFrameIsTheResolutionOnItsShortSide() {
        var settings = SlideshowSettings()
        #expect(settings.outputSize == CGSize(width: 1920, height: 1080))
        settings.aspect = .vertical
        #expect(settings.outputSize == CGSize(width: 1080, height: 1920))
        settings.aspect = .square
        settings.resolution = .hd
        #expect(settings.outputSize == CGSize(width: 720, height: 720))
    }

    @Test func everyInstalledFontIsOffered() throws {
        #expect(SlideshowSettings.typefaces.prefix(2) == ["SF Pro", "New York"])
        #expect(SlideshowSettings.typefaces.contains("Helvetica"))
        #expect(!SlideshowSettings.typefaces.contains { $0.hasPrefix(".") })
        let bold = SlideshowRenderer.font("Helvetica", .bold, size: 20)
        #expect(bold.familyName == "Helvetica")
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(!bold.fontDescriptor.symbolicTraits.contains(.italic))
    }
}

@Suite("Video slideshow layout and timing")
struct VideoSlideshowLayoutTests {
    let frame = CGSize(width: 1920, height: 1080)

    @Test func fittingShowsThePhotoWholeAboveTheText() {
        let layout = SlideshowLayout(settings: SlideshowSettings(), frame: frame)
        let photo = layout.photoRect(aspect: 1.5)
        #expect(abs(photo.width / photo.height - 1.5) < 0.001)
        #expect(layout.photoArea.contains(photo))
        #expect(photo.minY >= layout.textBand.maxY)
    }

    @Test func aTextBackgroundOnlyAppliesWhenFilling() {
        var settings = SlideshowSettings()
        settings.slideText.showsBackground = true
        #expect(!SlideshowLayout(settings: settings, frame: frame).overlaysText)
        settings.scaling = .fill
        let overlaid = SlideshowLayout(settings: settings, frame: frame)
        #expect(overlaid.overlaysText)
        #expect(overlaid.photoArea == CGRect(origin: .zero, size: frame))
        settings.slideText.showsBackground = false
        let below = SlideshowLayout(settings: settings, frame: frame)
        #expect(below.photoArea.minY == below.textBand.height)
    }

    @Test func slidesArriveOverTheStartOfTheirTime() {
        var settings = SlideshowSettings()
        settings.transitionLength = 1
        let timeline = SlideshowTimeline(count: 3, slideDuration: 5, settings: settings)
        #expect(timeline.duration == 15)
        #expect(timeline.index(at: 5) == 1)
        #expect(timeline.index(at: 99) == 2)
        #expect(timeline.transition(at: 0.5) == nil, "the first slide is just there")
        #expect(timeline.transition(at: 5.5) == 0.5)
        #expect(timeline.settledTime(of: 1) == 6)
        settings.transitionMode = .standard
        settings.transitionStyle = .cut
        #expect(SlideshowTimeline(count: 3, slideDuration: 5, settings: settings).transitionLength == 0)
    }

    @Test func kenBurnsNeverShowsPastTheEdge() {
        let size = CGSize(width: 3000, height: 2000)
        for index in 0..<4 {
            for progress in [0, 0.5, 1.0] {
                for focus in [nil, CGPoint(x: 0.98, y: 0.02)] {
                    let motion = SlideshowMotion.kenBurns(.alternate, index: index, focus: focus, progress: progress)
                    #expect(motion.zoom >= 1 && motion.zoom <= SlideshowMotion.maximumZoom)
                    let visible = SlideshowRenderer.visibleRect(image: size, aspect: 16.0 / 9, motion: motion)
                    #expect(CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01).contains(visible))
                }
            }
        }
    }

    @Test func kenBurnsMovesEvenlyWithoutStoppingAtTheEdge() {
        for index in 0..<8 {
            for focus in [nil, CGPoint(x: 0.95, y: 0.1)] {
                let motions = stride(from: 0.0, through: 1.0, by: 0.1).map {
                    SlideshowMotion.kenBurns(.alternate, index: index, focus: focus, progress: $0)
                }
                let zoomSteps = zip(motions, motions.dropFirst()).map { $1.zoom - $0.zoom }
                #expect(zoomSteps.allSatisfy { abs($0 - zoomSteps[0]) < 0.0001 }, "an even pace")
                #expect((zoomSteps[0] > 0) == index.isMultiple(of: 2))
                for motion in motions {
                    let room = (1 - 1 / motion.zoom) / 2 + 0.0001
                    #expect(abs(motion.center.x - 0.5) <= room && abs(motion.center.y - 0.5) <= room, "never held back")
                }
            }
        }
    }

    @Test func kenBurnsStartsTiltedAndLevelsOut() {
        for index in 0..<4 {
            let angles = [0, 0.5, 1].map {
                SlideshowMotion.kenBurns(.alternate, index: index, focus: nil, progress: $0).angle
            }
            #expect(abs(angles[0]) == SlideshowMotion.startingTilt)
            #expect((angles[0] > 0) == index.isMultiple(of: 2), "the other way on the next slide")
            #expect(abs(angles[1] - angles[0] / 2) < 0.0001)
            #expect(angles[2] == 0)
            let level = SlideshowMotion.kenBurns(.alternate, index: index, focus: nil, progress: 0, tilts: false)
            #expect(level.angle == 0 && level.closer == 1)
        }
    }

    @Test func emptyFieldsAreLeftOut() {
        let settings = SlideshowSettings()
        let bare = SlideshowRenderer.lines(for: slidePhoto(0), settings: settings)
        #expect(bare.title == nil)
        #expect(bare.detail != nil, "the date")
        let full = SlideshowRenderer.lines(for: slidePhoto(0, title: "Dunes", caption: "Low\nsun"), settings: settings)
        #expect(full.title == "Dunes")
        #expect(full.detail?.hasSuffix("  ·  Low sun") == true)
    }
}

@Suite("Video slideshow drawing")
struct VideoSlideshowDrawingTests {
    let frame = CGSize(width: 640, height: 360)

    @Test func theBackgroundColorSurroundsThePhoto() {
        var settings = SlideshowSettings()
        settings.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        let layout = SlideshowLayout(settings: settings, frame: frame)
        let slide = SlideshowRenderer.slide(photo: solid(.blue, CGSize(width: 300, height: 200)), aspect: 1.5,
                                            text: nil, layout: layout)
        #expect(pixel(slide, 2, 350) == [255, 0, 0, 255])
        #expect(pixel(slide, layout.photoArea.midX, layout.photoArea.midY) == [0, 0, 255, 255])
    }

    @Test func theTextBoxHasSquareOrRoundedCorners() throws {
        var settings = SlideshowSettings()
        settings.scaling = .fill
        settings.slideText.showsBackground = true
        settings.slideText.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        settings.slideText.alignment = .leading
        let size = CGSize(width: 1920, height: 1080)
        let layout = SlideshowLayout(settings: settings, frame: size)
        let photo = slidePhoto(0, title: "Dunes")
        let corner = CGPoint(x: layout.textInset, y: layout.textBottom)

        let square = try #require(SlideshowRenderer.text(for: photo, settings: settings, layout: layout))
        #expect(pixel(square, corner.x, corner.y) == [255, 0, 0, 255])
        #expect(pixel(square, size.width - layout.textInset - 1, corner.y)[3] == 0, "only as wide as its words")

        settings.slideText.roundsBackground = true
        let rounded = try #require(SlideshowRenderer.text(for: photo, settings: settings, layout: layout))
        #expect(pixel(rounded, corner.x, corner.y)[3] == 0)
    }

    @Test func transitionsStartAndEndOnTheirSlides() {
        let red = solid(.red, frame), blue = solid(.blue, frame)
        var settings = SlideshowSettings()
        settings.transitionMode = .standard
        for style in SlideshowSettings.TransitionStyle.allCases where style != .cut {
            settings.transitionStyle = style
            func at(_ progress: Double) -> [Int] {
                let image = SlideshowRenderer.transition(from: red, to: blue, progress: progress, settings: settings,
                                                         frame: frame)
                return pixel(image, 320, 180)
            }
            #expect(at(0) == [255, 0, 0, 255], "\(style)")
            #expect(at(1) == [0, 0, 255, 255], "\(style)")
        }
    }

    @Test func theGraphicIsCenteredWhereItWasDragged() throws {
        let directory = try TemporaryDirectory()
        let images = LogoImages(directory: directory.url)
        _ = try writeLogo(to: directory.url.appending(path: "logo.png"))
        var settings = SlideshowSettings()
        #expect(SlideshowRenderer.graphic(settings, frame: frame, images: images) == nil)
        settings.graphic.imageName = "logo.png"
        settings.graphicCenter = CGPoint(x: 0.875, y: 0.875)
        settings.graphic.proportionalSize = 25
        let graphic = try #require(SlideshowRenderer.graphic(settings, frame: frame, images: images))
        #expect(graphic.extent == CGRect(x: 480, y: 275, width: 160, height: 80))

        settings.graphic.opacity = 50
        let faint = try #require(SlideshowRenderer.graphic(settings, frame: frame, images: images))
        #expect(abs(pixel(faint, 560, 320)[3] - 128) <= 2)
    }

    @Test func persistentTextIsOnlyDrawnWithWords() throws {
        var settings = SlideshowSettings()
        let layout = SlideshowLayout(settings: settings, frame: frame)
        #expect(SlideshowRenderer.persistentText(settings, layout: layout) == nil)
        settings.persistentContent = "  \n "
        #expect(SlideshowRenderer.persistentText(settings, layout: layout) == nil)
        settings.persistentContent = "© Studio"
        let text = try #require(SlideshowRenderer.persistentText(settings, layout: layout))
        #expect(abs(text.extent.midX - frame.width / 2) <= 1, "centered along the top until it's dragged")
        #expect(text.extent.midY > frame.height * 0.8)

        settings.persistentText.position = CGPoint(x: 0.25, y: 0.5)
        let moved = try #require(SlideshowRenderer.persistentText(settings, layout: layout))
        #expect(abs(moved.extent.midX - frame.width * 0.25) <= 1)
        #expect(abs(moved.extent.midY - frame.height * 0.5) <= 1)

        settings.persistentText.position = CGPoint(x: 2, y: -1)
        let kept = try #require(SlideshowRenderer.persistentText(settings, layout: layout))
        #expect(CGRect(origin: .zero, size: frame).contains(kept.extent), "it can't be dragged out of the frame")
    }

    @Test func persistentTextHasItsOwnBoxAndFont() throws {
        var settings = SlideshowSettings()
        settings.persistentContent = "Studio"
        settings.persistentText.showsBackground = true
        settings.persistentText.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        settings.persistentText.position = CGPoint(x: 0.5, y: 0.5)
        settings.slideText.showsBackground = false
        let layout = SlideshowLayout(settings: settings, frame: frame)
        let text = try #require(SlideshowRenderer.persistentText(settings, layout: layout))
        #expect(pixel(text, text.extent.minX + 1, text.extent.midY) == [255, 0, 0, 255])

        let bigger = {
            var changed = settings
            changed.persistentText.fontSize *= 2
            return SlideshowRenderer.persistentText(changed, layout: SlideshowLayout(settings: changed, frame: frame))
        }()
        #expect((bigger?.extent.height ?? 0) > text.extent.height)
        // The slide's own text keeps the slide's font.
        let title = SlideshowLayout(settings: settings, frame: frame).titleSize
        #expect(abs(title - settings.slideText.fontSize * frame.height / 1080) < 0.001)
    }

    @Test func textAndBoxColorsCanBeTranslucent() throws {
        var settings = SlideshowSettings()
        settings.persistentContent = "Studio"
        settings.persistentText.showsBackground = true
        settings.persistentText.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0, alpha: 0.5)
        let layout = SlideshowLayout(settings: settings, frame: frame)
        let text = try #require(SlideshowRenderer.persistentText(settings, layout: layout))
        #expect(abs(pixel(text, text.extent.minX + 1, text.extent.midY)[3] - 128) <= 2)
        let decoded = try JSONDecoder().decode(SlideshowSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.persistentText.backgroundColor.alpha == 0.5)
    }

    @Test func aBorderFramesThePhotoWithOrWithoutAShadow() {
        var settings = SlideshowSettings()
        settings.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        settings.border = .white
        settings.borderWidth = 20
        settings.dropShadow = false
        settings.transitionMode = .standard
        let size = CGSize(width: 1080, height: 1080)
        let layout = SlideshowLayout(settings: settings, frame: size)
        #expect(layout.borderWidth == 20)
        let photoRect = layout.photoRect(aspect: 1.5)
        let slide = SlideshowRenderer.slide(photo: solid(.blue, CGSize(width: 300, height: 200)), aspect: 1.5, text: nil,
                                            layout: layout)
        #expect(pixel(slide, photoRect.midX, photoRect.midY) == [0, 0, 255, 255])
        #expect(pixel(slide, photoRect.minX - 10, photoRect.midY) == [255, 255, 255, 255], "the border")
        #expect(pixel(slide, photoRect.minX - 40, photoRect.midY) == [255, 0, 0, 255], "then the background")

        settings.dropShadow = true
        let shadowed = SlideshowRenderer.slide(photo: solid(.blue, CGSize(width: 300, height: 200)), aspect: 1.5, text: nil,
                                               layout: SlideshowLayout(settings: settings, frame: size))
        #expect(pixel(shadowed, photoRect.midX, photoRect.minY - 24)[0] < 255, "the shadow darkens what's below")

        settings.border = .none
        #expect(SlideshowLayout(settings: settings, frame: size).borderRect(aspect: 1.5) == nil)
    }

    @Test func aTiltedPhotoStillFillsItsPlace() {
        var settings = SlideshowSettings()
        settings.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        let layout = SlideshowLayout(settings: settings, frame: CGSize(width: 1920, height: 1080))
        let place = layout.photoRect(aspect: 1.5)
        let slide = SlideshowRenderer.slide(
            photo: solid(.blue, CGSize(width: 300, height: 200)), aspect: 1.5,
            motion: SlideshowMotion(zoom: 1, center: CGPoint(x: 0.5, y: 0.5), angle: SlideshowMotion.startingTilt),
            text: nil, layout: layout)
        for x in [place.minX + 2, place.maxX - 3] {
            for y in [place.minY + 2, place.maxY - 3] {
                #expect(pixel(slide, x, y) == [0, 0, 255, 255], "no background in the corners")
            }
        }
    }

    @Test func kenBurnsMovesTheBorderWithThePhoto() {
        var settings = SlideshowSettings()
        settings.backgroundColor = SlideshowSettings.Color(red: 1, green: 0, blue: 0)
        settings.border = .white
        settings.borderWidth = 20
        settings.dropShadow = false
        let layout = SlideshowLayout(settings: settings, frame: CGSize(width: 1080, height: 1080))
        #expect(layout.movesPrint)
        let edge = layout.photoRect(aspect: 1.5).insetBy(dx: -20, dy: -20)
        let photo = solid(.blue, CGSize(width: 300, height: 200))
        func slide(zoom: CGFloat) -> CIImage {
            SlideshowRenderer.slide(photo: photo, aspect: 1.5,
                                    motion: SlideshowMotion(zoom: zoom, center: CGPoint(x: 0.5, y: 0.5)),
                                    text: nil, layout: layout)
        }
        // At its closest the print fills its place; further off, it's smaller, border and all.
        let close = slide(zoom: SlideshowMotion.maximumZoom)
        #expect(pixel(close, edge.minX + 5, edge.midY) == [255, 255, 255, 255])
        let far = slide(zoom: 1)
        #expect(pixel(far, edge.minX + 5, edge.midY) == [255, 0, 0, 255], "the background shows where the border was")
        let inward = edge.width * (1 - 1 / SlideshowMotion.maximumZoom) / 2
        #expect(pixel(far, edge.minX + inward + 5, edge.midY) == [255, 255, 255, 255])

        let smaller = edge.applying(SlideshowRenderer.printTransform(
            edge, motion: SlideshowMotion(zoom: 1, center: CGPoint(x: 0.6, y: 0.5))))
        #expect(abs(smaller.midX - edge.midX) < 0.001 && abs(smaller.midY - edge.midY) < 0.001, "about its middle")

        settings.transitionMode = .standard
        #expect(!SlideshowLayout(settings: settings, frame: layout.frame).movesPrint)
    }

    @Test func slideTextDraggedAwayLeavesTheBandUnderThePhoto() throws {
        var settings = SlideshowSettings()
        let docked = SlideshowLayout(settings: settings, frame: frame)
        #expect(docked.textBand.height > 0)
        let photo = slidePhoto(0, title: "Dunes")
        let below = try #require(SlideshowRenderer.text(for: photo, settings: settings, layout: docked))
        #expect(below.extent.maxY <= docked.textBand.maxY)

        settings.slideText.position = CGPoint(x: 0.5, y: 0.5)
        let layout = SlideshowLayout(settings: settings, frame: frame)
        #expect(layout.textBand.height == 0)
        #expect(layout.photoArea.minY > 0)
        let moved = try #require(SlideshowRenderer.text(for: photo, settings: settings, layout: layout))
        #expect(abs(moved.extent.midX - frame.width / 2) <= 1)
        #expect(abs(moved.extent.midY - frame.height / 2) <= 1)
        #expect(settings.boxesSlideText == false)
        settings.slideText.showsBackground = true
        #expect(settings.boxesSlideText, "a box on a text that floats over the photo even when fitting")
    }

    @Test func theGraphicStaysOnTopThroughTransitions() {
        var settings = SlideshowSettings()
        settings.transitionMode = .standard
        settings.transitionStyle = .dipToBlack
        settings.transitionLength = 1
        let slides = [slidePhoto(0), slidePhoto(1)]
        let layout = SlideshowLayout(settings: settings, frame: frame)
        let mark = CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 20))
        // Halfway through the dip the slides are black.
        let image = SlideshowRenderer.frame(
            at: 5.5, timeline: SlideshowTimeline(count: 2, slideDuration: 5, settings: settings), slides: slides,
            settings: settings, layout: layout, overlay: mark,
            picture: { _ in SlideshowRenderer.Picture() }, text: { _ in nil })
        #expect(pixel(image, 10, 10) == [0, 255, 0, 255])
        #expect(pixel(image, 320, 180) == [0, 0, 0, 255])
    }
}

@Suite("Video slideshow music")
struct VideoSlideshowMusicTests {
    @Test func theMusicFadesAndLoops() {
        var mix = SlideshowMix(volume: 1, fades: true, loops: false, duration: 20, trackDuration: 10)
        #expect(mix.end == 10)
        #expect(mix.gain(at: 0) == 0)
        #expect(mix.gain(at: 5) == 1)
        #expect(mix.gain(at: 9.9) < 0.1)
        #expect(mix.trackTime(at: 12) == nil)
        mix.loops = true
        #expect(mix.end == 20)
        #expect(mix.trackTime(at: 12) == 2)
    }

    @Test func aTrackIsReadAndAnythingElseRefused() async throws {
        let directory = try TemporaryDirectory()
        let track = try await SlideshowTrack.load(writeTone(to: directory.url.appending(path: "Tone.wav")))
        #expect(abs(track.duration - 1) < 0.01)
        #expect(track.channels == 1)
        #expect(track.waveform.count == SlideshowTrack.waveformBars)
        #expect(track.waveform.max() == 1)
        let text = directory.url.appending(path: "Not audio.mp3")
        try Data("hello".utf8).write(to: text)
        await #expect(throws: (any Error).self) { try await SlideshowTrack.load(text) }
    }
}

@Suite("Video slideshow window") @MainActor
struct VideoSlideshowWindowTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "VideoSlideshowTests-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    private func library(_ photos: [ContactSheetPhoto], selection: [ContactSheetPhoto] = []) -> SlideshowLibrary {
        SlideshowLibrary(sources: { [SlideshowSource(id: .selection, title: "Current Selection")] },
                         photos: { _ in (photos, 1, "Shoot") }, selection: { selection })
    }

    @Test func slidesCanBeAddedMovedAndRemoved() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let photos = (0..<3).map { slidePhoto($0) }, extra = slidePhoto(3)
        let model = SlideshowModel(library: library(photos, selection: [photos[0], extra]), defaults: defaults)
        #expect(model.name == "Shoot")
        #expect(model.skippedVideos == 1)
        model.show(1)
        model.addSelection()
        #expect(model.slides.map(\.id) == (photos + [extra]).map(\.id), "only what isn't there yet")
        model.move([1], to: 4)
        #expect(model.currentSlide?.id == photos[1].id, "the slide on screen stays on screen")
        #expect(model.index == 3)
        model.remove(at: [0])
        #expect(model.currentSlide?.id == photos[1].id)
        #expect(model.slides.count == 3)
        model.seek(to: model.duration)
        #expect(model.index == 2)
        model.seek(to: 0)
        #expect(model.index == 0)
    }

    @Test func slidesShareTheMusicsLength() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SlideshowModel(library: library((0..<4).map { slidePhoto($0) }), defaults: defaults)
        model.settings.fitsToMusic = true
        #expect(!model.isFittedToMusic, "no music yet")
        func track(_ seconds: Double) -> SlideshowTrack {
            SlideshowTrack(url: URL(filePath: "/missing/a.wav"), duration: seconds, sampleRate: 44_100, channels: 2,
                           waveform: [])
        }
        model.setTrack(track(10))
        #expect(model.slideDuration == 2.5)
        #expect(model.duration == 10)
        model.setTrack(track(2))
        #expect(model.slideDuration == 1)
        #expect(model.isMusicTooShort)
    }

    @Test func choosingAGraphicKeepsACopy() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = try TemporaryDirectory()
        let images = LogoImages(directory: directory.url.appending(path: "Kept"))
        let model = SlideshowModel(library: library([]), defaults: defaults)

        let text = directory.url.appending(path: "Not an image.png")
        try Data("hello".utf8).write(to: text)
        model.chooseGraphic(text, images: images)
        #expect(model.unreadableGraphic == "Not an image.png")
        #expect(model.settings.graphic.imageName == nil)

        let logo = try writeLogo(to: directory.url.appending(path: "Logo.png"))
        model.chooseGraphic(logo, images: images)
        let name = try #require(model.settings.graphic.imageName)
        #expect(images.exists(named: name))
        #expect(model.settings.graphicFileName == "Logo.png")
        #expect(model.unreadableGraphic == nil)
        model.removeGraphic()
        #expect(model.settings.graphic.imageName == nil)
    }

    @Test func theSourcesAreTheSelectionAndTheCollections() throws {
        let (store, ids, directory) = try makeSurveyStore(3)
        _ = directory
        let context = store.viewContext
        let set = PhotoCollection.make(.set, named: "Trips", in: nil, context: context)
        let collection = PhotoCollection.make(.collection, named: "Dunes", in: set, context: context)
        collection.photos = Set(ids.compactMap { context.object(with: $0) as? Photo }.prefix(2))
        try context.save()
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }

        let sources = controller.slideshowSources
        #expect(sources.first?.title == "Current Selection")
        // After the catalog's own Smart Collections.
        let trips = sources.suffix(2)
        #expect(trips.map(\.title) == ["Trips", "Dunes"])
        #expect(trips.map(\.depth) == [0, 1])
        #expect(trips.map(\.isHeading) == [true, false])
        let photos = controller.slideshowPhotos(.collection(collection.id))
        #expect(photos.photos.count == 2)
        #expect(photos.name == "Dunes")
    }

    @Test func theWindowDrawsItsSlides() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let (store, _, directory) = try makeSurveyStore(0)
        _ = directory
        let controller = SlideshowWindowController(library: library([slidePhoto(0), slidePhoto(1)]),
                                                   thumbnails: store.thumbnails, defaults: defaults)
        controller.showWindow(nil)
        defer { controller.close() }
        #expect(controller.window?.title == "New Slideshow")
        #expect(controller.window?.subtitle == "2 photos · 0:10")
        let image = try #require(controller.preview.frameProvider?(CGSize(width: 320, height: 180)))
        #expect(image.extent == CGRect(x: 0, y: 0, width: 320, height: 180))
    }

    @Test func theWindowMenuOpensIt() throws {
        let item = try #require(MainMenu.make().items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.action == #selector(PixelLoupeActions.showSlideshow(_:)) })
        #expect(item.title == "Slideshow")
        #expect(item.keyEquivalent == "s" && item.keyEquivalentModifierMask == [.control, .option, .command])
    }
}

@Suite("Video slideshow export")
struct VideoSlideshowExportTests {
    @Test func fileNamesAreSafe() {
        #expect(SlideshowWindowController.fileName(" A/B: C ", format: .proRes) == "A-B- C.mov")
        #expect(SlideshowWindowController.fileName("", format: .h264) == "Untitled Slideshow.mp4")
    }

    @Test(arguments: [SlideshowSettings.Format.h264, .hevc, .proRes, .m4v])
    func writesAVideoWithItsMusic(format: SlideshowSettings.Format) async throws {
        let directory = try TemporaryDirectory()
        let file = try Fixtures.writeJPEG(to: directory.url.appending(path: "IMG_1.jpg"), width: 600, height: 400)
        var settings = SlideshowSettings()
        settings.resolution = .hd
        settings.aspect = .square
        settings.frameRate = .film
        settings.format = format
        settings.transitionLength = 0.2
        let track = try await SlideshowTrack.load(writeTone(to: directory.url.appending(path: "Tone.wav")))
        let job = SlideshowExporter.Job(slides: [slidePhoto(0, file: file, title: "One"), slidePhoto(1, file: file)],
                                        settings: settings, slideDuration: 1, track: track)
        let url = directory.url.appending(path: "Show.\(format.fileExtension)")
        try await SlideshowExporter.write(job, to: url) { _ in }

        let asset = AVURLAsset(url: url)
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.1)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await video.load(.naturalSize) == CGSize(width: 720, height: 720))
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        #expect(try await audio.load(.timeRange).duration.seconds < 1.2, "a short track isn't looped unless asked")
    }

    @Test func photosThatCannotBeReadAreNamed() async throws {
        let directory = try TemporaryDirectory()
        let file = try Fixtures.writeJPEG(to: directory.url.appending(path: "IMG_1.jpg"))
        let slides = [slidePhoto(0, file: file), slidePhoto(1)]
        #expect(await SlideshowExporter.unreadable(slides).map(\.fileName) == ["IMG_1.jpg"])
    }
}
