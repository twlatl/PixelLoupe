import Foundation

/// One field of the Metadata panel: what it's called, whether it can be edited, and what its
/// button does.
nonisolated struct MetadataField: Sendable, Equatable {
    enum ID: String, Sendable, CaseIterable {
        // File
        case fileName, originalFilename, copyName, sidecarFiles, folder, filePath, fileSize, fileType
        case metadataStatus, metadataDate, audioFile, rating, label
        case fileDimensions, currentDimensions, captureDate, captureTime, camera
        // EXIF
        case dateTimeOriginal, dateTimeDigitized, dateTime
        case exposure, focalLength, focalLength35mm, brightnessValue, exposureBias, isoSpeedRating
        case flash, exposureProgram, meteringMode, make, model, serialNumber, lens, artist, software
        case userComment, gps, altitude, direction
        // DNG
        case dngVersion, dngCompatibility, compatibility, fastLoadData, lossyCompression
        // Descriptive (IPTC core)
        case title, caption, copyright, creator
        case creatorJobTitle, creatorAddress, creatorCity, creatorState, creatorPostalCode, creatorCountry
        case creatorPhone, creatorEmail, creatorWebsite
        case headline, iptcSubjectCode, descriptionWriter, category, otherCategories
        case dateCreated, intellectualGenre, scene, sublocation, city, state, country, isoCountryCode
        case jobIdentifier, instructions, creditLine, source, copyrightStatus, rightsUsageTerms, copyrightInfoURL
        // IPTC Extension
        case imageGUID, personShown, locationCreated, locationShown, nameOfOrgShown, codeOfOrgShown, event
        case artworkShown, additionalModelInfo, modelAge, minorAgeDisclosure, modelReleaseStatus, modelReleaseID
        case imageSupplier, supplierImageID, imageRegistryEntry, maxAvailHeight, maxAvailWidth, sourceType
        case imageCreator, copyrightOwner, licensor, propertyReleaseID
        // 3D
        case projection, createdBy
        // Video
        case duration, trimmedDuration, videoFrameRate, videoAlphaMode, videoDimensions
        case audioChannelType, audioSampleRate, audioSampleType
        case speakerPlacement, tapeName, alternateTapeName, videoScene, shotName, shotDate, shotLocation, logComment
        case videoArtist, album, genre, releaseDate, composer, engineer, instrument
        case comment, client, good, projectName, director, directorOfPhotography, cameraModel
        case cameraAngle, cameraMove, dayOfShoot
    }

    enum Kind: Sendable, Equatable {
        /// Shown from the file or the catalog; can't be edited.
        case readOnly
        /// A one-line text field.
        case text
        /// A text box several lines tall.
        case multiline(lines: Int)
        /// A pop-up menu of values.
        case choice([String])
    }

    /// The small arrow button next to some fields.
    enum Action: Sendable, Equatable {
        /// Shows the photo's folder in the Library.
        case showFolder
        /// Shows the file in the Finder.
        case revealInFinder
        /// Opens the location in Maps.
        case openMap
    }

    let id: ID
    let label: String
    let kind: Kind
    let action: Action?

    var isEditable: Bool { kind != .readOnly }

    private init(_ id: ID, _ label: String, _ kind: Kind = .readOnly, action: Action? = nil) {
        self.id = id
        self.label = label
        self.kind = kind
        self.action = action
    }

    /// The same field under another label (IPTC calls the caption "Description").
    func labelled(_ label: String) -> MetadataField { MetadataField(id, label, kind, action: action) }

    static func field(_ id: ID) -> MetadataField { all[id]! }

    private static let unspecified = ["Unspecified"]

    static let all: [ID: MetadataField] = {
        let fields: [MetadataField] = [
            MetadataField(.fileName, String(localized: "File Name")),
            MetadataField(.originalFilename, String(localized: "Original Filename")),
            MetadataField(.copyName, String(localized: "Copy Name"), .text),
            MetadataField(.sidecarFiles, String(localized: "Sidecar Files")),
            MetadataField(.folder, String(localized: "Folder"), action: .showFolder),
            MetadataField(.filePath, String(localized: "File Path"), action: .revealInFinder),
            MetadataField(.fileSize, String(localized: "File Size")),
            MetadataField(.fileType, String(localized: "File Type")),
            MetadataField(.metadataStatus, String(localized: "Metadata Status")),
            MetadataField(.metadataDate, String(localized: "Metadata Date")),
            MetadataField(.audioFile, String(localized: "Audio File")),
            MetadataField(.rating, String(localized: "Rating")),
            MetadataField(.label, String(localized: "Label"), .choice(ColorLabel.allCases.map(\.title))),
            MetadataField(.fileDimensions, String(localized: "File Dimensions")),
            MetadataField(.currentDimensions, String(localized: "Current Dimensions")),
            MetadataField(.captureDate, String(localized: "Capture Date")),
            MetadataField(.captureTime, String(localized: "Capture Time")),
            MetadataField(.camera, String(localized: "Camera")),

            MetadataField(.dateTimeOriginal, String(localized: "Date Time Original")),
            MetadataField(.dateTimeDigitized, String(localized: "Date Time Digitized")),
            MetadataField(.dateTime, String(localized: "Date Time")),
            MetadataField(.exposure, String(localized: "Exposure")),
            MetadataField(.focalLength, String(localized: "Focal Length")),
            MetadataField(.focalLength35mm, String(localized: "Focal Length 35mm")),
            MetadataField(.brightnessValue, String(localized: "Brightness Value")),
            MetadataField(.exposureBias, String(localized: "Exposure Bias")),
            MetadataField(.isoSpeedRating, String(localized: "ISO Speed Rating")),
            MetadataField(.flash, String(localized: "Flash")),
            MetadataField(.exposureProgram, String(localized: "Exposure Program")),
            MetadataField(.meteringMode, String(localized: "Metering Mode")),
            MetadataField(.make, String(localized: "Make")),
            MetadataField(.model, String(localized: "Model")),
            MetadataField(.serialNumber, String(localized: "Serial Number")),
            MetadataField(.lens, String(localized: "Lens")),
            MetadataField(.artist, String(localized: "Artist")),
            MetadataField(.software, String(localized: "Software")),
            MetadataField(.userComment, String(localized: "User Comment"), .text),
            MetadataField(.gps, String(localized: "GPS"), .text, action: .openMap),
            MetadataField(.altitude, String(localized: "Altitude"), .text),
            MetadataField(.direction, String(localized: "Direction"), .text),

            MetadataField(.dngVersion, String(localized: "DNG Version")),
            MetadataField(.dngCompatibility, String(localized: "DNG Compatibility")),
            MetadataField(.compatibility, String(localized: "Compatibility")),
            MetadataField(.fastLoadData, String(localized: "Fast Load Data")),
            MetadataField(.lossyCompression, String(localized: "Lossy Compression")),

            MetadataField(.title, String(localized: "Title"), .text),
            MetadataField(.caption, String(localized: "Caption"), .multiline(lines: 3)),
            MetadataField(.copyright, String(localized: "Copyright"), .text),
            MetadataField(.creator, String(localized: "Creator"), .text),
            MetadataField(.creatorJobTitle, String(localized: "Job Title"), .text),
            MetadataField(.creatorAddress, String(localized: "Address"), .text),
            MetadataField(.creatorCity, String(localized: "City"), .text),
            MetadataField(.creatorState, String(localized: "State / Province"), .text),
            MetadataField(.creatorPostalCode, String(localized: "Postal Code"), .text),
            MetadataField(.creatorCountry, String(localized: "Country / Region"), .text),
            MetadataField(.creatorPhone, String(localized: "Phone"), .text),
            MetadataField(.creatorEmail, String(localized: "E-Mail"), .text),
            MetadataField(.creatorWebsite, String(localized: "Website"), .text),
            MetadataField(.headline, String(localized: "Headline"), .text),
            MetadataField(.iptcSubjectCode, String(localized: "IPTC Subject Code"), .text),
            MetadataField(.descriptionWriter, String(localized: "Description Writer"), .text),
            MetadataField(.category, String(localized: "Category"), .text),
            MetadataField(.otherCategories, String(localized: "Other Categories"), .text),
            MetadataField(.dateCreated, String(localized: "Date Created"), .text),
            MetadataField(.intellectualGenre, String(localized: "Intellectual Genre"), .text),
            MetadataField(.scene, String(localized: "Scene"), .text),
            MetadataField(.sublocation, String(localized: "Sublocation"), .text),
            MetadataField(.city, String(localized: "City"), .text),
            MetadataField(.state, String(localized: "State"), .text),
            MetadataField(.country, String(localized: "Country / Region"), .text),
            MetadataField(.isoCountryCode, String(localized: "ISO Country Code"), .text),
            MetadataField(.jobIdentifier, String(localized: "Job Identifier"), .text),
            MetadataField(.instructions, String(localized: "Instructions"), .text),
            MetadataField(.creditLine, String(localized: "Credit Line"), .text),
            MetadataField(.source, String(localized: "Source"), .text),
            MetadataField(.copyrightStatus, String(localized: "Copyright Status"), .choice(["Unknown", "Copyrighted", "Public Domain"])),
            MetadataField(.rightsUsageTerms, String(localized: "Rights Usage Terms"), .text),
            MetadataField(.copyrightInfoURL, String(localized: "Copyright Info URL"), .text),

            MetadataField(.imageGUID, String(localized: "Image GUID")),
            MetadataField(.personShown, String(localized: "Person Shown"), .text),
            MetadataField(.locationCreated, String(localized: "Location Created")),
            MetadataField(.locationShown, String(localized: "Location Shown")),
            MetadataField(.nameOfOrgShown, String(localized: "Name of Org Shown"), .text),
            MetadataField(.codeOfOrgShown, String(localized: "Code of Org Shown"), .text),
            MetadataField(.event, String(localized: "Event"), .text),
            MetadataField(.artworkShown, String(localized: "Artwork Shown")),
            MetadataField(.additionalModelInfo, String(localized: "Additional Info"), .text),
            MetadataField(.modelAge, String(localized: "Age"), .text),
            MetadataField(.minorAgeDisclosure, String(localized: "Minor Age Disclosure"), .choice(unspecified + [
                "Age Unknown", "Age 25 or Over", "Age 24", "Age 23", "Age 22", "Age 21", "Age 20", "Age 19", "Age 18",
                "Age 17", "Age 16", "Age 15", "Age 14 or Under",
            ])),
            MetadataField(.modelReleaseStatus, String(localized: "Release Status"), .choice(unspecified + [
                "None", "Not Applicable", "Unlimited Model Releases", "Limited or Incomplete Model Releases",
            ])),
            MetadataField(.modelReleaseID, String(localized: "Release Id"), .text),
            MetadataField(.imageSupplier, String(localized: "Image Supplier")),
            MetadataField(.supplierImageID, String(localized: "Supplier Image ID"), .text),
            MetadataField(.imageRegistryEntry, String(localized: "Image Registry Entry")),
            MetadataField(.maxAvailHeight, String(localized: "Max Avail Height"), .text),
            MetadataField(.maxAvailWidth, String(localized: "Max Avail Width"), .text),
            MetadataField(.sourceType, String(localized: "Source Type"), .choice(unspecified + [
                "Original Digital Capture of a Real Life Scene", "Digitized from a Negative on Film",
                "Digitized from a Positive on Film", "Digitized from a Print on Non-Transparent Media",
                "Created by Software",
            ])),
            MetadataField(.imageCreator, String(localized: "Image Creator")),
            MetadataField(.copyrightOwner, String(localized: "Copyright Owner")),
            MetadataField(.licensor, String(localized: "Licensor")),
            MetadataField(.propertyReleaseID, String(localized: "Release Id"), .text),

            MetadataField(.projection, String(localized: "Projection"), .choice(["", "Equirectangular"])),
            MetadataField(.createdBy, String(localized: "Created By")),

            MetadataField(.duration, String(localized: "Duration")),
            MetadataField(.trimmedDuration, String(localized: "Trimmed Duration")),
            MetadataField(.videoFrameRate, String(localized: "Video Frame Rate")),
            MetadataField(.videoAlphaMode, String(localized: "Video Alpha Mode"), .text),
            MetadataField(.videoDimensions, String(localized: "Video Dimensions")),
            MetadataField(.audioChannelType, String(localized: "Audio Channel Type"), .text),
            MetadataField(.audioSampleRate, String(localized: "Audio Sample Rate")),
            MetadataField(.audioSampleType, String(localized: "Audio Sample Type"), .text),
            MetadataField(.speakerPlacement, String(localized: "Speaker Placement"), .text),
            MetadataField(.tapeName, String(localized: "Tape Name"), .text),
            MetadataField(.alternateTapeName, String(localized: "Alternate Tape Name"), .text),
            MetadataField(.videoScene, String(localized: "Scene"), .text),
            MetadataField(.shotName, String(localized: "Shot Name"), .text),
            MetadataField(.shotDate, String(localized: "Shot Date"), .text),
            MetadataField(.shotLocation, String(localized: "Shot Location"), .text),
            MetadataField(.logComment, String(localized: "Log Comment"), .text),
            MetadataField(.videoArtist, String(localized: "Artist"), .text),
            MetadataField(.album, String(localized: "Album"), .text),
            MetadataField(.genre, String(localized: "Genre"), .text),
            MetadataField(.releaseDate, String(localized: "Release Date"), .text),
            MetadataField(.composer, String(localized: "Composer"), .text),
            MetadataField(.engineer, String(localized: "Engineer"), .text),
            MetadataField(.instrument, String(localized: "Instrument"), .text),
            MetadataField(.comment, String(localized: "Comment"), .text),
            MetadataField(.client, String(localized: "Client"), .text),
            MetadataField(.good, String(localized: "Good"), .choice(["", "Yes", "No"])),
            MetadataField(.projectName, String(localized: "Project Name"), .text),
            MetadataField(.director, String(localized: "Director"), .text),
            MetadataField(.directorOfPhotography, String(localized: "Director of Photography"), .text),
            MetadataField(.cameraModel, String(localized: "Camera Model"), .text),
            MetadataField(.cameraAngle, String(localized: "Camera Angle"), .choice(["", "Establishing Shot", "Extreme Long Shot", "Long Shot",
                "Medium Shot", "Medium Close-Up", "Close-Up", "Extreme Close-Up", "Point of View", "Over the Shoulder"])),
            MetadataField(.cameraMove, String(localized: "Camera Move"), .choice(["", "Aerial", "Boom Up", "Boom Down", "Crane Up", "Crane Down",
                "Dolly In", "Dolly Out", "Pan Left", "Pan Right", "Tilt Up", "Tilt Down", "Tracking", "Zoom In", "Zoom Out"])),
            MetadataField(.dayOfShoot, String(localized: "Day of Shoot"), .text),
        ]
        return Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0) })
    }()
}

/// One of the Metadata panel's views (Lightroom's metadata sets): groups of fields, each group
/// optionally titled.
nonisolated struct MetadataSet: Sendable, Equatable, Identifiable {
    struct Group: Sendable, Equatable {
        var title: String?
        var fields: [MetadataField]
    }

    /// The stable English name, stored in the preferences.
    let id: String
    /// The name shown in the pop-up.
    let title: String
    let groups: [Group]
    /// Large Caption: the caption and copyright as big text boxes with labels above them.
    var isLargeCaption = false

    static func group(_ title: String? = nil, _ ids: MetadataField.ID...) -> Group {
        Group(title: title, fields: ids.map(MetadataField.field))
    }

    private static func group(_ title: String?, _ fields: [MetadataField]) -> Group {
        Group(title: title, fields: fields)
    }

    private static let description = MetadataField.field(.caption).labelled(String(localized: "Description"))

    /// In Lightroom's order.
    static let all: [MetadataSet] = [
        MetadataSet(id: "Default", title: String(localized: "Default"), groups: [
            group(nil, .fileName, .folder, .title, .caption, .copyright, .creator, .rating, .captureDate,
                  .fileDimensions, .currentDimensions),
        ]),
        MetadataSet(id: "All Plug-in Metadata", title: String(localized: "All Plug-in Metadata"), groups: [group(nil, .fileName, .copyName, .folder)]),
        MetadataSet(id: "DNG", title: String(localized: "DNG"), groups: [
            group(nil, .dngVersion, .dngCompatibility, .compatibility),
            group(nil, .fastLoadData, .lossyCompression),
        ]),
        MetadataSet(id: "EXIF", title: String(localized: "EXIF"), groups: [
            group(nil, .fileName, .sidecarFiles, .filePath, .fileDimensions, .currentDimensions),
            group(nil, .dateTimeOriginal, .dateTimeDigitized, .dateTime),
            group(nil, .exposure, .focalLength, .focalLength35mm, .brightnessValue, .exposureBias, .isoSpeedRating,
                  .flash, .exposureProgram, .meteringMode, .make, .model, .serialNumber, .lens, .artist, .software,
                  .userComment, .gps, .altitude, .direction),
        ]),
        MetadataSet(id: "EXIF and IPTC", title: String(localized: "EXIF and IPTC"), groups: [
            group(nil, .fileName, .originalFilename, .sidecarFiles, .copyName, .folder, .fileSize, .fileType,
                  .metadataStatus, .metadataDate, .audioFile),
            group(nil, .rating),
            group(nil, .label),
            group(nil, .title, .caption),
            group(String(localized: "EXIF"), .fileDimensions, .currentDimensions, .exposure, .brightnessValue, .exposureBias, .flash,
                  .exposureProgram, .meteringMode, .isoSpeedRating, .focalLength, .focalLength35mm, .lens,
                  .dateTimeOriginal, .dateTimeDigitized, .dateTime, .make, .model, .serialNumber, .artist, .software,
                  .userComment, .gps, .altitude, .direction),
        ] + iptcGroups),
        MetadataSet(id: "IPTC", title: String(localized: "IPTC"), groups: [group(nil, .fileName, .metadataStatus)] + iptcGroups),
        MetadataSet(id: "IPTC Extension", title: String(localized: "IPTC Extension"), groups: [
            group(nil, .fileName, .metadataStatus, .imageGUID),
            group(String(localized: "Description"), .personShown, .locationCreated, .locationShown, .nameOfOrgShown, .codeOfOrgShown, .event),
            group(String(localized: "Artworks or Objects"), .artworkShown),
            group(String(localized: "Models"), .additionalModelInfo, .modelAge, .minorAgeDisclosure, .modelReleaseStatus, .modelReleaseID),
            group(String(localized: "Admin"), .imageSupplier, .supplierImageID, .imageRegistryEntry, .maxAvailHeight, .maxAvailWidth, .sourceType),
            group(String(localized: "Rights"), .imageCreator, .copyrightOwner, .licensor),
            group(String(localized: "Property"), .propertyReleaseID),
        ]),
        MetadataSet(id: "Large Caption", title: String(localized: "Large Caption"), groups: [group(nil, .caption, .copyright)], isLargeCaption: true),
        MetadataSet(id: "Location", title: String(localized: "Location"), groups: [
            group(nil, .fileName, .originalFilename, .copyName, .folder, .metadataStatus, .audioFile),
            group(nil, .sublocation, .city, .state, .country, .isoCountryCode, .gps, .altitude, .direction),
            group(nil, .title, .caption),
            group(nil, .dateTimeOriginal, .dateTime),
            group(nil, .dateCreated, .intellectualGenre, .scene),
        ]),
        MetadataSet(id: "Minimal", title: String(localized: "Minimal"), groups: [group(nil, .fileName, .rating), group(nil, .caption, .copyright)]),
        MetadataSet(id: "Quick Describe", title: String(localized: "Quick Describe"), groups: [
            group(nil, .fileName, .sidecarFiles, .copyName, .folder, .metadataStatus),
            group(nil, .rating),
            group(nil, .fileDimensions, .currentDimensions, .captureTime, .gps, .camera),
            group(nil, .title, .caption, .copyright, .creator, .sublocation),
        ]),
        MetadataSet(id: "Three Dimensional Projection", title: String(localized: "Three Dimensional Projection"), groups: [group(nil, .projection, .createdBy)]),
        MetadataSet(id: "Video", title: String(localized: "Video"), groups: [
            group(nil, .duration, .trimmedDuration, .videoFrameRate, .videoAlphaMode, .videoDimensions,
                  .audioChannelType, .audioSampleRate, .audioSampleType),
            group(nil, .speakerPlacement, .tapeName, .alternateTapeName, .videoScene, .shotName, .shotDate,
                  .shotLocation, .logComment),
            group(nil, .videoArtist, .album, .genre, .releaseDate, .composer, .engineer, .instrument),
            group(nil, .comment, .client, .good, .projectName, .director, .directorOfPhotography, .cameraModel,
                  .cameraAngle, .cameraMove, .dayOfShoot),
        ]),
    ]

    /// IPTC Core, as Lightroom groups it.
    private static let iptcGroups: [Group] = [
        group(String(localized: "Contact"), .creator, .creatorJobTitle, .creatorAddress, .creatorCity, .creatorState, .creatorPostalCode,
              .creatorCountry, .creatorPhone, .creatorEmail, .creatorWebsite),
        group(String(localized: "Content"), [.field(.headline), description, .field(.iptcSubjectCode), .field(.descriptionWriter),
                          .field(.category), .field(.otherCategories)]),
        group(String(localized: "Image"), .dateCreated, .intellectualGenre, .scene, .sublocation, .city, .state, .country, .isoCountryCode),
        group(String(localized: "Status"), .title, .jobIdentifier, .instructions, .creditLine, .source, .copyrightStatus, .copyright,
              .rightsUsageTerms, .copyrightInfoURL),
    ]

    static func named(_ id: String) -> MetadataSet { all.first { $0.id == id } ?? all[0] }
}
