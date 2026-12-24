import Foundation
import ImageIO

/// The `.xmp` file beside a photo, as Lightroom and other apps write it for files they don't change.
/// Import reads its keywords, rating, IPTC fields and location, which win over the photo file's own,
/// and copies it along with the photo.
nonisolated struct XMPSidecar: Sendable {
    var url: URL
    /// `nil` when the sidecar says nothing about keywords, so the file's own stand.
    var keywords: [String]?
    /// Whether the sidecar has a rating at all: an unrated one clears the file's.
    var hasRating = false
    var rating: Int?
    /// Editable metadata fields that differ from the file's, for the catalog.
    var values: [MetadataField.ID: String] = [:]
    var location: GPSCoordinate?

    /// `IMG_1.CR3.xmp`, else `IMG_1.xmp`. The second belongs to the raw photo, so another file of the
    /// same name (`sharesNameWithRaw`) doesn't take it.
    static func url(for photo: URL, sharesNameWithRaw: Bool = false) -> URL? {
        var names = [photo.appendingPathExtension("xmp"), photo.appendingPathExtension("XMP")]
        if !sharesNameWithRaw {
            let base = photo.deletingPathExtension()
            names += [base.appendingPathExtension("xmp"), base.appendingPathExtension("XMP")]
        }
        return names.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// `nil` when there's no sidecar, or it isn't XMP.
    static func read(for photo: URL, sharesNameWithRaw: Bool = false) -> XMPSidecar? {
        guard let url = url(for: photo, sharesNameWithRaw: sharesNameWithRaw),
              let data = try? Data(contentsOf: url),
              let xmp = CGImageMetadataCreateFromXMPData(data as CFData) else { return nil }
        var sidecar = XMPSidecar(url: url)

        if let tag = CGImageMetadataCopyTagWithPath(xmp, nil, "dc:subject" as CFString),
           let items = CGImageMetadataTagCopyValue(tag) as? [CGImageMetadataTag] {
            var metadata = ImageMetadata()
            metadata.mergeKeywords(items.compactMap { CGImageMetadataTagCopyValue($0) as? String })
            sidecar.keywords = metadata.keywords
        }
        sidecar.hasRating = CGImageMetadataCopyTagWithPath(xmp, nil, "xmp:Rating" as CFString) != nil
        sidecar.rating = ImageMetadata.xmpRating(xmp)

        var fields = FileMetadata()
        fields.merge(xmp: xmp)
        let file = FileMetadata.read(from: photo)
        for (id, value) in fields.values
        where id != .label && id != .metadataDate && MetadataField.field(id).isEditable && file[id] != value {
            sidecar.values[id] = value
        }

        func text(_ path: String) -> String? {
            CGImageMetadataCopyStringValueWithPath(xmp, nil, path as CFString) as String?
        }
        if let latitude = text("exif:GPSLatitude").flatMap(coordinate),
           let longitude = text("exif:GPSLongitude").flatMap(coordinate) {
            sidecar.location = GPSCoordinate(latitude: latitude, longitude: longitude)
        }
        if let altitude = text("exif:GPSAltitude").flatMap(number) {
            let formatted = String(format: "%.1f m", text("exif:GPSAltitudeRef") == "1" ? -altitude : altitude)
            if file[.altitude] != formatted { sidecar.values[.altitude] = formatted }
        }
        return sidecar
    }

    /// XMP's GPS coordinate, `37,46.4957N` or `37,46,29.7N`, in signed degrees.
    static func coordinate(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let direction = text.last, "NSEW".contains(direction) else { return nil }
        let parts = text.dropLast().split(separator: ",").map { Double($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
        let degrees = zip(parts.compactMap { $0 }, [1.0, 60, 3600]).reduce(0) { $0 + $1.0 / $1.1 }
        return "SW".contains(direction) ? -degrees : degrees
    }

    /// A number written as a fraction (`1234/10`) or a decimal.
    private static func number(_ text: String) -> Double? {
        let parts = text.split(separator: "/").map { Double($0) }
        if parts.count == 2, let top = parts[0], let bottom = parts[1], bottom != 0 { return top / bottom }
        return parts.count == 1 ? parts[0] : nil
    }

    /// Where the copy of this sidecar goes, named to match the photo's copy the way this one matches
    /// the original.
    func destination(for copy: URL, of original: URL, extensionCase: ImportRenaming.ExtensionCase) -> URL {
        let keepsExtension = url.deletingPathExtension().lastPathComponent
            .caseInsensitiveCompare(original.lastPathComponent) == .orderedSame
        return (keepsExtension ? copy : copy.deletingPathExtension())
            .appendingPathExtension(extensionCase.apply(url.pathExtension))
    }

    /// The fields and location, on a new photo. Keywords and rating are already in its `ImageMetadata`.
    func apply(to photo: Photo) {
        guard !values.isEmpty || location != nil else { return }
        var metadata = photo.metadata
        for (id, value) in values { metadata[id] = value }
        photo.metadata = metadata
        // At full precision, and only when it isn't where the file already says.
        if let location, photo.fileLocation.map({
            abs($0.latitude - location.latitude) >= 0.00001 || abs($0.longitude - location.longitude) >= 0.00001
        }) ?? true {
            photo.setLocationOverride(.set, location)
        }
    }
}
