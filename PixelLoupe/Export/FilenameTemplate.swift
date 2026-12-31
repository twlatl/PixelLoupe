import Foundation

/// A file name put together in the Filename Template Editor: typed text mixed with parts filled in for each photo.
nonisolated struct FilenameTemplate: Codable, Equatable, Sendable {
    enum Part: Codable, Equatable, Sendable {
        case text(String)
        /// The original's name, without its extension.
        case filename
        /// Start Number and up, with at least this many digits.
        case sequence(digits: Int)
        /// The capture date and time, written as `ExportNaming.dateText` does.
        case date(format: String)
        /// The Custom Text typed in File Naming.
        case customText

        /// What the part's token says.
        var title: String {
            switch self {
            case .text(let text): text
            case .filename: String(localized: "Filename")
            case .sequence(let digits): String(localized: "Sequence # (\(String(format: "%0*d", digits, 1)))")
            case .date(let format): String(localized: "Date (\(format))")
            case .customText: String(localized: "Custom Text")
            }
        }

        /// The room the part takes where it's edited: a token is one character.
        var length: Int {
            if case .text(let text) = self { text.utf16.count } else { 1 }
        }
    }

    static let sequenceDigits = 1...5

    /// The saved template's name; nil for one that was only made for an export.
    var name: String?
    private(set) var parts: [Part]

    init(name: String? = nil, parts: [Part]) {
        self.name = name
        self.parts = Self.joined(parts)
    }

    /// The built-in template `settings` use, as a start for a new one.
    init(startingFrom settings: ExportSettings) {
        let parts: [Part] = switch settings.namingTemplate {
        case .filename: [.filename]
        case .filenameSequence: [.filename, .text("-"), .sequence(digits: 1)]
        case .filenameEdit: [.filename, .text("-Edit")]
        case .customName, .customNameOfTotal: [.customText]
        case .customNameSequence: [.customText, .text("-"), .sequence(digits: 1)]
        case .dateFilename: [.date(format: settings.dateFormat), .filename]
        }
        self.init(parts: settings.renames ? parts : [.filename])
    }

    var usesCustomText: Bool { parts.contains(.customText) }
    var usesStartNumber: Bool { parts.contains { if case .sequence = $0 { true } else { false } } }
    var isEmpty: Bool { parts.allSatisfy { if case .text(let text) = $0 { text.trimmingCharacters(in: .whitespaces).isEmpty } else { false } } }

    /// The template with `part` in place of `range`, which counts as `Part.length` does.
    func replacing(_ range: NSRange, with part: Part) -> FilenameTemplate {
        var before: [Part] = [], after: [Part] = []
        var start = 0
        for piece in parts {
            let end = start + piece.length
            if case .text(let text) = piece {
                let text = text as NSString
                before.append(.text(text.substring(to: min(max(range.location - start, 0), text.length))))
                after.append(.text(text.substring(from: min(max(range.upperBound - start, 0), text.length))))
            } else if end <= range.location {
                before.append(piece)
            } else if start >= range.upperBound {
                after.append(piece)
            }
            start = end
        }
        return FilenameTemplate(name: name, parts: before + [part] + after)
    }

    /// Neighboring texts as one, without empty ones, so templates that read the same are equal.
    private static func joined(_ parts: [Part]) -> [Part] {
        parts.reduce(into: []) { result, part in
            guard case .text(let text) = part else {
                result.append(part)
                return
            }
            if case .text(let last) = result.last {
                result[result.count - 1] = .text(last + text)
            } else if !text.isEmpty {
                result.append(part)
            }
        }
    }
}

/// The saved filename templates, shared by every catalog: one JSON file each in
/// ~/Library/Application Support/PixelLoupe/Filename Templates.
final class FilenameTemplates {
    static let shared = FilenameTemplates(directory: URL.applicationSupportDirectory.appending(path: "PixelLoupe/Filename Templates", directoryHint: .isDirectory))

    static let didChangeNotification = Notification.Name("FilenameTemplatesDidChange")
    static let fileExtension = "rlfilename"

    let directory: URL
    /// The templates, by name.
    private(set) var all: [FilenameTemplate]

    init(directory: URL) {
        self.directory = directory
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        all = Self.sorted(files
            .filter { $0.pathExtension == Self.fileExtension }
            .compactMap { try? decoder.decode(FilenameTemplate.self, from: Data(contentsOf: $0)) }
            .filter { $0.name != nil })
    }

    func template(named name: String) -> FilenameTemplate? {
        all.first { $0.name == name }
    }

    /// Saves (or replaces) a template under its name.
    func save(_ template: FilenameTemplate) throws {
        guard let name = template.name else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = fileURL(for: name)
        try encoder.encode(template).write(to: url, options: .atomic)
        // Names that only differ in case, or in characters a file name can't have, share a file.
        all = Self.sorted(all.filter { !isSameFile(fileURL(for: $0.name ?? ""), url) } + [template])
        changed()
    }

    func delete(named name: String) {
        try? FileManager.default.removeItem(at: fileURL(for: name))
        all.removeAll { $0.name == name }
        changed()
    }

    func rename(_ name: String, to newName: String) throws {
        guard var template = template(named: name), name != newName else { return }
        template.name = newName
        try save(template)
        if !isSameFile(fileURL(for: name), fileURL(for: newName)) { delete(named: name) }
    }

    private func fileURL(for name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return directory.appending(path: "\(safe).\(Self.fileExtension)")
    }

    private func isSameFile(_ a: URL, _ b: URL) -> Bool {
        a.lastPathComponent.caseInsensitiveCompare(b.lastPathComponent) == .orderedSame
    }

    private static func sorted(_ templates: [FilenameTemplate]) -> [FilenameTemplate] {
        templates.sorted { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
