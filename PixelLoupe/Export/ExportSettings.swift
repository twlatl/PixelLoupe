import CoreGraphics
import Foundation

/// Everything File ▸ Export… decides, laid out like Lightroom's Export dialog. Codable for
/// presets and for Export with Previous; decoding is tolerant, so presets survive new options.
nonisolated struct ExportSettings: Codable, Equatable, Sendable {
    // MARK: Export Location

    enum Destination: String, Codable, Sendable, CaseIterable {
        case specificFolder, sameFolderAsOriginal, chooseLater

        var title: String {
            switch self {
            case .specificFolder: String(localized: "Specific folder")
            case .sameFolderAsOriginal: String(localized: "Same folder as original photo")
            case .chooseLater: String(localized: "Choose folder later (useful for presets)")
            }
        }
    }

    enum ExistingFiles: String, Codable, Sendable, CaseIterable {
        case ask, uniqueName, overwrite, skip

        var title: String {
            switch self {
            case .ask: String(localized: "Ask what to do")
            case .uniqueName: String(localized: "Choose a new name for the exported file")
            case .overwrite: String(localized: "Overwrite WITHOUT WARNING")
            case .skip: String(localized: "Skip")
            }
        }
    }

    var destination = Destination.specificFolder
    /// The folder for `.specificFolder`.
    var folderPath = URL.picturesDirectory.path(percentEncoded: false)
    /// A security-scoped bookmark to `folderPath` (RAW-334), so a sandboxed app can export there after a relaunch.
    var folderBookmark: Data?
    var usesSubfolder = false
    var subfolderName = "Untitled Export"
    var existingFiles = ExistingFiles.ask

    // MARK: File Naming

    enum NamingTemplate: String, Codable, Sendable, CaseIterable {
        case filename, filenameSequence, filenameEdit, customName, customNameSequence, customNameOfTotal, dateFilename

        var title: String {
            switch self {
            case .filename: String(localized: "Filename")
            case .filenameSequence: String(localized: "Filename - Sequence")
            case .filenameEdit: String(localized: "Filename-Edit")
            case .customName: String(localized: "Custom Name")
            case .customNameSequence: String(localized: "Custom Name - Sequence")
            case .customNameOfTotal: String(localized: "Custom Name (x of y)")
            case .dateFilename: String(localized: "Date - Filename")
            }
        }

        var usesCustomText: Bool { [.customName, .customNameSequence, .customNameOfTotal].contains(self) }
        var usesStartNumber: Bool { [.filenameSequence, .customNameSequence].contains(self) }
        var usesDateFormat: Bool { self == .dateFilename }
    }

    enum ExtensionCase: String, Codable, Sendable, CaseIterable {
        case lowercase, uppercase

        var title: String { self == .lowercase ? String(localized: "Lowercase") : String(localized: "Uppercase") }
    }

    static let defaultDateFormat = "YYYY-MM-DD-"
    /// The date formats offered; others can be typed.
    static let dateFormats = [
        defaultDateFormat, "YYYYMMDD", "YYYYMMDD-", "YYYYMMDD_hhmmss", "YYYYMMDD_hhmmss-", "YYYY-MM-DD_hh-mm-ss-",
        "YYMMDD", "YYMMDD-", "DD-MM-YYYY-", "YYYY-",
    ]

    var renames = false
    var namingTemplate = NamingTemplate.filename
    /// A template from the Filename Template Editor, used instead of `namingTemplate`. It's a copy, so presets and
    /// publish services keep their names when the saved template changes or is deleted.
    var filenameTemplate: FilenameTemplate?
    var customText = "Untitled"
    var startNumber = 1
    /// What Date - Filename puts right before the file name: YYYY, YY, MM and DD stand for the capture date's
    /// parts, hh, mm and ss for its time's, and anything else is kept, such as the hyphen that sets the name apart.
    var dateFormat = Self.defaultDateFormat
    var extensionCase = ExtensionCase.lowercase

    var namingUsesCustomText: Bool { renames && (filenameTemplate?.usesCustomText ?? namingTemplate.usesCustomText) }
    var namingUsesStartNumber: Bool { renames && (filenameTemplate?.usesStartNumber ?? namingTemplate.usesStartNumber) }
    /// The editor's templates have their date formats in them.
    var namingUsesDateFormat: Bool { renames && filenameTemplate == nil && namingTemplate.usesDateFormat }

    // MARK: Video (PixelLoupe has no video yet; kept for Lightroom parity)

    var includesVideo = false

    // MARK: File Settings

    enum Format: String, Codable, Sendable, CaseIterable {
        case jpeg, heic, avif, jxl, webp, tiff, png, psd, original

        var title: String {
            switch self {
            case .jpeg: String(localized: "JPEG")
            case .heic: String(localized: "HEIC")
            case .avif: String(localized: "AVIF")
            case .jxl: String(localized: "JPEG XL")
            case .webp: String(localized: "WebP")
            case .tiff: String(localized: "TIFF")
            case .png: String(localized: "PNG")
            case .psd: String(localized: "PSD")
            case .original: String(localized: "Original")
            }
        }

        var fileExtension: String? {
            switch self {
            case .jpeg: "jpg"
            case .heic: "heic"
            case .avif: "avif"
            case .jxl: "jxl"
            case .webp: "webp"
            case .tiff: "tif"
            case .png: "png"
            case .psd: "psd"
            case .original: nil   // the original's
            }
        }

        var isLossy: Bool { self == .jpeg || self == .heic || self == .avif || self == .jxl || self == .webp }
        /// JPEG XL and WebP have a lossless mode of their own.
        var hasLossless: Bool { self == .jxl || self == .webp }
        var hasBitDepth: Bool { self == .tiff || self == .png || self == .psd }
        /// Whether the format holds HDR: a JPEG as an SDR photo with a gain map, the others as HDR pixels.
        var supportsHDR: Bool { self != .webp && self != .original }
    }

    /// The color spaces of HDR files (RAW-350), as Lightroom offers them: these primaries with the PQ transfer function,
    /// which records how bright the highlights are.
    enum HDRColorSpace: String, Codable, Sendable, CaseIterable {
        case sRGB, p3, rec2020

        var title: String {
            switch self {
            case .sRGB: String(localized: "HDR sRGB (Rec. 709)")
            case .p3: String(localized: "HDR P3")
            case .rec2020: String(localized: "HDR Rec. 2020")
            }
        }

        var cgColorSpace: CGColorSpace {
            let name = switch self {
            case .sRGB: CGColorSpace.itur_709_PQ
            case .p3: CGColorSpace.displayP3_PQ
            case .rec2020: CGColorSpace.itur_2100_PQ
            }
            return CGColorSpace(name: name)!
        }

        /// The brightest PQ goes, in stops above SDR white (10,000 nits over the 203 of Rec. 2408's white).
        static let maximumStops = log2(10_000 / 203.0)

        /// The same primaries in SDR, for the SDR photo of a JPEG with a gain map.
        var standardColorSpace: CGColorSpace {
            let name = switch self {
            case .sRGB: CGColorSpace.sRGB
            case .p3: CGColorSpace.displayP3
            case .rec2020: CGColorSpace.itur_2020_sRGBGamma
            }
            return CGColorSpace(name: name)!
        }
    }

    enum ColorSpace: String, Codable, Sendable, CaseIterable {
        case sRGB, displayP3, adobeRGB, proPhotoRGB

        var title: String {
            switch self {
            case .sRGB: String(localized: "sRGB IEC61966-2.1")
            case .displayP3: String(localized: "Display P3")
            case .adobeRGB: String(localized: "Adobe RGB (1998)")
            case .proPhotoRGB: String(localized: "ProPhoto RGB")
            }
        }

        var cgColorSpace: CGColorSpace {
            let name = switch self {
            case .sRGB: CGColorSpace.sRGB
            case .displayP3: CGColorSpace.displayP3
            case .adobeRGB: CGColorSpace.adobeRGB1998
            case .proPhotoRGB: CGColorSpace.rommrgb
            }
            return CGColorSpace(name: name) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        }
    }

    enum TIFFCompression: String, Codable, Sendable, CaseIterable {
        case none, lzw, zip

        var title: String {
            switch self {
            case .none: String(localized: "None")
            case .lzw: String(localized: "LZW")
            case .zip: String(localized: "ZIP")
            }
        }

        /// TIFF tag 259 values.
        var tagValue: Int {
            switch self {
            case .none: 1
            case .lzw: 5
            case .zip: 8
            }
        }
    }

    var format = Format.jpeg
    /// 0…100.
    var quality = 80.0
    /// JPEG XL and WebP only: every pixel exactly, whatever the quality.
    var isLossless = false
    var limitsFileSize = false
    /// Kilobytes.
    var fileSizeLimit = 500
    var colorSpace = ColorSpace.sRGB
    /// HDR Output: photos edited in HDR are written in HDR, in ``hdrColorSpace``. Others, and formats without HDR, are
    /// written as they are without it.
    var outputsHDR = false
    var hdrColorSpace = HDRColorSpace.p3
    /// 8 or 16, for TIFF, PNG and PSD.
    var bitDepth = 8
    var tiffCompression = TIFFCompression.none

    // MARK: Image Sizing

    enum ResizeMode: String, Codable, Sendable, CaseIterable {
        case widthHeight, dimensions, longEdge, shortEdge, megapixels, percentage

        var title: String {
            switch self {
            case .widthHeight: String(localized: "Width & Height")
            case .dimensions: String(localized: "Dimensions")
            case .longEdge: String(localized: "Long Edge")
            case .shortEdge: String(localized: "Short Edge")
            case .megapixels: String(localized: "Megapixels")
            case .percentage: String(localized: "Percentage")
            }
        }
    }

    enum SizeUnit: String, Codable, Sendable, CaseIterable {
        case pixels, inches, centimeters

        var title: String {
            switch self {
            case .pixels: String(localized: "pixels")
            case .inches: String(localized: "in")
            case .centimeters: String(localized: "cm")
            }
        }
    }

    enum ResolutionUnit: String, Codable, Sendable, CaseIterable {
        case pixelsPerInch, pixelsPerCentimeter

        var title: String { self == .pixelsPerInch ? String(localized: "pixels per inch") : String(localized: "pixels per cm") }
    }

    var resizes = false
    var resizeMode = ResizeMode.longEdge
    var width = 1000.0
    var height = 1000.0
    /// The long or short edge's size.
    var edge = 1000.0
    var megapixels = 12.0
    var percentage = 100.0
    var sizeUnit = SizeUnit.pixels
    var doesNotEnlarge = true
    var resolution = 240.0
    var resolutionUnit = ResolutionUnit.pixelsPerInch

    // MARK: Output Sharpening

    enum SharpenMedium: String, Codable, Sendable, CaseIterable {
        case screen, mattePaper, glossyPaper

        var title: String {
            switch self {
            case .screen: String(localized: "Screen")
            case .mattePaper: String(localized: "Matte Paper")
            case .glossyPaper: String(localized: "Glossy Paper")
            }
        }
    }

    enum SharpenAmount: String, Codable, Sendable, CaseIterable {
        case low, standard, high

        var title: String {
            switch self {
            case .low: String(localized: "Low")
            case .standard: String(localized: "Standard")
            case .high: String(localized: "High")
            }
        }
    }

    var sharpens = false
    var sharpenMedium = SharpenMedium.screen
    var sharpenAmount = SharpenAmount.standard

    // MARK: Metadata

    enum MetadataInclusion: String, Codable, Sendable, CaseIterable {
        case copyrightOnly, copyrightAndContact, allExceptCameraAndRaw, allExceptRaw, all

        var title: String {
            switch self {
            case .copyrightOnly: String(localized: "Copyright Only")
            case .copyrightAndContact: String(localized: "Copyright & Contact Info Only")
            case .allExceptCameraAndRaw: String(localized: "All Except Camera & Camera Raw Info")
            case .allExceptRaw: String(localized: "All Except Camera Raw Info")
            case .all: String(localized: "All Metadata")
            }
        }

        /// Whether the photo's other metadata (and so person and location info) is included.
        var includesDescriptive: Bool { self != .copyrightOnly && self != .copyrightAndContact }
    }

    var metadata = MetadataInclusion.all
    var removesPersonInfo = false
    var removesLocationInfo = false
    /// Also write each keyword's path from the top of the keyword tree ("Places|Ireland|Dublin") as
    /// `lr:hierarchicalSubject`, which Lightroom and other apps read back as a hierarchy (RAW-182).
    var writesKeywordHierarchy = false

    // MARK: Watermarking

    var watermarks = false
    var watermarkName = WatermarkPresets.simpleCopyrightName

    // MARK: Borders

    enum BorderColor: String, Codable, Sendable, CaseIterable {
        case black, white

        var title: String { self == .black ? String(localized: "Black") : String(localized: "White") }
    }

    enum BorderStyle: String, Codable, Sendable, CaseIterable {
        /// The same width on every side.
        case width
        /// A print-sized frame the whole photo is centered in, with border on every side.
        case frame
    }

    enum FrameSize: String, Codable, Sendable, CaseIterable {
        case threeByFive, fourBySix, fiveBySeven, eightByEight

        /// Inches, the short side first.
        var inches: (short: Double, long: Double) {
            switch self {
            case .threeByFive: (3, 5)
            case .fourBySix: (4, 6)
            case .fiveBySeven: (5, 7)
            case .eightByEight: (8, 8)
            }
        }

        var title: String { String(localized: "\(Int(inches.short)) × \(Int(inches.long)) in") }
    }

    static let borderWidthRange = 1.0...500.0

    var borders = false
    var borderColor = BorderColor.white
    var borderStyle = BorderStyle.width
    /// Pixels on each side, for the width style.
    var borderWidth = 50.0
    var frameSize = FrameSize.fourBySix

    // MARK: Post-Processing

    enum AfterExport: String, Codable, Sendable, CaseIterable {
        case nothing, showInFinder, openInApplication

        var title: String {
            switch self {
            case .nothing: String(localized: "Do nothing")
            case .showInFinder: String(localized: "Show in Finder")
            case .openInApplication: String(localized: "Open in Other Application…")
            }
        }
    }

    var afterExport = AfterExport.nothing
    var applicationPath: String?
    /// A security-scoped bookmark to `applicationPath` (RAW-334).
    var applicationBookmark: Data?

    /// The folder for `.specificFolder`, through its bookmark.
    var folderURL: URL { SecurityScopedBookmark.url(bookmark: folderBookmark, path: folderPath, isDirectory: true) }

    /// The app for Open in Other Application, through its bookmark.
    var applicationURL: URL? {
        applicationPath.map { SecurityScopedBookmark.url(bookmark: applicationBookmark, path: $0, isDirectory: false) }
    }

    /// Chooses the export folder (from an open panel), with its bookmark.
    mutating func setFolder(_ url: URL) {
        folderPath = url.path(percentEncoded: false)
        folderBookmark = SecurityScopedBookmark.make(for: url)
    }

    /// Chooses the app for Open in Other Application (from an open panel), with its bookmark.
    mutating func setApplication(_ url: URL) {
        applicationPath = url.path(percentEncoded: false)
        applicationBookmark = SecurityScopedBookmark.make(for: url, readOnly: true)
    }

    init() {}

    // Tolerant decoding: missing keys keep their defaults.
    init(from decoder: any Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let decoded = try? container.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        read(.destination, &destination); read(.folderPath, &folderPath); read(.usesSubfolder, &usesSubfolder)
        folderBookmark = try? container.decodeIfPresent(Data.self, forKey: .folderBookmark)
        applicationBookmark = try? container.decodeIfPresent(Data.self, forKey: .applicationBookmark)
        read(.subfolderName, &subfolderName); read(.existingFiles, &existingFiles)
        read(.renames, &renames); read(.namingTemplate, &namingTemplate); read(.customText, &customText)
        filenameTemplate = try? container.decodeIfPresent(FilenameTemplate.self, forKey: .filenameTemplate)
        read(.startNumber, &startNumber); read(.dateFormat, &dateFormat); read(.extensionCase, &extensionCase)
        read(.includesVideo, &includesVideo)
        read(.format, &format); read(.quality, &quality); read(.isLossless, &isLossless); read(.limitsFileSize, &limitsFileSize)
        read(.fileSizeLimit, &fileSizeLimit); read(.colorSpace, &colorSpace); read(.bitDepth, &bitDepth)
        read(.tiffCompression, &tiffCompression)
        read(.outputsHDR, &outputsHDR); read(.hdrColorSpace, &hdrColorSpace)
        read(.resizes, &resizes); read(.resizeMode, &resizeMode); read(.width, &width); read(.height, &height)
        read(.edge, &edge); read(.megapixels, &megapixels); read(.percentage, &percentage)
        read(.sizeUnit, &sizeUnit); read(.doesNotEnlarge, &doesNotEnlarge); read(.resolution, &resolution)
        read(.resolutionUnit, &resolutionUnit)
        read(.sharpens, &sharpens); read(.sharpenMedium, &sharpenMedium); read(.sharpenAmount, &sharpenAmount)
        read(.metadata, &metadata); read(.removesPersonInfo, &removesPersonInfo); read(.removesLocationInfo, &removesLocationInfo)
        read(.writesKeywordHierarchy, &writesKeywordHierarchy)
        read(.watermarks, &watermarks); read(.watermarkName, &watermarkName)
        read(.borders, &borders); read(.borderColor, &borderColor); read(.borderStyle, &borderStyle)
        read(.borderWidth, &borderWidth); read(.frameSize, &frameSize)
        read(.afterExport, &afterExport)
        applicationPath = try? container.decodeIfPresent(String.self, forKey: .applicationPath)
    }

    // MARK: - Derived values

    /// Whether a photo with `adjustments` is written in HDR.
    func writesHDR(_ adjustments: PhotoAdjustments) -> Bool {
        outputsHDR && format.supportsHDR && adjustments.hdr.isEnabled
    }

    /// Pixels per inch.
    var pixelsPerInch: Double {
        resolutionUnit == .pixelsPerInch ? resolution : resolution * 2.54
    }

    /// A length in the size unit, as pixels at the export resolution.
    func pixels(_ value: Double) -> Double {
        switch sizeUnit {
        case .pixels: value
        case .inches: value * pixelsPerInch
        case .centimeters: value / 2.54 * pixelsPerInch
        }
    }

    /// Whether the photo goes in a frame, whose size replaces Resize to Fit's.
    var usesFrame: Bool { borders && borderStyle == .frame && format != .original }

    /// A frame's size in pixels at the export resolution, turned the way a photo of `size` is.
    func framePixels(for size: CGSize) -> CGSize {
        let short = max(1, (frameSize.inches.short * pixelsPerInch).rounded())
        let long = max(1, (frameSize.inches.long * pixelsPerInch).rounded())
        return size.width > size.height ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }

    /// The least border, in whole pixels, between a photo of `size` and each side of its frame: 5% of
    /// the frame's short side. Two sides have more where the photo's shape differs from the frame's.
    func frameMargin(for size: CGSize) -> CGFloat {
        let frame = framePixels(for: size)
        return (min(frame.width, frame.height) * 0.05).rounded()
    }

    /// The border's whole pixels on each side of a photo of `size`, 0 without one. When resizing, the
    /// border takes its room from the photo, so it's held to a quarter of the output's short side.
    func borderPixels(for size: CGSize) -> CGFloat {
        guard borders, borderStyle == .width, format != .original else { return 0 }
        let width = CGFloat(borderWidth.clamped(to: Self.borderWidthRange).rounded())
        guard resizes else { return width }
        let short = min(size.width, size.height) * scale(for: size)
        return min(width, (short / 4).rounded(.down))
    }

    /// The scale (of the photo as shown, after cropping) that the photo is rendered at, leaving room
    /// for its border or fitting it in its frame.
    func photoScale(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        if usesFrame {
            let frame = framePixels(for: size), margin = frameMargin(for: size)
            return min((frame.width - 2 * margin) / size.width, (frame.height - 2 * margin) / size.height)
        }
        return scale(for: size, border: borderPixels(for: size))
    }

    /// The scale (of the photo as shown, after cropping) Resize to Fit asks for, with `border` pixels
    /// on each side counted in the size.
    func scale(for size: CGSize, border: CGFloat = 0) -> CGFloat {
        guard resizes, format != .original, size.width > 0, size.height > 0 else { return 1 }
        let long = max(size.width, size.height), short = min(size.width, size.height)
        var scale: CGFloat = switch resizeMode {
        case .widthHeight:
            // Fits inside the box, whichever way the photo is turned.
            min((pixels(width) - 2 * border) / size.width, (pixels(height) - 2 * border) / size.height)
        case .dimensions:
            // The larger value applies to the long edge.
            min((pixels(max(width, height)) - 2 * border) / long, (pixels(min(width, height)) - 2 * border) / short)
        case .longEdge:
            (pixels(edge) - 2 * border) / long
        case .shortEdge:
            (pixels(edge) - 2 * border) / short
        case .megapixels:
            // (width × s + 2 × border) × (height × s + 2 × border) = the pixels asked for.
            (sqrt(border * border * (long - short) * (long - short) + megapixels * 1_000_000 * long * short)
                - border * (long + short)) / (long * short)
        case .percentage:
            percentage / 100 - 2 * border / short
        }
        if doesNotEnlarge { scale = min(scale, 1) }
        return max(scale, 1 / max(long, 1))
    }
}
