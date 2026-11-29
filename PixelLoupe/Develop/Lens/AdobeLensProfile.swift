import Foundation

/// Adobe lens correction profiles (`.lcp`, the XMP files Lightroom and Camera Raw use, RAW-319),
/// converted to LensFun calibrations so they sit alongside the bundled database: the same menus,
/// matching, interpolation and rendering.
///
/// An LCP file lists calibrations (`rdf:li`), each for one focal length, aperture and focus distance,
/// with Adobe's camera model: radii in units of the focal length (`FocalLengthX` × the image's long
/// side), distortion `rd = ru · (1 + k1·ru² + k2·ru⁴ + k3·ru⁶)`, red and blue as scaled and distorted
/// copies of green, and vignetting as a falloff `1 + α1·r² + α2·r⁴ + α3·r⁶`. Properties are written
/// either as elements or as attributes (Adobe's own files use attributes), and both are read.
///
/// Not converted: fisheye models, the tangential terms and an off-center optical center (nearly every
/// profile has the center in the middle; PixelLoupe's corrections are radial about the center).
nonisolated enum AdobeLensProfile {
    /// The lenses in an LCP file: usually one; none when it isn't a lens profile or has nothing PixelLoupe
    /// can apply.
    static func lenses(from data: Data) -> [LensFunDatabase.Lens] {
        read(data).lenses
    }

    struct Contents {
        var lenses: [LensFunDatabase.Lens] = []
        /// The file is a profile, but only of fisheye calibrations, which PixelLoupe can't apply.
        var isFisheye = false
    }

    static func read(_ data: Data) -> Contents {
        let parser = Parser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() || !parser.entries.isEmpty else { return Contents() }
        // Fisheye calibrations measure radii differently: PixelLoupe's corrections are rectilinear.
        var entries = parser.entries.filter { $0.focalLength != nil && $0.models["FisheyeModel"] == nil }
        let isFisheye = entries.isEmpty && parser.entries.contains { $0.models["FisheyeModel"] != nil }
        // A file with Camera Raw and JPEG calibrations: PixelLoupe renders the RAW data.
        if entries.contains(where: { $0.properties["CameraRawProfile"]?.lowercased() == "true" }) {
            entries.removeAll { $0.properties["CameraRawProfile"]?.lowercased() == "false" }
        }

        var groups: [(key: String, entries: [Entry])] = []
        for entry in entries {
            let key = [entry.properties["Make"], entry.properties["Model"], entry.properties["Lens"],
                       entry.properties["LensPrettyName"], entry.properties["ProfileName"], entry.properties["SensorFormatFactor"]]
                .map { $0 ?? "" }.joined(separator: "\t")
            if let index = groups.firstIndex(where: { $0.key == key }) {
                groups[index].entries.append(entry)
            } else {
                groups.append((key, [entry]))
            }
        }
        return Contents(lenses: groups.compactMap { lens(from: $0.entries) }, isFisheye: isFisheye)
    }

    // MARK: - Converting

    /// LensFun's units: distortion and TCA radii of 1 at half the calibration frame's short side,
    /// vignetting at half its diagonal.
    static func lens(from entries: [Entry]) -> LensFunDatabase.Lens? {
        guard let first = entries.first else { return nil }
        let names = names(first.properties)
        guard !names.model.isEmpty else { return nil }
        let cropFactor = first.number("SensorFormatFactor").flatMap { $0 > 0 ? $0 : nil } ?? 1
        var lens = LensFunDatabase.Lens(
            maker: names.maker, models: names.models, mounts: [],
            cropFactor: cropFactor, aspectRatio: aspectRatio(first),
            origin: .adobe(
                profileName: first.properties["ProfileName"] ?? "",
                cameraMake: first.properties["Make"] ?? "",
                cameraModel: first.properties["Model"]
            )
        )

        // Distortion and chromatic aberration are calibrated per focal length in LensFun: take each
        // focal length's farthest-focused calibrations (averaged when there are several).
        var byFocal: [Double: [Entry]] = [:]
        for entry in entries where entry.models["PerspectiveModel"] != nil {
            byFocal[entry.focalLength!, default: []].append(entry)
        }
        for focal in byFocal.keys.sorted() {
            let all = byFocal[focal]!
            let farthest = all.map { $0.number("FocusDistance") ?? 1000 }.max() ?? 1000
            let chosen = all.filter { ($0.number("FocusDistance") ?? 1000) == farthest }
            let distortions = chosen.compactMap { distortion($0, lens: lens) }
            if !distortions.isEmpty {
                lens.distortion.append(.init(focal: focal, coefficients: average(distortions)))
            }
            let tcas = chosen.compactMap { tca($0, lens: lens) }
            if !tcas.isEmpty {
                lens.tca.append(.init(focal: focal, red: average(tcas.map(\.red)), blue: average(tcas.map(\.blue))))
            }
        }
        // Vignetting is calibrated per focal length and aperture. Each shot of an LCP calibration has its
        // own focus distance (0.73, 0.74, 2.3 m…), which LensFun's lookup by distance can't group, so
        // each focal length and aperture keeps its farthest-focused calibration.
        var vignettes: [String: (distance: Double, vignetting: LensFunDatabase.Vignetting)] = [:]
        for entry in entries {
            guard var vignetting = vignetting(entry, lens: lens) else { continue }
            let key = "\(vignetting.focal)/\(vignetting.aperture)"
            if let kept = vignettes[key], kept.distance >= vignetting.distance { continue }
            let distance = vignetting.distance
            vignetting.distance = 1000
            vignettes[key] = (distance, vignetting)
        }
        lens.vignetting = vignettes.values.map(\.vignetting).sorted { ($0.focal, $0.aperture) < ($1.focal, $1.aperture) }
        return lens.hasCorrections ? lens : nil
    }

    /// The lens's maker and names: `LensPrettyName` ("Sony FE 24-105mm F4 G OSS") split into maker and
    /// model, then the EXIF lens name (`Lens`) for matching photos.
    static func names(_ properties: [String: String]) -> (maker: String, model: String, models: [String]) {
        let pretty = properties["LensPrettyName"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let exif = properties["Lens"]?.trimmingCharacters(in: .whitespaces) ?? ""
        var maker = "", model = ""
        if let space = pretty.firstIndex(of: " ") {
            maker = String(pretty[..<space])
            model = String(pretty[pretty.index(after: space)...]).trimmingCharacters(in: .whitespaces)
        } else {
            model = pretty.isEmpty ? exif : pretty
        }
        if maker.isEmpty {
            // "NIKON CORPORATION" → "Nikon".
            maker = LensFunDatabase.normalizedMaker(properties["Make"] ?? "").split(separator: " ").first.map { $0.capitalized } ?? ""
        }
        if maker.isEmpty { maker = "Adobe" }
        var models: [String] = []
        for name in [model, exif, pretty] where !name.isEmpty && !models.contains(name) { models.append(name) }
        return (maker, model, models)
    }

    /// Long side over short side of the calibration images (3:2 when not given).
    static func aspectRatio(_ entry: Entry) -> Double {
        guard let width = entry.number("ImageWidth"), let height = entry.number("ImageLength"),
              width > 0, height > 0 else { return 1.5 }
        return max(width, height) / min(width, height)
    }

    /// The model's focal length in units of the image's long side; profiles that leave it out use
    /// the nominal focal length on a frame `36 / SensorFormatFactor` mm wide.
    static func focalLengthX(_ model: [String: String]?, entry: Entry, lens: LensFunDatabase.Lens) -> Double {
        if let value = model?["FocalLengthX"].flatMap(Double.init), value > 0 { return value }
        return (entry.focalLength ?? 50) * lens.cropFactor / 36
    }

    static func distortion(_ entry: Entry, lens: LensFunDatabase.Lens) -> [Double]? {
        guard let model = entry.models["PerspectiveModel"] else { return nil }
        let k = (1...3).map { model["RadialDistortParam\($0)"].flatMap(Double.init) ?? 0 }
        guard k.contains(where: { $0 != 0 }) else { return nil }
        // LCP radius per LensFun radius (half the short side).
        let s = 1 / (2 * lens.aspectRatio * focalLengthX(model, entry: entry, lens: lens))
        let f: (Double) -> Double = { r in
            let r2 = r * s * r * s
            return 1 + r2 * (k[0] + r2 * (k[1] + r2 * k[2]))
        }
        // LensFun's (a, b, c, d, e) are the r³, r², r, 1 and r⁴ terms; k3's r⁶ is fitted onto them
        // out to the frame's corner (exact when k3 is 0).
        return leastSquares(f, powers: [3, 2, 1, 0, 4], upTo: (1 + lens.aspectRatio * lens.aspectRatio).squareRoot())
    }

    static func tca(_ entry: Entry, lens: LensFunDatabase.Lens) -> (red: [Double], blue: [Double])? {
        guard let red = entry.models["ChromaticRedGreenModel"], let blue = entry.models["ChromaticBlueGreenModel"] else { return nil }
        let green = entry.models["ChromaticGreenModel"] ?? entry.models["PerspectiveModel"]
        let s = 1 / (2 * lens.aspectRatio * focalLengthX(green, entry: entry, lens: lens))
        let corner = (1 + lens.aspectRatio * lens.aspectRatio).squareRoot()
        func fit(_ model: [String: String]) -> [Double] {
            let scale = model["ScaleFactor"].flatMap(Double.init) ?? 1
            let p = (1...3).map { model["RadialDistortParam\($0)"].flatMap(Double.init) ?? 0 }
            // LensFun's poly3 (b, c, v): the r², r and 1 terms.
            return leastSquares({ r in
                let r2 = r * s * r * s
                return scale * (1 + r2 * (p[0] + r2 * (p[1] + r2 * p[2])))
            }, powers: [2, 1, 0], upTo: corner)
        }
        return (fit(red), fit(blue))
    }

    static func vignetting(_ entry: Entry, lens: LensFunDatabase.Lens) -> LensFunDatabase.Vignetting? {
        guard let model = entry.models["VignetteModel"], let focal = entry.focalLength else { return nil }
        let alpha = (1...3).map { model["VignetteModelParam\($0)"].flatMap(Double.init) ?? 0 }
        guard alpha.contains(where: { $0 != 0 }) else { return nil }
        let flx = model["FocalLengthX"].flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
            ?? focalLengthX(entry.models["PerspectiveModel"], entry: entry, lens: lens)
        // LCP radius per LensFun radius (half the diagonal); the falloff has the same form as LensFun's pa.
        let s = (1 + lens.aspectRatio * lens.aspectRatio).squareRoot() / (2 * lens.aspectRatio * flx)
        // ApertureValue is APEX: Av = 2·log2(N).
        let aperture = entry.number("ApertureValue").map { pow(2, $0 / 2) } ?? 8
        return .init(
            focal: focal, aperture: aperture, distance: entry.number("FocusDistance") ?? 1000,
            k: [alpha[0] * pow(s, 2), alpha[1] * pow(s, 4), alpha[2] * pow(s, 6)]
        )
    }

    private static func average(_ lists: [[Double]]) -> [Double] {
        guard let first = lists.first else { return [] }
        return first.indices.map { i in lists.map { $0[i] }.reduce(0, +) / Double(lists.count) }
    }

    /// Least-squares coefficients for `powers` of r fitting `f` on 0…`upTo`.
    static func leastSquares(_ f: (Double) -> Double, powers: [Int], upTo end: Double) -> [Double] {
        let n = powers.count, samples = 96
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for i in 0...samples {
            let r = end * Double(i) / Double(samples)
            let basis = powers.map { pow(r, Double($0)) }
            let y = f(r)
            for row in 0..<n {
                for column in 0..<n { a[row][column] += basis[row] * basis[column] }
                a[row][n] += basis[row] * y
            }
        }
        // Gaussian elimination with partial pivoting.
        for column in 0..<n {
            let pivot = (column..<n).max { abs(a[$0][column]) < abs(a[$1][column]) }!
            a.swapAt(column, pivot)
            guard a[column][column] != 0 else { continue }
            for row in 0..<n where row != column {
                let factor = a[row][column] / a[column][column]
                for k in column...n { a[row][k] -= factor * a[column][k] }
            }
        }
        return (0..<n).map { a[$0][$0] == 0 ? 0 : a[$0][n] / a[$0][$0] }
    }

    // MARK: - XMP

    /// One calibration: its properties, and those of each model inside it (`PerspectiveModel`,
    /// `ChromaticGreenModel`, …) by name.
    struct Entry {
        var properties: [String: String] = [:]
        var models: [String: [String: String]] = [:]

        func number(_ key: String) -> Double? { properties[key].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } }

        /// The calibration's focal length in mm. Manual-focus lenses report none to the camera, so their
        /// calibrations may leave out `FocalLength`: it's then the shortest in `LensInfo` ("500/10 500/10
        /// 18/10 18/10"), else the model's `FocalLengthX` on a `36 / SensorFormatFactor` mm frame.
        var focalLength: Double? {
            if let value = number("FocalLength"), value > 0 { return value }
            if let first = properties["LensInfo"]?.split(separator: " ").first {
                let parts = first.split(separator: "/").compactMap { Double($0) }
                let value = parts.count == 2 && parts[1] != 0 ? parts[0] / parts[1] : parts.first ?? 0
                if value > 0 { return value }
            }
            let model = models["PerspectiveModel"] ?? models["VignetteModel"]
            guard let x = model?["FocalLengthX"].flatMap(Double.init), x > 0 else { return nil }
            let crop = number("SensorFormatFactor").flatMap { $0 > 0 ? $0 : nil } ?? 1
            return (x * 36 / crop).rounded()
        }
    }

    private static let modelNames: Set<String> = [
        "PerspectiveModel", "FisheyeModel", "ChromaticGreenModel", "ChromaticRedGreenModel",
        "ChromaticBlueGreenModel", "VignetteModel",
    ]

    private final class Parser: NSObject, XMLParserDelegate {
        var entries: [Entry] = []

        private var inProfiles = false
        private var entry: Entry?
        /// Open models, innermost last.
        private var models: [String] = []
        private var depth = 0
        private var entryDepth = 0
        private var text = ""
        private var isLeaf = false

        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        private func set(_ key: String, _ value: String) {
            guard entry != nil else { return }
            if let model = models.last {
                entry?.models[model, default: [:]][key] = value
            } else {
                entry?.properties[key] = value
            }
        }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            depth += 1
            text = ""
            isLeaf = true
            let name = Self.local(element)
            if name == "CameraProfiles" { inProfiles = true }
            if inProfiles, entry == nil, name == "li" {
                entry = Entry()
                entryDepth = depth
            }
            if entry != nil, AdobeLensProfile.modelNames.contains(name) { models.append(name) }
            for (key, value) in attributes where !key.hasPrefix("rdf:") && !key.hasPrefix("xmlns") {
                set(Self.local(key), value)
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            defer {
                depth -= 1
                isLeaf = false
                text = ""
            }
            let name = Self.local(element)
            if entry != nil, AdobeLensProfile.modelNames.contains(name), models.last == name {
                models.removeLast()
                return
            }
            if let entry, depth == entryDepth {
                entries.append(entry)
                self.entry = nil
                models = []
                return
            }
            if name == "CameraProfiles" { inProfiles = false }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isLeaf, !value.isEmpty { set(name, value) }
        }
    }
}
