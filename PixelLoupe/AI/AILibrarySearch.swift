import CoreData
import Foundation

/// What a Library AI prompt asks for, as the provider reads it: metadata the catalog can match
/// itself, and a description of the picture that only looking at it can answer (RAW-340).
nonisolated struct AILibraryQuery: Decodable, Equatable, Sendable {
    var lens: String?
    var camera: String?
    var isoMin: Double?
    var isoMax: Double?
    var apertureMin: Double?
    var apertureMax: Double?
    var focalLengthMin: Double?
    var focalLengthMax: Double?
    var ratingMin: Int?
    var ratingMax: Int?
    /// "picked", "rejected" or "unflagged".
    var flag: String?
    /// "red", "yellow", "green", "blue", "purple" or "none".
    var colorLabel: String?
    /// First and last capture days, "yyyy-MM-dd".
    var dateFrom: String?
    var dateTo: String?
    /// What must be seen in the picture, or `nil` when the metadata says it all.
    var visual: String?

    static let systemPrompt = """
        You turn a request to select photos in a photo library into a filter. Answer with JSON only, \
        holding just the fields the request needs: lens (the lens's name as the user wrote it), camera \
        (make and/or model), isoMin, isoMax, apertureMin, apertureMax (f-numbers), focalLengthMin, \
        focalLengthMax (mm), ratingMin, ratingMax (0 to 5 stars), flag ("picked", "rejected" or \
        "unflagged"), colorLabel ("red", "yellow", "green", "blue", "purple" or "none"), dateFrom, \
        dateTo (capture dates as yyyy-MM-dd, both inclusive), visual (a short description of what must \
        be seen in the picture, only for what the other fields can't express). An exact value sets both \
        the minimum and the maximum.
        """

    /// The metadata part as Core Data predicates, all of which a photo must satisfy.
    var predicates: [NSPredicate] {
        var result: [NSPredicate] = []
        // Every word of a lens or camera has to appear, so "XF 35 1.4" matches "XF35mmF1.4 R".
        for token in Self.tokens(lens) {
            // Makers often leave their name off the lens ("XF35mmF1.4 R"), so a brand also
            // matches the camera's make.
            let fields = Self.brands.contains(token) ? ["lensModel", "cameraMake"] : ["lensModel"]
            result.append(Self.any(of: Self.lensTokenForms(token), in: fields))
        }
        for token in Self.tokens(camera) {
            result.append(Self.any(of: Self.lensTokenForms(token), in: ["cameraMake", "cameraModel"]))
        }
        // A little slack on the measured values: f/1.4 is stored as 1.4 or 1.414.
        func range(_ key: String, _ low: Double?, _ high: Double?, slack: Double = 0) {
            if let low { result.append(NSPredicate(format: "%K >= %lf", key, low - slack)) }
            if let high { result.append(NSPredicate(format: "%K <= %lf", key, high + slack)) }
        }
        range("iso", isoMin, isoMax)
        range("aperture", apertureMin, apertureMax, slack: 0.05)
        range("focalLength", focalLengthMin, focalLengthMax, slack: 0.5)
        range("rating", ratingMin.map(Double.init), ratingMax.map(Double.init))
        // A photo with no aperture or ISO recorded stores 0, which is not "f/2 or wider".
        if apertureMin == nil, apertureMax != nil { result.append(NSPredicate(format: "aperture > 0")) }
        if isoMin == nil, isoMax != nil { result.append(NSPredicate(format: "iso > 0")) }
        switch flag {
        case "picked": result.append(NSPredicate(format: "flag == %d", Int(PhotoFlag.picked.rawValue)))
        case "rejected": result.append(NSPredicate(format: "flag == %d", Int(PhotoFlag.rejected.rawValue)))
        case "unflagged": result.append(NSPredicate(format: "flag == %d", Int(PhotoFlag.unflagged.rawValue)))
        default: break
        }
        if let name = colorLabel?.capitalized, let label = ColorLabel.allCases.first(where: { $0.storedName == name }) {
            result.append(NSPredicate(format: "colorLabel == %d", Int(label.rawValue)))
        }
        if let start = Self.day(dateFrom) {
            result.append(NSPredicate(format: "captureDate >= %@", start as NSDate))
        }
        if let last = Self.day(dateTo), let end = Calendar.current.date(byAdding: .day, value: 1, to: last) {
            result.append(NSPredicate(format: "captureDate < %@", end as NSDate))
        }
        return result
    }

    private static func any(of forms: [String], in fields: [String]) -> NSPredicate {
        NSCompoundPredicate(orPredicateWithSubpredicates: fields.flatMap { field in
            forms.map { NSPredicate(format: "%K CONTAINS[cd] %@", field, $0) }
        })
    }

    private static func tokens(_ text: String?) -> [String] { text.map(lensTokens(in:)) ?? [] }

    private static func day(_ text: String?) -> Date? {
        let parts = text?.split(separator: "-").compactMap { Int($0) } ?? []
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static let brands: Set<String> = [
        "fuji", "fujifilm", "canon", "nikon", "sony", "pentax", "olympus", "leica", "panasonic", "apple", "hasselblad",
    ]

    /// The lens's distinguishing words: "the Fuji XF 35 1.4 lens" becomes ["fuji", "xf", "35",
    /// "1.4"]. A number glued to a unit ("35mm", "f1.4") is split, so the bare number is still a
    /// token. Brand words alone ("fuji") stay: they're what separates one maker's 35 from another.
    static func lensTokens(in lens: String) -> [String] {
        let stopWords: Set<String> = ["the", "lens", "shot", "with", "focal", "mm"]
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
        case "fuji", "fujifilm": ["fuji", "fujifilm", "fujinon"]
        default: [token]
        }
    }

}

/// Resolves a Library prompt to the photos to select, among the ones the grid is showing.
///
/// The provider reads the prompt into an ``AILibraryQuery``. The catalog answers its metadata part;
/// for a description of the picture, the provider is then shown small copies of the photos that are
/// left, a batch at a time.
@MainActor
struct AILibrarySearcher {
    /// The most photos one prompt shows a provider, which is what it's billed for.
    static let visualLimit = 1_000
    nonisolated static let batchSize = 20
    private static let batchesAtOnce = 4
    /// Long edge of the copies the provider sees.
    private nonisolated static let imageSize = 512

    nonisolated static let visualSystemPrompt = """
        You are picking photos from a photo library. You get a description and a numbered set of \
        photos. Answer with JSON only: {"matches": [2, 5]} listing the numbers of the photos that fit \
        the description, judging by what is in each picture and its caption if it has one. If none \
        fit, answer {"matches": []}.
        """

    let store: CatalogStore
    var client: any AIChatting = AIClient()

    struct Result: Equatable {
        var matches: [NSManagedObjectID]
        /// How many photos were left out because of `visualLimit`.
        var skipped = 0
    }

    private struct Candidate: Sendable {
        var id: NSManagedObjectID
        var thumbnail: URL
        var words: String
    }

    /// The photos of `scope` that match `prompt`, in `scope`'s order. `progress` reports how far
    /// looking at the pictures has got.
    func search(
        _ prompt: String, in scope: [NSManagedObjectID], provider: AIProvider,
        progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws -> Result {
        guard !scope.isEmpty else { return Result(matches: []) }
        let today = Date().formatted(.iso8601.year().month().day())
        let answer = try await client.chat([
            AIChatMessage(.system, AILibraryQuery.systemPrompt),
            AIChatMessage(.user, "Today is \(today).\nRequest: \(prompt)"),
        ], provider: provider)
        guard let query = AIAnswer.decode(AILibraryQuery.self, from: answer) else { throw AIError.unexpectedResponse(provider) }
        let visual = query.visual?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let predicates = query.predicates
        guard !predicates.isEmpty || !visual.isEmpty else { return Result(matches: []) }

        var ids = scope
        if !predicates.isEmpty {
            let request = NSFetchRequest<NSManagedObjectID>(entityName: "Photo")
            request.resultType = .managedObjectIDResultType
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates + [NSPredicate(format: "SELF IN %@", scope)])
            let found = Set(try store.viewContext.fetch(request))
            ids = scope.filter(found.contains)
        }
        guard !visual.isEmpty, !ids.isEmpty else { return Result(matches: ids) }

        let looked = Array(ids.prefix(Self.visualLimit))
        let candidates = try candidates(looked)
        let batches = stride(from: 0, to: candidates.count, by: Self.batchSize).map {
            Array(candidates[$0..<min($0 + Self.batchSize, candidates.count)])
        }
        progress(0, candidates.count)
        var matches: Set<NSManagedObjectID> = []
        var done = 0
        try await withThrowingTaskGroup(of: (found: [NSManagedObjectID], count: Int).self) { group in
            var waiting = batches.makeIterator()
            let client = client
            func startNext() {
                guard let batch = waiting.next() else { return }
                group.addTask { try await Self.look(at: batch, for: visual, client: client, provider: provider) }
            }
            for _ in 0..<Self.batchesAtOnce { startNext() }
            while let batch = try await group.next() {
                matches.formUnion(batch.found)
                done += batch.count
                progress(done, candidates.count)
                startNext()
            }
        }
        return Result(matches: looked.filter(matches.contains), skipped: ids.count - looked.count)
    }

    private func candidates(_ ids: [NSManagedObjectID]) throws -> [Candidate] {
        let request = Photo.fetchRequest()
        request.predicate = NSPredicate(format: "SELF IN %@", ids)
        request.relationshipKeyPathsForPrefetching = ["tags"]
        let photos = Dictionary(try store.viewContext.fetch(request).map { ($0.objectID, $0) }) { first, _ in first }
        // The fetch comes back in no particular order; batches follow the grid's.
        return ids.compactMap { photos[$0] }.map { photo in
            let words = [photo.titleText, photo.captionText, photo.tags.map(\.name).sorted().joined(separator: ", ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            return Candidate(id: photo.objectID, thumbnail: store.thumbnails.url(for: photo.id), words: words)
        }
    }

    /// Shows the provider one batch.
    @concurrent
    nonisolated private static func look(
        at batch: [Candidate], for description: String, client: any AIChatting, provider: AIProvider
    ) async throws -> (found: [NSManagedObjectID], count: Int) {
        var parts: [AIChatMessage.Part] = [.text("Description: \(description)")]
        var shown: [Int: NSManagedObjectID] = [:]
        for candidate in batch {
            guard let jpeg = AIThumbnail.jpeg(of: candidate.thumbnail, maxPixelSize: imageSize) else { continue }
            let number = shown.count + 1
            shown[number] = candidate.id
            parts.append(.text(candidate.words.isEmpty ? "Photo \(number):" : "Photo \(number) (\(candidate.words)):"))
            parts.append(.jpeg(jpeg))
        }
        guard !shown.isEmpty else { return ([], batch.count) }
        let answer = try await client.chat(
            [AIChatMessage(.system, visualSystemPrompt), AIChatMessage(.user, parts)], provider: provider
        )
        guard let match = AIAnswer.decode(VisualMatch.self, from: answer) else { throw AIError.unexpectedResponse(provider) }
        return (match.matches.compactMap { shown[$0] }, batch.count)
    }

    private nonisolated struct VisualMatch: Decodable {
        var matches: [Int]
    }
}
