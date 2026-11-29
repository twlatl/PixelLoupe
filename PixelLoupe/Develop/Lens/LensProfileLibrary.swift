import Foundation

/// Adobe lens profiles (`.lcp`) the user imported from the Lens Corrections panel (RAW-319), kept as
/// copies in `~/Library/Application Support/Pixegen/PixelLoupe/Lens Profiles` and offered alongside
/// the bundled LensFun database.
nonisolated enum LensProfileLibrary {
    static let fileExtension = "lcp"

    static var directory: URL { AppSupport.directory.appending(path: "Lens Profiles", directoryHint: .isDirectory) }

    /// Unit tests run inside the app: they must not read the user's profiles.
    private static var isTesting: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    /// The lenses in the library's profiles, by file name.
    static func lenses(in directory: URL? = nil) -> [LensFunDatabase.Lens] {
        guard directory != nil || !isTesting else { return [] }
        return profileFiles(in: directory ?? Self.directory)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .flatMap { url in (try? Data(contentsOf: url)).map(AdobeLensProfile.lenses(from:)) ?? [] }
    }

    struct ImportResult: Equatable, Sendable {
        /// The profiles copied into the library (file names).
        var imported: [String] = []
        /// Fisheye profiles, which PixelLoupe can't apply (file names).
        var fisheye: [String] = []
        /// Files that aren't lens profiles PixelLoupe can read (file names).
        var rejected: [String] = []
        var lensCount = 0
    }

    /// Copies the profiles in `urls` (files, or folders searched for `.lcp` files) into the library,
    /// replacing ones with the same name. Call `LensFunDatabase.reloadImported()` afterwards.
    static func importProfiles(from urls: [URL], into directory: URL? = nil) throws -> ImportResult {
        let directory = directory ?? Self.directory
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var result = ImportResult()
        for url in urls.flatMap({ profileFiles(in: $0, includingFile: true) }) {
            let name = url.lastPathComponent
            guard let data = try? Data(contentsOf: url) else {
                result.rejected.append(name)
                continue
            }
            let contents = AdobeLensProfile.read(data)
            let lenses = contents.lenses
            guard !lenses.isEmpty else {
                if contents.isFisheye { result.fisheye.append(name) } else { result.rejected.append(name) }
                continue
            }
            let destination = directory.appending(path: name)
            // Importing a profile from the library itself leaves it as it is.
            if destination.standardizedFileURL != url.standardizedFileURL {
                try data.write(to: destination, options: .atomic)
            }
            result.imported.append(name)
            result.lensCount += lenses.count
        }
        return result
    }

    /// The `.lcp` files in a folder and its subfolders (or the file itself).
    private static func profileFiles(in url: URL, includingFile: Bool = false) -> [URL] {
        let isProfile: (URL) -> Bool = { $0.pathExtension.lowercased() == fileExtension }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { return includingFile && isProfile(url) ? [url] : [] }
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return (enumerator?.allObjects as? [URL] ?? []).filter(isProfile)
    }
}
