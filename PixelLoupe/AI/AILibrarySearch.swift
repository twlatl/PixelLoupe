import CoreData
import Foundation

/// What a Library AI prompt resolves to: a set of photos to select.
///
/// The prompt is answered in two stages. Prompts about the metadata a photo carries (its lens,
/// camera, exposure, rating, date) are matched locally, deterministically, by `metadataPredicate`.
/// Anything else — what's in the picture — goes to the provider with the photos' thumbnails,
/// which answers with the IDs that match.
nonisolated struct AILibrarySearch: Sendable {
    /// The user-facing examples, shown under the Library AI panel's field.
    static let examples = [
        String(localized: "Select all photos shot with the Fuji XF 35 1.4 lens"),
        String(localized: "Select photos where a person is wearing a red shirt"),
        String(localized: "Select photos of airplanes"),
    ]

    /// Whether `prompt` can be answered from the catalog's metadata alone.
    static func isMetadataPrompt(_ prompt: String) -> Bool { metadataPredicate(for: prompt) != nil }

    /// A Core Data predicate for a metadata prompt, or `nil` when the prompt needs the picture
    /// itself. Lens, camera, ISO, aperture, focal length, rating, color label, flag and date
    /// ranges are understood; a brand or model name quoted in the prompt is matched against the
    /// photo's lens and camera fields.
    static func metadataPredicate(for prompt: String) -> NSPredicate? {
        let text = prompt.lowercased()
        var predicates: [NSPredicate] = []
        var matchedSomething = false

        // Lens: "the Fuji XF 35 1.4 lens", "shot with a 35mm", "RF24-70". Every meaningful
        // word has to appear, so "XF 35 1.4" matches "FUJINON XF35mmF1.4 R" even though the
        // spellings differ.
        if let lens = lensDescription(in: prompt) {
            matchedSomething = true
            for token in lensTokens(in: lens) {
                let forms = lensTokenForms(token)
                if forms.count == 1 {
                    predicates.append(NSPredicate(format: "lensModel CONTAINS[cd] %@", forms[0]))
                } else {
                    predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates:
                        forms.map { NSPredicate(format: "lensModel CONTAINS[cd] %@", $0) }))
                }
            }
        }
        // Camera make or model: every word has to appear in the make or the model, so
        // "Canon R5" matches "Canon" + "Canon EOS R5" even though the two words are never
        // adjacent in the model string (matching the joined phrase as one substring missed it).
        if let camera = cameraDescription(in: prompt) {
            matchedSomething = true
            for word in camera.split(separator: " ") {
                predicates.append(NSPredicate(format: "cameraMake CONTAINS[cd] %@ OR cameraModel CONTAINS[cd] %@", String(word), String(word)))
            }
        }
        // ISO, aperture and focal length.
        if let iso = number(after: ["iso", "iso "], in: text) {
            matchedSomething = true
            predicates.append(NSPredicate(format: "iso == %ld", Int(iso)))
        }
        if let aperture = number(after: ["f/", "ƒ/", "aperture f"], in: text) {
            matchedSomething = true
            predicates.append(NSPredicate(format: "aperture == %lf", aperture))
        }
        if let focal = number(after: ["focal length", "mm"], in: text) {
            matchedSomething = true
            predicates.append(NSPredicate(format: "focalLength == %lf", focal))
        }
        // Rating, flag and color label.
        if let rating = number(after: ["rated", "rating of", "rating "], in: text) {
            matchedSomething = true
            predicates.append(NSPredicate(format: "rating == %ld", Int(rating)))
        }
        if text.contains("flagged") || text.contains("picked") {
            matchedSomething = true
            predicates.append(NSPredicate(format: "flag != 0"))
        }
        if text.contains("rejected") {
            matchedSomething = true
            predicates.append(NSPredicate(format: "flag == %ld", Int16(PhotoFlag.rejected.rawValue)))
        }
        // A color label only when the prompt is about labelling, so "a person wearing a red
        // shirt" stays a picture question.
        if ["label", "labelled", "labeled", "colour", "color"].contains(where: text.contains) {
            for label in ColorLabel.allCases where label != .none {
                if text.contains(label.title.lowercased()) || text.contains(label.storedName.lowercased()) {
                    matchedSomething = true
                    predicates.append(NSPredicate(format: "colorLabel == %ld", Int16(label.rawValue)))
                }
            }
        }
        // Date ranges, by year.
        if let year = number(after: ["in ", "from ", "during "], in: text, wholeNumbersOnly: true), year >= 1900, year <= 2100 {
            matchedSomething = true
            let start = Calendar.current.date(from: DateComponents(year: Int(year)))!
            let end = Calendar.current.date(byAdding: .year, value: 1, to: start)!
            predicates.append(NSPredicate(format: "captureDate >= %@ AND captureDate < %@", start as NSDate, end as NSDate))
        }
        guard matchedSomething, !predicates.isEmpty else { return nil }
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    /// The lens a prompt names, as written: a quoted string, or the words between "with" and
    /// "lens" / "shot". Returns `nil` when the prompt only says "lens" in passing.
    static func lensDescription(in prompt: String) -> String? {
        if let quoted = prompt.components(separatedBy: "\"").dropFirst().first, !quoted.isEmpty {
            return quoted
        }
        let lower = prompt.lowercased()
        guard lower.contains("lens") else { return nil }
        // "shot with the Fuji XF 35 1.4 lens": take what sits between "with" and "lens".
        if let withRange = lower.range(of: "with"), let lensRange = lower.range(of: "lens", range: withRange.upperBound..<lower.endIndex) {
            var description = prompt[withRange.upperBound..<lensRange.lowerBound].trimmingCharacters(in: .whitespaces)
            for article in ["the ", "a ", "an "] where description.lowercased().hasPrefix(article) {
                description = String(description.dropFirst(article.count))
            }
            if !description.isEmpty { return description }
        }
        return nil
    }

    /// The lens's distinguishing words: "the Fuji XF 35 1.4 lens" becomes ["fuji", "xf", "35",
    /// "1.4"]. A number glued to a unit ("35mm", "f1.4") is split, so the bare number is still a
    /// token. Brand words alone ("fuji") stay: they're what separates one maker's 35 from another.
    static func lensTokens(in lens: String) -> [String] {
        let stopWords: Set<String> = ["the", "a", "an", "lens", "shot", "with", "focal", "mm"]
        let cleaned = lens.lowercased()
            .replacingOccurrences(of: #"\d+(?:\.\d+)?\s*(?:mm|f|ƒ)"#, with: "$0 ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ")
        return cleaned.split(separator: " ")
            .map(String.init)
            .filter { !stopWords.contains($0) && $0.count > 1 }
    }

    /// The spellings a lens token can take: "fuji" is written "Fujifilm" on cameras and
    /// "FUJINON" on lenses, so all three count.
    static func lensTokenForms(_ token: String) -> [String] {
        switch token {
        case "fuji": ["fuji", "fujifilm", "fujinon"]
        case "canon": ["canon"]
        case "nikon": ["nikon"]
        case "sony": ["sony"]
        case "pentax": ["pentax"]
        case "olympus": ["olympus"]
        case "leica": ["leica"]
        default: [token]
        }
    }

    /// A camera make or model a prompt names, e.g. "Canon R5", "shot on a Fujifilm X100V".
    static func cameraDescription(in prompt: String) -> String? {
        let lower = prompt.lowercased()
        for marker in ["shot on ", "taken with ", "taken on ", "on a ", "with a "] {
            guard let range = lower.range(of: marker) else { continue }
            let rest = prompt[range.upperBound...]
            // Take the words up to "lens", "photo", "shot" or a comma.
            let words = rest.split(whereSeparator: { $0.isWhitespace || $0 == "," }).prefix(3)
            let candidate = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard candidate.count >= 3, !["the", "a", "an"].contains(candidate.lowercased()) else { continue }
            // A candidate that leads with a known camera make is a camera; anything else after
            // "with a"/"on a" ("a red shirt", "a 35mm lens") is picture content, not a camera.
            let first = candidate.lowercased().split(separator: " ").first.map(String.init) ?? ""
            if ["shot on", "taken with", "taken on"].contains(marker) || knownCameraMakes.contains(first) {
                return candidate
            }
        }
        return nil
    }

    /// Camera makes a prompt can name by their first word.
    private static let knownCameraMakes: Set<String> = [
        "canon", "nikon", "sony", "fujifilm", "fuji", "olympus", "om", "pentax", "leica",
        "panasonic", "kodak", "hasselblad", "mamiya", "rollei", "gopro", "apple", "samsung",
    ]

    /// The first number after one of `markers`, if the text has one there.
    static func number(after markers: [String], in text: String, wholeNumbersOnly: Bool = false) -> Double? {
        for marker in markers {
            var searchFrom = text.startIndex
            while let range = text.range(of: marker, range: searchFrom..<text.endIndex) {
                var rest = text[range.upperBound...].drop(while: { $0.isWhitespace || $0 == "ƒ" || $0 == "f" })
                var digits = ""
                while let first = rest.first, first.isNumber || first == "." {
                    digits.append(first)
                    rest = rest.dropFirst()
                }
                if let value = Double(digits), (!wholeNumbersOnly || value.truncatingRemainder(dividingBy: 1) == 0) {
                    return value
                }
                searchFrom = range.upperBound
            }
        }
        return nil
    }

    /// The answer a provider gives for a visual prompt: the UUIDs of the matching photos.
    nonisolated struct VisualMatch: Decodable, Equatable, Sendable {
        var matches: [String]

        static func parse(_ text: String) -> VisualMatch? {
            var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") {
                trimmed = trimmed.components(separatedBy: .newlines).dropFirst().joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasSuffix("```") { trimmed = String(trimmed.dropLast(3)) }
            }
            guard let data = trimmed.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(VisualMatch.self, from: data)
        }
    }

    /// The system instruction for a visual prompt.
    static let visualSystemPrompt = """
        You are selecting photos from a library. The user describes what they want. The message \
        lists photos by ID, one per line, with the words shown in the photo's title, caption or \
        keywords (nothing else). Answer with JSON only: {"matches": ["<id>", ...]} listing the \
        IDs that fit the description. Use only IDs from the list. If nothing fits, answer \
        {"matches": []}.
        """
}

/// Resolves a Library prompt to the photos to select, in `state`'s scope.
@MainActor
final class AILibrarySearcher {
    private let store: CatalogStore
    private let client: any AIChatting
    private let connections: AIConnections

    init(store: CatalogStore, client: any AIChatting = AIClient.live(), connections: AIConnections = .shared) {
        self.store = store
        self.client = client
        self.connections = connections
    }

    /// The photo IDs matching `prompt`, or throws. Metadata prompts are answered from the
    /// catalog; visual ones ask the active provider, with the photos' titles, captions and
    /// keywords as the only description (the app never sends photo pixels to a provider).
    func search(_ prompt: String) async throws -> [NSManagedObjectID] {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let predicate = AILibrarySearch.metadataPredicate(for: trimmed) {
            return try metadataMatches(predicate)
        }
        guard let provider = connections.activeProvider else {
            throw AIError.notConnected(.claude)
        }
        return try await visualMatches(trimmed, provider: provider)
    }

    private func metadataMatches(_ predicate: NSPredicate) throws -> [NSManagedObjectID] {
        let request = Photo.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, NSPredicate(format: "isHiddenInStack == NO")])
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Photo.captureDate, ascending: true)]
        return try store.viewContext.fetch(request).map(\.objectID)
    }

    private func visualMatches(_ prompt: String, provider: AIProvider) async throws -> [NSManagedObjectID] {
        let request = Photo.fetchRequest()
        request.predicate = NSPredicate(format: "isHiddenInStack == NO")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Photo.captureDate, ascending: true)]
        // Fetch whole photos (at most 500) and prefetch their tags in one extra query, so
        // the listing can carry each photo's keywords. `propertiesToFetch` can't be used
        // here: `tagNames` is a computed property, and a to-many relationship (`tags`) is
        // not a valid property to fetch — both raise NSInvalidArgumentException.
        request.relationshipKeyPathsForPrefetching = ["tags"]
        request.fetchLimit = 500
        let photos = try store.viewContext.fetch(request)
        guard !photos.isEmpty else { return [] }
        let listing = photos.map { photo in
            let words = [photo.titleText, photo.captionText, photo.tags.map(\.name).sorted().joined(separator: ", ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            return "\(photo.id.uuidString): \(words.isEmpty ? "(no description)" : words)"
        }.joined(separator: "\n")
        let answer = try await client.chat([
            AIChatMessage(.system, AILibrarySearch.visualSystemPrompt),
            AIChatMessage(.user, "\(prompt)\n\nPhotos:\n\(listing)"),
        ], provider: provider)
        guard let match = AILibrarySearch.VisualMatch.parse(answer) else { throw AIError.unexpectedResponse(provider) }
        let byUUID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id.uuidString, $0.objectID) })
        return match.matches.compactMap { byUUID[$0] }
    }
}
