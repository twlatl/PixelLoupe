import Foundation
import Testing
@testable import PixelLoupe

@Suite("Zip archives")
struct ZipArchiveTests {
    /// A folder of files: text, an empty file, a nested folder, and a few megabytes that don't compress.
    private func makeFolder(in directory: TemporaryDirectory) throws -> URL {
        let folder = try directory.subdirectory("Family.pixelloupe")
        try Data("Hello, zip".utf8).write(to: folder.appending(path: "Info.plist"))
        try Data().write(to: folder.appending(path: "Empty"))
        let nested = try directory.subdirectory("Family.pixelloupe/Nested/Deeper")
        try Data(repeating: 42, count: 200_000).write(to: nested.appending(path: "Repeats.bin"))
        var generator = SystemRandomNumberGenerator()
        let random = Data((0..<3_000_000).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        try random.write(to: folder.appending(path: "Café ☕︎.db"))
        return folder
    }

    private func contents(of folder: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            let relative = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(folder.standardizedFileURL.path(percentEncoded: false).count))
            result[relative.precomposedStringWithCanonicalMapping] = try Data(contentsOf: url)
        }
        return result
    }

    private func ditto(_ arguments: [String]) throws {
        let process = try Process.run(URL(filePath: "/usr/bin/ditto"), arguments: arguments)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("A folder zipped and unzipped comes back the same, with the folder at the top")
    func roundTrip() throws {
        let directory = try TemporaryDirectory()
        let folder = try makeFolder(in: directory)
        let zip = directory.url.appending(path: "Family.zip")
        try ZipArchive.create(zip, containing: folder)
        #expect(try ZipArchive.entryNames(in: zip).first == "Family.pixelloupe/")

        let unzipped = try directory.subdirectory("Unzipped")
        try ZipArchive.extract(zip, into: unzipped)
        let restored = unzipped.appending(path: "Family.pixelloupe", directoryHint: .isDirectory)
        #expect(try contents(of: restored) == contents(of: folder))
    }

    @Test("Finder's own unzipping (ditto) reads the archives")
    func dittoReadsThem() throws {
        let directory = try TemporaryDirectory()
        let folder = try makeFolder(in: directory)
        let zip = directory.url.appending(path: "Family.zip")
        try ZipArchive.create(zip, containing: folder)
        let unzipped = try directory.subdirectory("Unzipped")
        try ditto(["-x", "-k", zip.path(percentEncoded: false), unzipped.path(percentEncoded: false)])
        #expect(try contents(of: unzipped.appending(path: "Family.pixelloupe")) == contents(of: folder))
    }

    @Test("Reads archives ditto makes, leaving out its __MACOSX folder")
    func readsDittoArchives() throws {
        let directory = try TemporaryDirectory()
        let folder = try makeFolder(in: directory)
        let zip = directory.url.appending(path: "Ditto.zip")
        try ditto(["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path(percentEncoded: false), zip.path(percentEncoded: false)])
        let unzipped = try directory.subdirectory("Unzipped")
        try ZipArchive.extract(zip, into: unzipped)
        #expect(try contents(of: unzipped.appending(path: "Family.pixelloupe")) == contents(of: folder))
        #expect(!FileManager.default.fileExists(atPath: unzipped.appending(path: "__MACOSX").path(percentEncoded: false)))
    }

    @Test("A damaged archive is an error, not a partial folder of junk")
    func damaged() throws {
        let directory = try TemporaryDirectory()
        let folder = try makeFolder(in: directory)
        let zip = directory.url.appending(path: "Family.zip")
        try ZipArchive.create(zip, containing: folder)
        var data = try Data(contentsOf: zip)
        // Somewhere in the middle of the big file's data.
        data[data.count / 2] ^= 0xFF
        try data.write(to: zip)
        #expect(throws: (any Error).self) { try ZipArchive.extract(zip, into: try directory.subdirectory("Unzipped")) }

        let notZip = directory.url.appending(path: "NotAZip.zip")
        try Data("not a zip".utf8).write(to: notZip)
        #expect(throws: ZipArchive.Failure.notAZip) { try ZipArchive.extract(notZip, into: directory.url) }
    }

    @Test("DOS dates keep the day and the time to two seconds")
    func dosDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 14, minute: 29, second: 51)))
        let (time, day) = ZipArchive.dosDateTime(date)
        #expect(day == UInt16((2026 - 1980) << 9 | 12 << 5 | 4))
        #expect(time == UInt16(14 << 11 | 29 << 5 | 25))
    }
}
