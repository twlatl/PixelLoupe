import CoreGraphics
import Foundation

/// The fields a grid cell's labels (and the loupe's info overlay) can show: Lightroom's list, under
/// Lightroom's names. The raw values are what's saved.
nonisolated enum PhotoLabelField: String, Codable, CaseIterable, Sendable {
    case copyNameOrFileBaseName
    case fileName, fileBaseName, fileExtension, copyName, folder
    case copyNameOrFileName, copyNameAndFileName, fileNameAndCopyName, fileBaseNameAndCopyName, copyNameAndFileBaseName
    case commonAttributes, rating, label, ratingAndLabel
    case captureDate, currentDimensions, megapixels
    case caption, copyright, title, sublocation, creator
    case commonPhotoSettings, exposureAndISO, exposure, lensSetting
    case iso, focalLength, exposureTime, fStop
    case exposureBias, exposureProgram, meteringMode
    case camera, cameraModel, cameraSerialNumber, lens, cameraAndLens, cameraAndLensSetting

    /// The pop-up's sections, separated as in Lightroom's.
    static let groups: [[PhotoLabelField]] = [
        [.copyNameOrFileBaseName],
        [.fileName, .fileBaseName, .fileExtension, .copyName, .folder],
        [.copyNameOrFileName, .copyNameAndFileName, .fileNameAndCopyName, .fileBaseNameAndCopyName, .copyNameAndFileBaseName],
        [.commonAttributes, .rating, .label, .ratingAndLabel],
        [.captureDate, .currentDimensions, .megapixels],
        [.caption, .copyright, .title, .sublocation, .creator],
        [.commonPhotoSettings, .exposureAndISO, .exposure, .lensSetting],
        [.iso, .focalLength, .exposureTime, .fStop],
        [.exposureBias, .exposureProgram, .meteringMode],
        [.camera, .cameraModel, .cameraSerialNumber, .lens, .cameraAndLens, .cameraAndLensSetting],
    ]

    var menuTitle: String {
        switch self {
        case .copyNameOrFileBaseName: String(localized: "Copy Name or File Base Name")
        case .fileName: String(localized: "File Name")
        case .fileBaseName: String(localized: "File Base Name")
        case .fileExtension: String(localized: "File Extension")
        case .copyName: String(localized: "Copy Name")
        case .folder: String(localized: "Folder")
        case .copyNameOrFileName: String(localized: "Copy Name or File Name")
        case .copyNameAndFileName: String(localized: "Copy Name and File Name")
        case .fileNameAndCopyName: String(localized: "File Name and Copy Name")
        case .fileBaseNameAndCopyName: String(localized: "File Base Name and Copy Name")
        case .copyNameAndFileBaseName: String(localized: "Copy Name and File Base Name")
        case .commonAttributes: String(localized: "Common Attributes")
        case .rating: String(localized: "Rating")
        case .label: String(localized: "Label")
        case .ratingAndLabel: String(localized: "Rating and Label")
        case .captureDate: String(localized: "Capture Date/Time")
        case .currentDimensions: String(localized: "Current Dimensions")
        case .megapixels: String(localized: "Megapixels")
        case .caption: String(localized: "Caption")
        case .copyright: String(localized: "Copyright")
        case .title: String(localized: "Title")
        case .sublocation: String(localized: "Sublocation")
        case .creator: String(localized: "Creator")
        case .commonPhotoSettings: String(localized: "Common Photo Settings")
        case .exposureAndISO: String(localized: "Exposure and ISO")
        case .exposure: String(localized: "Exposure")
        case .lensSetting: String(localized: "Lens Setting")
        case .iso: String(localized: "ISO Speed Rating")
        case .focalLength: String(localized: "Focal Length")
        case .exposureTime: String(localized: "Exposure Time")
        case .fStop: String(localized: "F-Stop")
        case .exposureBias: String(localized: "Exposure Bias")
        case .exposureProgram: String(localized: "Exposure Program")
        case .meteringMode: String(localized: "Metering Mode")
        case .camera: String(localized: "Camera")
        case .cameraModel: String(localized: "Camera Model")
        case .cameraSerialNumber: String(localized: "Camera Serial Number")
        case .lens: String(localized: "Lens")
        case .cameraAndLens: String(localized: "Camera + Lens")
        case .cameraAndLensSetting: String(localized: "Camera + Lens Setting")
        }
    }

    /// Whether the photo's file has to be read for the text: what the catalog doesn't hold.
    func needsFile(for photo: Photo) -> Bool {
        switch self {
        case .exposureBias, .exposureProgram, .meteringMode, .cameraSerialNumber: true
        case .sublocation: photo.metadata[.sublocation] == nil
        default: false
        }
    }

    /// The label's text for `photo`, empty when it has nothing to show. `file` is nil until the file
    /// has been read (see ``needsFile(for:)``). Call on the photo's context.
    func text(for photo: Photo, file: PhotoFileFields?) -> String {
        let fileName = photo.fileName
        let baseName = (fileName as NSString).deletingPathExtension
        let copy = photo.isVirtualCopy ? (photo.copyName ?? String(localized: "Copy")) : nil

        func joined(_ parts: [String?], _ separator: String) -> String {
            parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: separator)
        }
        var shooting: ShootingInfo {
            ShootingInfo(iso: photo.iso > 0 ? Int(photo.iso) : nil, focalLength: photo.focalLength > 0 ? photo.focalLength : nil,
                         aperture: photo.aperture > 0 ? photo.aperture : nil,
                         exposureTime: photo.shutterSpeed > 0 ? photo.shutterSpeed : nil)
        }
        var exposure: String {
            let shot = shooting
            guard let time = shot.exposureTimeText else { return shot.apertureText ?? "" }
            return shot.apertureText.map { String(localized: "\(time) at \($0)") } ?? time
        }
        var lensSetting: String { joined([shooting.focalLengthText, photo.lensModel], ", ") }
        var camera: String? { FileMetadata.cameraName(make: photo.cameraMake, model: photo.cameraModel) }
        var stars: String { photo.rating > 0 ? String(repeating: "★", count: Int(photo.rating)) : "" }
        var labelName: String? { photo.label == .none ? photo.labelText : photo.label.title }
        /// The size after rotation and cropping, as the loupe shows it.
        var size: (width: Int, height: Int)? {
            guard photo.pixelWidth > 0, photo.pixelHeight > 0 else { return nil }
            let adjustments = photo.adjustments
            var width = Double(photo.pixelWidth), height = Double(photo.pixelHeight)
            if (photo.orientation >= 5) != adjustments.orientation.swapsDimensions { swap(&width, &height) }
            return (Int((width * adjustments.crop.rect.width).rounded()), Int((height * adjustments.crop.rect.height).rounded()))
        }

        switch self {
        case .copyNameOrFileBaseName: return copy ?? baseName
        case .fileName: return fileName
        case .fileBaseName: return baseName
        case .fileExtension: return (fileName as NSString).pathExtension.uppercased()
        case .copyName: return copy ?? ""
        case .folder: return photo.folder?.name ?? photo.fileURL.deletingLastPathComponent().lastPathComponent
        case .copyNameOrFileName: return copy ?? fileName
        case .copyNameAndFileName: return joined([copy, fileName], " / ")
        case .fileNameAndCopyName: return joined([fileName, copy], " / ")
        case .fileBaseNameAndCopyName: return joined([baseName, copy], " / ")
        case .copyNameAndFileBaseName: return joined([copy, baseName], " / ")
        case .commonAttributes:
            return joined([stars, photo.photoFlag == .unflagged ? nil : photo.photoFlag.title, labelName], "  ")
        case .rating: return stars
        case .label: return labelName ?? ""
        case .ratingAndLabel: return joined([stars, labelName], "  ")
        case .captureDate: return photo.captureDate.formatted(date: .numeric, time: .standard)
        case .currentDimensions: return size.map { "\($0.width) x \($0.height)" } ?? ""
        case .megapixels:
            guard let size else { return "" }
            let megapixels = Double(size.width * size.height) / 1_000_000
            return String(localized: "\(megapixels.formatted(.number.precision(.fractionLength(1)))) MP")
        case .caption: return photo.captionText ?? ""
        case .copyright: return photo.copyrightText ?? ""
        case .title: return photo.titleText ?? ""
        case .sublocation: return photo.metadata[.sublocation] ?? file?.sublocation ?? ""
        case .creator: return photo.creatorText ?? ""
        case .commonPhotoSettings: return joined([exposure, shooting.focalLengthText, shooting.isoText], ", ")
        case .exposureAndISO: return joined([exposure, shooting.isoText], ", ")
        case .exposure: return exposure
        case .lensSetting: return lensSetting
        case .iso: return shooting.isoText ?? ""
        case .focalLength: return shooting.focalLengthText ?? ""
        case .exposureTime: return shooting.exposureTimeText ?? ""
        case .fStop: return shooting.apertureText ?? ""
        case .exposureBias: return file?.exposureBias ?? ""
        case .exposureProgram: return file?.exposureProgram ?? ""
        case .meteringMode: return file?.meteringMode ?? ""
        case .camera: return camera ?? ""
        case .cameraModel: return photo.cameraModel ?? ""
        case .cameraSerialNumber: return file?.serialNumber ?? ""
        case .lens: return photo.lensModel ?? ""
        case .cameraAndLens: return joined([camera, photo.lensModel], ", ")
        case .cameraAndLensSetting: return joined([camera, lensSetting], ", ")
        }
    }
}

/// The label fields only a photo's file has.
nonisolated struct PhotoFileFields: Sendable, Equatable {
    var exposureBias: String?
    var exposureProgram: String?
    var meteringMode: String?
    var serialNumber: String?
    var sublocation: String?

    init(_ metadata: FileMetadata) {
        exposureBias = metadata[.exposureBias]
        exposureProgram = metadata[.exposureProgram]
        meteringMode = metadata[.meteringMode]
        serialNumber = metadata[.serialNumber]
        sublocation = metadata[.sublocation]
    }
}

/// Reads and remembers ``PhotoFileFields``. The reads happen on a queue of their own, a few at a time, so
/// scrolling never waits for a disk and a slow one doesn't tie up Swift's threads.
final class PhotoFileFieldsCache {
    static let shared = PhotoFileFieldsCache()

    private var values: [URL: PhotoFileFields] = [:]
    private var loads: [URL: Task<PhotoFileFields?, Never>] = [:]
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func cached(for url: URL) -> PhotoFileFields? { values[url] }

    /// The file's fields, or nil when it can't be found (nothing is remembered, so it's tried again).
    func load(_ url: URL) async -> PhotoFileFields? {
        if let value = values[url] { return value }
        if let load = loads[url] { return await load.value }
        let queue = queue
        let load = Task<PhotoFileFields?, Never> {
            await withCheckedContinuation { continuation in
                queue.addOperation {
                    let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
                    continuation.resume(returning: exists ? PhotoFileFields(FileMetadata.read(from: url)) : nil)
                }
            }
        }
        loads[url] = load
        let value = await load.value
        loads[url] = nil
        values[url] = value
        return value
    }
}
