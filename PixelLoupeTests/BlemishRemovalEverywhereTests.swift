import AppKit
import Foundation
import os
import Testing
@testable import PixelLoupe

/// Blemish Removal wherever edits go (RAW-314): presets, exports, Smart Previews, Lightroom and Revert to Original.
@MainActor
@Suite("Blemish Removal everywhere (RAW-314)", .serialized)
struct BlemishRemovalEverywhereTests {
    private static let tuned = PhotoAdjustments.BlemishRemoval(isEnabled: true, blemishes: 0.7, naturalMarks: 0.3, excluded: [1, 2])

    /// A mark in the middle of the frame, as BlemishStore would find it.
    nonisolated private static func mark(_ id: UInt64, size: Double = 0.06) -> BlemishCandidate {
        let coverage = (0..<64).map { i -> UInt8 in (1...6).contains(i / 8) && (1...6).contains(i % 8) ? 255 : 0 }
        let matte = PhotoAdjustments.ObjectMatte(box: CGRect(x: 0.5 - size / 2, y: 0.5 - size / 2, width: size, height: size), width: 8, height: 8,
                                                 coverage: coverage)
        return BlemishCandidate(id: id, center: .init(x: 0.5, y: 0.5), radius: size / 2, matte: matte, blemish: 0.9, natural: 0)
    }

    // MARK: - Presets

    @Test("A preset carries the switch and sliders, not the marks put back; the photo it's applied to keeps its own")
    func preset() throws {
        var adjustments = PhotoAdjustments()
        adjustments.blemishRemoval = Self.tuned
        let settings = PresetWriter.settings(for: adjustments, sections: [.blemishRemoval])
        guard case .text(let text)? = settings[BlemishRemovalPreset.key] else { Issue.record("not written"); return }
        #expect(!text.contains("1,2") && !text.contains("2,1") && text.contains(#""excluded":[]"#), "\(text)")
        #expect(PresetWriter.settings(for: adjustments, sections: Set(PresetSection.allCases).subtracting([.blemishRemoval]))[BlemishRemovalPreset.key] == nil)

        let data = PresetWriter.xmp(name: "Skin", group: "User Presets", settings: settings)
        let preset = try #require(DevelopPreset.parse(data, url: URL(filePath: "/tmp/Skin.xmp"), defaultGroup: "User Presets"))
        #expect(PresetSection.sections(of: preset.settingKeys) == [.blemishRemoval])
        var photo = PhotoAdjustments()
        photo.light.exposure = 0.5
        photo.blemishRemoval.excluded = [9]
        let applied = preset.applied(to: photo, isRaw: false)
        #expect(applied.blemishRemoval == .init(isEnabled: true, blemishes: 0.7, naturalMarks: 0.3, excluded: [9]))
        #expect(applied.light.exposure == 0.5)

        // A preset without it leaves the photo's alone.
        let other = try #require(DevelopPreset.parse(PresetWriter.xmp(name: "Tone", group: "User Presets",
                                                                       settings: PresetWriter.settings(for: PhotoAdjustments(), sections: [.basicTone])),
                                                     url: URL(filePath: "/tmp/Tone.xmp"), defaultGroup: "User Presets"))
        #expect(other.applied(to: adjustments, isRaw: false).blemishRemoval == Self.tuned)
    }

    @Test("New Preset starts with Blemish Removal unchecked, as Copy Settings and Sync do")
    func uncheckedByDefault() {
        #expect(!PresetSection.blemishRemoval.isCheckedByDefault && PresetSection.allCases.filter { !$0.isCheckedByDefault } == [.hdr, .blemishRemoval])
        #expect(!DevelopSetting.defaultSelection.contains(.blemishRemoval))
        #expect(PresetSection.blemishRemoval.title == "Blemish Removal")
    }

    @Test("Adobe Default and Camera Settings baselines keep the photo's Blemish Removal, as they keep its spots")
    func baselineKeepsIt() {
        var adjustments = PhotoAdjustments()
        adjustments.blemishRemoval = Self.tuned
        adjustments.light.exposure = 1
        for name in ["Adobe Default", "Camera Settings"] {
            let reset = DevelopPreset.baseline(name, from: adjustments)
            #expect(reset.blemishRemoval == Self.tuned && reset.light.exposure == 0, "\(name)")
        }
    }

    // MARK: - Lightroom

    @Test("Nothing about it is written to an exported file's develop settings, and Lightroom settings never turn it on")
    func lightroom() throws {
        var adjustments = PhotoAdjustments()
        adjustments.blemishRemoval = Self.tuned
        let xmp = String(decoding: PresetWriter.developSettingsXMP(for: adjustments), as: UTF8.self)
        #expect(!xmp.contains(BlemishRemovalPreset.key) && !xmp.localizedCaseInsensitiveContains("blemish"))
        #expect(xmp.contains("PixelLoupePortraitLighting"), "PixelLoupe's other settings still are")

        // Lightroom's settings (every section, as an exported file or a Lightroom preset holds them) applied to a photo.
        let all = PresetWriter.xmp(name: "All", group: "User Presets",
                                   settings: PresetWriter.settings(for: PhotoAdjustments(), sections: PresetSection.exported))
        let preset = try #require(DevelopPreset.parse(all, url: URL(filePath: "/tmp/All.xmp"), defaultGroup: "User Presets"))
        #expect(preset.applied(to: PhotoAdjustments(), isRaw: true).blemishRemoval == .init())
    }

    // MARK: - Exports and Smart Previews

    /// Gray with a red square in the middle, as a PNG.
    private func redSquare(at url: URL) throws {
        let context = try #require(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.7, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 147, y: 97, width: 6, height: 6))
        let image = try #require(context.makeImage())
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    }

    nonisolated private static func redness(at point: CGPoint, of image: CGImage) -> Float {
        let ci = CIImage(cgImage: image)
        var data = [Float](repeating: 0, count: 4)
        CIContext().render(ci, toBitmap: &data, rowBytes: 16, bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return data[0] - data[1]
    }

    @Test("An export waits for the blemishes and their fills, and leaves out what was put back")
    func export() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "IMG.png")
        try redSquare(at: url)
        let blemishes = BlemishStore(directory: directory.url.appending(path: "Blemishes")) { _ in [Self.mark(5)] }
        let fills = RemoveFillStore(directory: directory.url.appending(path: "Fills"))

        func exported(_ setting: PhotoAdjustments.BlemishRemoval) async throws -> Float {
            var adjustments = PhotoAdjustments()
            adjustments.blemishRemoval = setting
            let item = ExportItem(source: url, adjustments: adjustments, metadata: PhotoMetadata(), keywords: [], rating: 0, captureDate: .now)
            // Off the main thread, as exports run: the render waits rather than drawing without the fills.
            let image = try await Task.detached {
                try PhotoExporter.render(item, settings: ExportSettings(), watermark: nil) { source in
                    source.blemishes = blemishes
                    source.removeFills = fills
                }.image
            }.value
            return Self.redness(at: CGPoint(x: image.width / 2, y: image.height / 2), of: image)
        }
        let off = try await exported(.init())
        let on = try await exported(.init(isEnabled: true))
        let putBack = try await exported(.init(isEnabled: true, excluded: [5]))
        #expect(off > 0.5 && on < 0.1 && abs(putBack - off) < 0.02, "off \(off), on \(on), put back \(putBack)")
    }

    @Test("With the original offline, marks are found on the Smart Preview, under a key of its own")
    func smartPreview() async throws {
        let directory = try TemporaryDirectory()
        let original = directory.url.appending(path: "IMG_0001.jpg")
        try Fixtures.writeJPEG(to: original, width: 1600, height: 1200)
        let proxy = directory.url.appending(path: "proxy.heic")
        try SmartPreviewWriter.write(original: original, to: proxy)
        let seen = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let blemishes = BlemishStore(directory: directory.url.appending(path: "Blemishes")) { request in
            seen.withLock { $0.append(request.isSmartPreview) }
            return [Self.mark(5)]
        }
        let fills = RemoveFillStore(directory: directory.url.appending(path: "Fills"))
        var adjustments = PhotoAdjustments()
        adjustments.blemishRemoval.isEnabled = true
        let item = ExportItem(source: original, adjustments: adjustments, metadata: PhotoMetadata(), keywords: [], rating: 0,
                              captureDate: .now, smartPreview: proxy)

        func render() async throws -> Bool {
            try await Task.detached {
                try PhotoExporter.render(item, settings: ExportSettings(), watermark: nil) { source in
                    source.blemishes = blemishes
                    source.removeFills = fills
                }.isFromSmartPreview
            }.value
        }
        #expect(try await render() == false)
        try FileManager.default.removeItem(at: original)
        #expect(try await render() == true)
        #expect(seen.withLock { $0 } == [false, true], "found again on the Smart Preview, not taken from the original's")

        let fromOriginal = SubjectMatteStore.Request(source: try #require(DevelopSource(smartPreview: proxy)), adjustments: adjustments)
        var asOriginal = fromOriginal
        asOriginal.isSmartPreview = false
        #expect(BlemishStore.key(fromOriginal) != BlemishStore.key(asOriginal))
    }

    // MARK: - Revert

    @Test("Revert to Original turns it off")
    func revert() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        let photo = Photo(context: store.viewContext)
        photo.id = UUID()
        photo.fileName = "IMG.jpg"
        let url = directory.url.appending(path: photo.fileName)
        try Fixtures.writeJPEG(to: url, width: 600, height: 400)
        photo.filePath = url.path(percentEncoded: false)
        photo.fileType = "JPG"
        photo.pixelWidth = 600
        photo.pixelHeight = 400
        photo.orientation = 1
        photo.captureDate = Date()
        photo.importDate = Date()
        photo.editDate = Date()
        var adjustments = PhotoAdjustments()
        adjustments.blemishRemoval = Self.tuned
        photo.adjustments = adjustments
        try store.viewContext.save()
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }
        controller.state.selectedPhotoIDs = [try #require(controller.state.photoOrder.first)]
        controller.revertToOriginal(nil)
        #expect(photo.adjustments.blemishRemoval == .init() && !photo.adjustments.blemishRemoval.isEnabled)
    }
}
