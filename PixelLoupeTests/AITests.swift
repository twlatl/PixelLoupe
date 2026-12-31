import AppKit
import CoreData
import Foundation
import Testing
@testable import PixelLoupe

@Suite("AI connections")
struct AIConnectionsTests {
    @Test func connectingMakesTheProviderActiveAndDisconnectingClearsIt() throws {
        let connections = AIConnections(credentialStore: InMemoryAICredentialStore())
        #expect(connections.connected.isEmpty)
        #expect(!connections.anyConnected)
        #expect(connections.activeProvider == nil)

        try connections.connect(.claude, apiKey: "sk-ant-test")
        #expect(connections.isConnected(.claude))
        #expect(connections.activeProvider == .claude)

        try connections.connect(.chatgpt, apiKey: "sk-test")
        #expect(connections.activeProvider == .chatgpt, "the newest connection is active")

        connections.select(.claude)
        #expect(connections.activeProvider == .claude)
        connections.disconnect(.claude)
        #expect(!connections.isConnected(.claude))
        #expect(connections.activeProvider == .chatgpt, "disconnecting the active one falls back to the next")
    }

    @Test func emptyKeyIsRefused() throws {
        let connections = AIConnections(credentialStore: InMemoryAICredentialStore())
        #expect(throws: AIError.self) { try connections.connect(.grok, apiKey: "  ") }
        #expect(!connections.anyConnected)
    }

    @Test func storedKeysAreConnectedAtOnce() throws {
        let store = InMemoryAICredentialStore()
        try store.save(AICredentials(apiKey: "sk-test"), for: .chatgpt)
        #expect(AIConnections(credentialStore: store).connected == [.chatgpt])
    }

    @Test func inMemoryStoreRoundTrips() throws {
        let store = InMemoryAICredentialStore()
        #expect(!store.hasCredentials(for: .grok))
        try store.save(AICredentials(apiKey: "xai-test"), for: .grok)
        #expect(store.credentials(for: .grok)?.apiKey == "xai-test")
        store.remove(for: .grok)
        #expect(store.credentials(for: .grok) == nil)
    }
}

@Suite("AI token counts")
struct AIUsageTests {
    @Test func countsAreReadInEachProvidersShapeAndAddedUp() {
        let meter = AIUsageMeter()
        #expect(meter.total.summary == nil)
        meter.add(AIUsage(response: ["usage": ["input_tokens": 100, "output_tokens": 20]]))
        // xAI's total includes thinking that completion_tokens leaves out.
        meter.add(AIUsage(response: ["usage": ["prompt_tokens": 50, "completion_tokens": 5, "total_tokens": 65]]))
        #expect(meter.total == AIUsage(input: 150, output: 35))
    }
}

@Suite("AI models", .serialized)
struct AIModelChoiceTests {
    @Test func thePickedModelIsRememberedAndMakesItsProviderActive() throws {
        let defaults = try #require(UserDefaults(suiteName: "AIModelChoiceTests"))
        defer { defaults.removePersistentDomain(forName: "AIModelChoiceTests") }
        let store = InMemoryAICredentialStore()
        let connections = AIConnections(credentialStore: store, defaults: defaults)
        try connections.connect(.claude, apiKey: "a")
        try connections.connect(.chatgpt, apiKey: "b")
        #expect(connections.model(for: .claude) == AIProvider.claude.defaultModel)

        let haiku = try #require(AIProvider.claude.models.first { $0.id == "claude-haiku-5-5" })
        connections.choose(haiku, for: .claude)
        #expect(connections.activeProvider == .claude)

        let reopened = AIConnections(credentialStore: store, defaults: defaults)
        #expect(reopened.model(for: .claude) == haiku)
        #expect(reopened.activeProvider == .claude)

        let prompt = AIPromptView(placeholder: "")
        prompt.connections = reopened
        #expect(prompt.modelMenu.titleOfSelectedItem == "Claude Haiku 5.5")
    }
}

@Suite("AI edit plan")
struct AIEditPlanTests {
    @Test func parseTakesTheFieldsItPromises() {
        let plan = AIEditPlan.parse(#"{"exposure": 0.5, "shadows": 0.4, "temperature": 6000, "saturation": 0.2}"#)
        #expect(plan?.exposure == 0.5)
        #expect(plan?.shadows == 0.4)
        #expect(plan?.temperature == 6000)
        #expect(plan?.saturation == 0.2)
        #expect(plan?.contrast == nil)
    }

    @Test func parseToleratesAFencedAnswerAndRefusesOtherText() {
        #expect(AIEditPlan.parse("```json\n{\"exposure\": 1}\n```")?.exposure == 1)
        #expect(AIEditPlan.parse("Sorry, I can't do that.") == nil)
    }

    @Test func theCurrentValuesAreDescribedInThePlansFields() throws {
        var settings = PhotoAdjustments()
        settings.light.exposure = 1.5
        let described = AIEditPlan.describe(settings, asShot: (4300, 7))
        let plan = try #require(AIEditPlan.parse(described))
        #expect(plan.exposure == 1.5)
        #expect(plan.temperature == 4300, "the as-shot white balance stands in for an unchanged one")
        #expect(plan.tint == 7)
    }

    @Test func applyingMovesOnlyTheNamedSectionsAndClamps() {
        let start = PhotoAdjustments()
        let plan = AIEditPlan(exposure: 9, shadows: -2, vibrance: 0.3, temperature: 10_000)
        let applied = plan.applying(to: start, frameSize: CGSize(width: 6000, height: 4000))
        #expect(applied.light.exposure == 5, "clamped to the section's range")
        #expect(applied.light.shadows == -1)
        #expect(applied.light.highlights == 0, "unnamed fields keep their values")
        #expect(applied.presence.vibrance == 0.3)
        #expect(applied.presence.texture == 0)
        #expect(applied.whiteBalance.temperature == 10_000)
        #expect(applied.profile.kind == .standard)
    }

    @Test func applyingTurnsOnBlackAndWhiteAndAProfile() {
        var plan = AIEditPlan()
        plan.blackAndWhite = true
        plan.blackAndWhiteIntensity = 0.8
        plan.profile = "vivid"
        let applied = plan.applying(to: .default, frameSize: CGSize(width: 6000, height: 4000))
        #expect(applied.blackAndWhite.isEnabled)
        #expect(applied.blackAndWhite.intensity == 0.8)
        #expect(applied.profile.kind == .vivid)
        #expect(applied.profile.amount == 1)
    }

    @Test func aCropIsMadeInsideTheOneAlreadyShown() throws {
        var start = PhotoAdjustments()
        start.crop.rect = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        // The top left quarter of what's shown (the crop rectangle's origin is bottom-left).
        let plan = try #require(AIEditPlan.parse(#"{"crop": {"left": 0, "top": 0, "right": 0.5, "bottom": 0.5}, "grain": 0.25}"#))
        let applied = plan.applying(to: start, frameSize: CGSize(width: 4000, height: 6000))
        #expect(abs(applied.crop.rect.minX - 0.2) < 1e-9)
        #expect(abs(applied.crop.rect.minY - 0.5) < 1e-9)
        #expect(abs(applied.crop.rect.width - 0.3) < 1e-9)
        #expect(abs(applied.crop.rect.height - 0.3) < 1e-9)
        #expect(applied.crop.aspect == .custom)
        #expect(applied.effects.grain == 0.25)
        #expect(applied.effects.grainSeed != 0)
    }
}

@Suite("AI library search")
struct AILibrarySearchTests {
    private let directory = try! TemporaryDirectory()

    private func makeStore() throws -> CatalogStore {
        try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
    }

    private func photo(in store: CatalogStore, _ change: (Photo) -> Void = { _ in }) -> Photo {
        let photo = Photo(context: store.viewContext)
        photo.id = UUID()
        photo.fileName = "\(photo.id.uuidString).jpg"
        photo.captureDate = Date()
        photo.importDate = Date()
        photo.editDate = Date()
        change(photo)
        return photo
    }

    private func matches(_ query: AILibraryQuery, _ photo: Photo) -> Bool {
        NSCompoundPredicate(andPredicateWithSubpredicates: query.predicates).evaluate(with: photo)
    }

    @Test func aLensMatchesHoweverItsNameIsSpelled() throws {
        let store = try makeStore()
        let query = AILibraryQuery(lens: "Fuji XF 35 1.4")
        // Fujifilm's own EXIF leaves the maker off the lens.
        let fuji = photo(in: store) { $0.cameraMake = "FUJIFILM"; $0.lensModel = "XF35mmF1.4 R" }
        let other = photo(in: store) { $0.cameraMake = "Canon"; $0.lensModel = "RF24-70mm F2.8 L IS USM" }
        #expect(matches(query, fuji))
        #expect(!matches(query, other))
    }

    @Test func exposureRatingAndDateRanges() throws {
        let store = try makeStore()
        let shot = photo(in: store) {
            $0.iso = 100; $0.aperture = 1.4; $0.rating = 4
            $0.captureDate = Calendar.current.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 23))!
        }
        #expect(matches(AILibraryQuery(isoMin: 100, isoMax: 100, apertureMax: 2, ratingMin: 4), shot))
        #expect(!matches(AILibraryQuery(ratingMin: 5), shot))
        #expect(matches(AILibraryQuery(dateFrom: "2025-01-01", dateTo: "2025-12-31"), shot))
        #expect(!matches(AILibraryQuery(dateFrom: "2026-01-01"), shot))
    }

    @Test func aMetadataRequestSelectsFromThePhotosShownWithoutLookingAtThem() async throws {
        let store = try makeStore()
        let shown = photo(in: store) { $0.rating = 5 }
        let low = photo(in: store) { $0.rating = 1 }
        _ = photo(in: store) { $0.rating = 5 }  // Not shown in the grid.
        try store.viewContext.save()
        let client = StubAIClient { messages in
            #expect(!messages.contains { $0.parts.contains { if case .jpeg = $0 { true } else { false } } })
            return #"{"ratingMin": 5}"#
        }
        let result = try await AILibrarySearcher(store: store, client: client)
            .search("five star photos", in: [low.objectID, shown.objectID], provider: .claude)
        #expect(result.matches == [shown.objectID])
    }

    @Test func aPictureRequestShowsTheProviderThePhotosInBatches() async throws {
        let store = try makeStore()
        let photos = (0..<45).map { _ in photo(in: store) }
        try store.viewContext.save()
        for photo in photos { try Fixtures.writeJPEG(to: store.thumbnails.url(for: photo.id)) }
        // Picks the second photo of whatever batch it's shown.
        let client = StubAIClient { messages in
            messages[0].text == AILibrarySearcher.visualSystemPrompt ? #"{"matches": [2, 99]}"# : #"{"visual": "airplanes"}"#
        }
        var progress: [Int] = []
        let result = try await AILibrarySearcher(store: store, client: client)
            .search("photos of airplanes", in: photos.map(\.objectID), provider: .claude) { done, _ in progress.append(done) }
        #expect(result.matches == [photos[1], photos[21], photos[41]].map(\.objectID), "in the grid's order")
        #expect(progress.first == 0)
        #expect(progress.last == 45)
    }

    @Test func thousandsOfPhotosAreAllLookedAtAndTheCollectionNameIsKept() async throws {
        let store = try makeStore()
        let photos = (0..<1_050).map { _ in photo(in: store) }
        try store.viewContext.save()
        for photo in photos { try Fixtures.writeJPEG(to: store.thumbnails.url(for: photo.id)) }
        let client = StubAIClient { messages in
            messages[0].text == AILibrarySearcher.visualSystemPrompt
                ? #"{"matches": [1]}"# : #"{"visual": "guitars", "collection": "2018 Guitars"}"#
        }
        let result = try await AILibrarySearcher(store: store, client: client)
            .search("guitars", in: photos.map(\.objectID), provider: .claude)
        #expect(result.matches.count == 53, "one from each batch of 20, past the first thousand")
        #expect(result.unchecked == 0)
        #expect(result.collectionName == "2018 Guitars")
    }
}

@Suite("AI panels", .serialized)
struct AIPanelTests {
    private func withController(_ body: (CatalogWindowController, CatalogStore) throws -> Void) throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let controller = CatalogWindowController(store: store)
        defer {
            AIProvider.allCases.forEach(AIConnections.shared.disconnect)
            controller.close()
        }
        controller.showWindow(nil)
        try body(controller, store)
    }

    @Test func nothingAIShowsUntilAProviderIsConnected() throws {
        try withController { controller, _ in
            let inspector = controller.rootViewController.main.inspector
            inspector.loadViewIfNeeded()
            let section = try #require(inspector.view.descendants.compactMap { $0 as? InspectorSectionView }.last)
            #expect(section.title == "AI")
            let item = try #require(controller.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "ai" })
            #expect(section.isHidden)
            #expect(item.isHidden)

            try AIConnections.shared.connect(.claude, apiKey: "sk-ant-test")
            #expect(!section.isHidden)
            #expect(!item.isHidden)
        }
    }

    @Test func theSparkleSitsBeforeTheLoupe() throws {
        try withController { controller, _ in
            let identifiers = controller.window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []
            let ai = try #require(identifiers.firstIndex(of: "ai"))
            #expect(identifiers.firstIndex(of: "loupe") == ai + 1)
        }
    }
}

@Suite("AI client")
struct AIClientTests {
    /// Records the last request and answers with a canned response.
    final class FakeTransport: AITransport, @unchecked Sendable {
        nonisolated(unsafe) var lastRequest: URLRequest?
        let response: (Data, URLResponse)
        init(response: (Data, URLResponse)) { self.response = response }
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            lastRequest = request
            return response
        }
    }

    private func http(_ status: Int, _ body: String, url: URL) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    @Test func claudePostsToAnthropicMessagesWithTheKeyHeader() async throws {
        let store = InMemoryAICredentialStore()
        try store.save(AICredentials(apiKey: "sk-ant-test"), for: .claude)
        let transport = FakeTransport(response: http(200, "{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"exposure\\\": 0.5}\"}]}", url: URL(string: "https://api.anthropic.com/v1/messages")!))
        let client = AIClient(transport: transport, credentialStore: store)
        let answer = try await client.chat([
            AIChatMessage(.system, "Be terse."), AIChatMessage(.user, "Brighten it."),
        ], provider: .claude)
        #expect(answer == "{\"exposure\": 0.5}")
        let request = try #require(transport.lastRequest)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(body["model"] as? String == "claude-sonnet-5-6")
        #expect(body["system"] as? String == "Be terse.")
        #expect((body["messages"] as? [[String: Any]])?.count == 1)
    }

    @Test func chatgptAndGrokPostBearerChatCompletions() async throws {
        for (provider, url, model) in [
            (AIProvider.chatgpt, "https://api.openai.com/v1/chat/completions", "gpt-6.2-sol"),
            (AIProvider.grok, "https://api.x.ai/v1/chat/completions", "grok-4.7"),
        ] {
            let store = InMemoryAICredentialStore()
            try store.save(AICredentials(apiKey: "key-\(provider.rawValue)"), for: provider)
            let transport = FakeTransport(response: http(200, #"{"choices":[{"message":{"content":"ok"}}]}"#, url: URL(string: url)!))
            let client = AIClient(transport: transport, credentialStore: store)
            let answer = try await client.chat([AIChatMessage(.user, "Hi")], provider: provider)
            #expect(answer == "ok")
            let request = try #require(transport.lastRequest)
            #expect(request.url?.absoluteString == url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer key-\(provider.rawValue)")
            let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            #expect(body["model"] as? String == model)
        }
    }

    @Test func refusalCarriesTheProvidersMessage() async throws {
        let store = InMemoryAICredentialStore()
        try store.save(AICredentials(apiKey: "bad"), for: .claude)
        let transport = FakeTransport(response: http(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#, url: URL(string: "https://api.anthropic.com/v1/messages")!))
        let client = AIClient(transport: transport, credentialStore: store)
        do {
            _ = try await client.chat([AIChatMessage(.user, "Hi")], provider: .claude)
            Issue.record("expected AIError.refused")
        } catch let error as AIError {
            #expect(error == .refused(.claude, 401, detail: "invalid x-api-key"))
            #expect(error.localizedDescription.contains("invalid x-api-key"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func picturesAreSentInEachProvidersShape() async throws {
        let store = InMemoryAICredentialStore()
        try store.save(AICredentials(apiKey: "k"), for: .claude)
        try store.save(AICredentials(apiKey: "k"), for: .chatgpt)
        let message = AIChatMessage(.user, [.text("Photo 1:"), .jpeg(Data([1, 2, 3]))])
        for (provider, reply, type) in [
            (AIProvider.claude, #"{"content":[{"type":"text","text":"ok"}]}"#, "image"),
            (AIProvider.chatgpt, #"{"choices":[{"message":{"content":"ok"}}]}"#, "image_url"),
        ] {
            let transport = FakeTransport(response: http(200, reply, url: provider.baseURL))
            _ = try await AIClient(transport: transport, credentialStore: store).chat([message], provider: provider)
            let request = try #require(transport.lastRequest)
            let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            let content = try #require((body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
            #expect(content.map { $0["type"] as? String } == ["text", type])
        }
    }

    @Test func aDeclinedAnswerSaysSo() async throws {
        let store = InMemoryAICredentialStore()
        try store.save(AICredentials(apiKey: "k"), for: .claude)
        let transport = FakeTransport(response: http(200, #"{"stop_reason":"refusal","content":[]}"#, url: AIProvider.claude.baseURL))
        await #expect(throws: AIError.declined(.claude)) {
            try await AIClient(transport: transport, credentialStore: store).chat([AIChatMessage(.user, "Hi")], provider: .claude)
        }
    }

    @Test func checkingAKeyAsksForTheModelList() async throws {
        let transport = FakeTransport(response: http(401, #"{"error":"Incorrect API key"}"#, url: AIProvider.grok.baseURL))
        let client = AIClient(transport: transport, credentialStore: InMemoryAICredentialStore())
        await #expect(throws: AIError.refused(.grok, 401, detail: "Incorrect API key")) {
            try await client.verify(apiKey: "bad", provider: .grok)
        }
        #expect(transport.lastRequest?.url?.absoluteString == "https://api.x.ai/v1/models")
    }

    @Test func missingKeyIsNotConnectedBeforeAnyRequest() async {
        let client = AIClient(transport: FakeTransport(response: http(200, "{}", url: URL(string: "https://api.openai.com/v1/chat/completions")!)), credentialStore: InMemoryAICredentialStore())
        do {
            _ = try await client.chat([AIChatMessage(.user, "Hi")], provider: .chatgpt)
            Issue.record("expected AIError.notConnected")
        } catch let error as AIError {
            #expect(error == .notConnected(.chatgpt))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func garbledSuccessIsUnexpectedResponse() async throws {
        let store = InMemoryAICredentialStore()
        try store.save(AICredentials(apiKey: "k"), for: .grok)
        let transport = FakeTransport(response: http(200, #"{"nope": true}"#, url: URL(string: "https://api.x.ai/v1/chat/completions")!))
        let client = AIClient(transport: transport, credentialStore: store)
        do {
            _ = try await client.chat([AIChatMessage(.user, "Hi")], provider: .grok)
            Issue.record("expected AIError.unexpectedResponse")
        } catch let error as AIError {
            #expect(error == .unexpectedResponse(.grok))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }
}

/// Both panels in a real catalog window, with a stub in the provider's place.
@Suite("AI panels end to end", .serialized)
@MainActor
struct AIPanelEndToEndTests {
    @Test(.timeLimit(.minutes(3))) func developAppliesTheEditAndLibrarySelectsTheMatches() async throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url.appending(path: "C.pixelloupe"))
        let photos = try (0..<3).map { index in
            let photo = Photo(context: store.viewContext)
            photo.id = UUID()
            photo.fileName = "IMG\(index).jpg"
            let url = directory.url.appending(path: photo.fileName)
            try Fixtures.writeJPEG(to: url, width: 400, height: 300)
            try FileManager.default.createDirectory(at: store.thumbnails.directory, withIntermediateDirectories: true)
            try Fixtures.writeJPEG(to: store.thumbnails.url(for: photo.id), width: 400, height: 300)
            photo.filePath = url.path(percentEncoded: false)
            photo.fileType = "JPG"
            photo.pixelWidth = 400
            photo.pixelHeight = 300
            photo.rating = Int16(index)
            photo.captureDate = Date(timeIntervalSinceNow: Double(index))
            photo.importDate = Date()
            photo.editDate = Date()
            return photo
        }
        try store.viewContext.save()
        try AIConnections.shared.connect(.claude, apiKey: "sk-ant-test")
        let controller = CatalogWindowController(store: store)
        defer {
            AIConnections.shared.disconnect(.claude)
            controller.close()
        }
        controller.showWindow(nil)

        // Library: the request selects from the photos in the grid.
        let inspector = controller.rootViewController.main.inspector
        let library = inspector.aiPanel
        library.client = StubAIClient { _ in #"{"ratingMin": 2}"# }
        try await until { controller.state.photoOrder.count == 3 }
        controller.showAI(nil)
        library.promptView.field.stringValue = "two stars or more"
        library.promptView.button.performClick(nil)
        await library.task?.value
        #expect(controller.state.selectedPhotoIDs == [photos[2].objectID])
        #expect(library.promptView.status == "Selected 1 photo.")

        // Develop: the answer is applied to the photo shown, and saved.
        controller.state.selectedPhotoIDs = [photos[0].objectID]
        controller.state.mode = .develop
        let develop = controller.rootViewController.main.develop
        try await until { develop.canAutoLight }
        let panel = develop.aiPanelForTesting
        panel.client = StubAIClient { _ in #"{"exposure": 0.7, "vibrance": 0.3}"# }
        controller.showAI(nil)
        panel.promptView.field.stringValue = "brighter and more colorful"
        panel.promptView.button.performClick(nil)
        await panel.task?.value
        #expect(photos[0].adjustments.light.exposure == 0.7)
        #expect(photos[0].adjustments.presence.vibrance == 0.3)
        #expect(panel.promptView.status.hasPrefix("Applied"))

        // Moving to another photo drops a request about the last one.
        panel.client = StubAIClient { _ in #"{"exposure": -2}"# }
        panel.promptView.button.performClick(nil)
        let stale = panel.task
        controller.state.selectedPhotoIDs = [photos[1].objectID]
        await stale?.value
        #expect(photos[0].adjustments.light.exposure == 0.7)
        #expect(photos[1].adjustments.light.exposure == 0)
        #expect(!panel.promptView.isWorking)
    }

    private func until(_ condition: () -> Bool) async throws {
        let start = Date()
        while !condition(), Date().timeIntervalSince(start) < 60 { try await Task.sleep(for: .seconds(0.1)) }
        try #require(condition())
    }
}
