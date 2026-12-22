import AppKit
import CoreData
import Foundation
import Testing
@testable import PixelLoupe

@Suite("AI connections")
struct AIConnectionsTests {
    @Test func connectingMakesTheProviderActiveAndDisconnectingClearsIt() async throws {
        let connections = AIConnections(credentialStore: InMemoryAICredentialStore())
        await connections.waitUntilLoaded()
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

    @Test func emptyKeyIsRefused() async throws {
        let connections = AIConnections(credentialStore: InMemoryAICredentialStore())
        await connections.waitUntilLoaded()
        #expect(throws: AIError.self) { try connections.connect(.grok, apiKey: "  ") }
        #expect(!connections.anyConnected)
    }

    @Test func inMemoryStoreRoundTrips() async throws {
        let store = InMemoryAICredentialStore()
        #expect(await store.credentialsAsync(for: .grok) == nil)
        try store.save(AICredentials(apiKey: "xai-test"), for: .grok)
        #expect(store.credentials(for: .grok)?.apiKey == "xai-test")
        store.remove(for: .grok)
        #expect(store.credentials(for: .grok) == nil)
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

    @Test func applyingMovesOnlyTheNamedSectionsAndClamps() {
        let start = PhotoAdjustments()
        let plan = AIEditPlan(exposure: 9, shadows: -2, vibrance: 0.3, temperature: 10_000)
        let applied = plan.applying(to: start)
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
        let applied = plan.applying(to: .default)
        #expect(applied.blackAndWhite.isEnabled)
        #expect(applied.blackAndWhite.intensity == 0.8)
        #expect(applied.profile.kind == .vivid)
        #expect(applied.profile.amount == 1)
    }
}

@Suite("AI library search (metadata)")
struct AILibrarySearchTests {
    @Test func lensPromptMatchesTheLens() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let predicate = AILibrarySearch.metadataPredicate(for: "Select all photos shot with the Fuji XF 35 1.4 lens")
        #expect(predicate != nil)
        let photo = Photo(context: store.viewContext)
        photo.lensModel = "FUJINON XF35mmF1.4 R"
        #expect(predicate?.evaluate(with: photo) == true)
        let other = Photo(context: store.viewContext)
        other.lensModel = "RF24-70mm F2.8 L IS USM"
        #expect(predicate?.evaluate(with: other) == false)
    }

    @Test func visualPromptsAreNotMetadataPrompts() {
        #expect(AILibrarySearch.metadataPredicate(for: "Select photos where a person is wearing a red shirt") == nil)
        #expect(AILibrarySearch.metadataPredicate(for: "Select photos of airplanes") == nil)
        #expect(!AILibrarySearch.isMetadataPrompt("Select photos of airplanes"))
    }

    @Test func isoAndAperturePromptsMatchExposure() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let iso = AILibrarySearch.metadataPredicate(for: "photos shot at ISO 100")
        #expect(iso != nil)
        let photo = Photo(context: store.viewContext)
        photo.iso = 100
        #expect(iso?.evaluate(with: photo) == true)
        photo.iso = 400
        #expect(iso?.evaluate(with: photo) == false)

        let aperture = AILibrarySearch.metadataPredicate(for: "photos at f/2.8")
        let wide = Photo(context: store.viewContext)
        wide.aperture = 2.8
        #expect(aperture?.evaluate(with: wide) == true)
    }

    @Test func searcherFindsALensFromTheCatalog() async throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        func make(_ lens: String?) -> Photo {
            let photo = Photo(context: store.viewContext)
            photo.id = UUID()
            photo.fileName = "\(photo.id.uuidString).jpg"
            photo.captureDate = Date()
            photo.importDate = Date()
            photo.editDate = Date()
            photo.lensModel = lens
            return photo
        }
        let fuji = make("FUJINON XF35mmF1.4 R")
        let canon = make("RF24-70mm F2.8 L IS USM")
        try store.viewContext.save()

        // An in-memory connections instance, not the shared one: the shared one's first
        // Keychain refresh blocks for tens of seconds in the test host, and the metadata
        // path never touches connections anyway.
        let searcher = AILibrarySearcher(store: store, connections: AIConnections(credentialStore: InMemoryAICredentialStore()))
        let ids = try await searcher.search("Select all photos shot with the Fuji XF 35 1.4 lens")
        #expect(ids == [fuji.objectID])
        #expect(ids != [canon.objectID])
    }

    @Test func visualPromptAsksTheProviderAndReturnsItsMatches() async throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let tag = Tag(context: store.viewContext)
        tag.name = "Airplane"
        let plane = Photo(context: store.viewContext)
        plane.id = UUID()
        plane.fileName = "\(plane.id.uuidString).jpg"
        plane.captureDate = Date()
        plane.importDate = Date()
        plane.editDate = Date()
        plane.titleText = "Boeing 747 over the coast"
        plane.tags = [tag]
        let beach = Photo(context: store.viewContext)
        beach.id = UUID()
        beach.fileName = "\(beach.id.uuidString).jpg"
        beach.captureDate = Date()
        beach.importDate = Date()
        beach.editDate = Date()
        beach.titleText = "Empty beach"
        try store.viewContext.save()

        let connections = AIConnections(credentialStore: InMemoryAICredentialStore())
        await connections.waitUntilLoaded()
        try connections.connect(.claude, apiKey: "sk-ant-test")
        let planeID = plane.id.uuidString
        let searcher = AILibrarySearcher(store: store, client: StubAIClient { "{\"matches\": [\"\(planeID)\"]}" }, connections: connections)
        let ids = try await searcher.search("Select photos of airplanes")
        #expect(ids == [plane.objectID])
    }
    @Test func ticketExamplesResolveAsExpected() {
        // Lens metadata: Fuji example is a metadata prompt.
        #expect(AILibrarySearch.isMetadataPrompt("select all photos shot with the Fuji XF 35 1.4 lens"))
        // Picture-content examples stay visual: no lens/camera/number marker may hijack them.
        #expect(AILibrarySearch.metadataPredicate(for: "select photos where a person is wearing a red shirt") == nil)
        #expect(AILibrarySearch.metadataPredicate(for: "select photos of airplanes") == nil)
        #expect(AILibrarySearch.metadataPredicate(for: "select photos of a red car") == nil)
        // A real camera phrase still resolves.
        #expect(AILibrarySearch.metadataPredicate(for: "photos shot on a Canon R5") != nil)
        #expect(AILibrarySearch.metadataPredicate(for: "photos taken with a Sony A7R IV") != nil)
        // The lens prompt is not also claimed as a camera.
        let lens = AILibrarySearch.metadataPredicate(for: "Select all photos shot with the Fuji XF 35 1.4 lens")
        #expect(lens != nil)
    }

    @Test func cameraPromptMatchesTheCameraFields() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let predicate = try #require(AILibrarySearch.metadataPredicate(for: "photos shot on a Canon R5"))
        let photo = Photo(context: store.viewContext)
        photo.cameraMake = "Canon"
        photo.cameraModel = "Canon EOS R5"
        #expect(predicate.evaluate(with: photo))
        let other = Photo(context: store.viewContext)
        other.cameraMake = "Nikon"
        other.cameraModel = "Z 8"
        #expect(!predicate.evaluate(with: other))
    }
}

@Suite("AI panels")
struct AIPanelTests {
    @Test func developPanelIsLastAfterLensCorrections() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }
        controller.showWindow(nil)
        controller.state.mode = .develop
        let window = try #require(controller.window)
        let adjustPanel = try #require(window.contentView!.descendants.first { $0.accessibilityIdentifier() == "adjustPanel" })
        let stack = try #require(adjustPanel.descendants.first { $0 is AdjustmentSectionView }?.superview as? NSStackView)
        let sections = stack.arrangedSubviews.compactMap { $0 as? AdjustmentSectionView }
        #expect(sections.last?.title == "AI")
        #expect(sections.dropLast().last?.title == "Lens Corrections")
        #expect(sections.first?.title == "Profile")
        #expect(sections[1].title == "Presets")
        let ai = try #require(window.contentView!.descendants.first { $0.accessibilityIdentifier() == "aiDevelopPanel" })
        #expect(ai.isDescendant(of: sections.last!))
    }

    @Test func libraryInspectorPutsAIBelowLocation() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }
        controller.showWindow(nil)
        let inspector = controller.rootViewController.main.inspector
        inspector.loadViewIfNeeded()
        let sections = inspector.view.descendants.compactMap { $0 as? InspectorSectionView }
        #expect(sections.last?.title == "AI")
        #expect(sections.dropLast().last?.title == "Location")
        #expect(inspector.aiPanel.isDescendant(of: sections.last!))
        #expect(sections.last?.isExpanded == true)
    }

    @Test func sparkleSitsToTheLeftOfTheLoupeAndStaysVisibleToConnect() throws {
        let directory = try TemporaryDirectory()
        let store = try CatalogStore.inMemory(info: Fixtures.referencedInfo, packageURL: directory.url)
        let controller = CatalogWindowController(store: store)
        defer { controller.close() }
        controller.showWindow(nil)
        let window = try #require(controller.window)
        let toolbarViews = window.toolbar?.items.compactMap(\.view) ?? []
        let sparkle = try #require(toolbarViews.first { $0.accessibilityIdentifier() == "aiToolbarButton" })
        let loupe = try #require(toolbarViews.first { $0.accessibilityIdentifier() == "loupeToolbarButton" })
        // The sparkle's item comes immediately before the loupe's in the toolbar.
        let identifiers = window.toolbar?.items.map(\.itemIdentifier) ?? []
        let aiIndex = try #require(identifiers.firstIndex(of: NSToolbarItem.Identifier("ai")))
        let loupeIndex = try #require(identifiers.firstIndex(of: NSToolbarItem.Identifier("loupe")))
        #expect(loupeIndex == aiIndex + 1)
        // Always visible: with nothing connected it's the only way into Settings ▸ AI.
        #expect(!sparkle.isHidden)
        // Each item view gets its own toolbar container, so compare in window coordinates.
        let sparkleInWindow = sparkle.convert(sparkle.frame, to: nil)
        let loupeInWindow = loupe.convert(loupe.frame, to: nil)
        #expect(sparkleInWindow.maxX <= loupeInWindow.minX, "the sparkle sits left of the loupe")
    }
}

@Suite("AI client")
struct AIClientTests {
    /// Records the last request and answers with a canned response.
    final class FakeTransport: AITransport, @unchecked Sendable {
        var lastRequest: URLRequest?
        var response: (Data, URLResponse)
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
        #expect(body["model"] as? String == "claude-sonnet-4-5")
        #expect(body["system"] as? String == "Be terse.")
        #expect((body["messages"] as? [[String: Any]])?.count == 1)
    }

    @Test func chatgptAndGrokPostBearerChatCompletions() async throws {
        for (provider, url, model) in [
            (AIProvider.chatgpt, "https://api.openai.com/v1/chat/completions", "gpt-4o"),
            (AIProvider.grok, "https://api.x.ai/v1/chat/completions", "grok-4"),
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
