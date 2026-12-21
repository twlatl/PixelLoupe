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

    @Test func inMemoryStoreRoundTrips() throws {
        let store = InMemoryAICredentialStore()
        #expect(store.credentials(for: .grok) == nil)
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

        let searcher = AILibrarySearcher(store: store)
        let ids = try await searcher.search("Select all photos shot with the Fuji XF 35 1.4 lens")
        #expect(ids == [fuji.objectID])
        #expect(ids != [canon.objectID])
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

    @Test func sparkleSitsToTheLeftOfTheLoupeAndHidesWithoutAProvider() throws {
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
        // Visibility follows the real Keychain-backed store: hidden exactly when no provider
        // is connected on this machine, shown when one is.
        #expect(sparkle.isHidden == !AIConnections.shared.anyConnected)
        // Each item view gets its own toolbar container, so compare in window coordinates.
        let sparkleInWindow = sparkle.convert(sparkle.frame, to: nil)
        let loupeInWindow = loupe.convert(loupe.frame, to: nil)
        #expect(sparkleInWindow.maxX <= loupeInWindow.minX, "the sparkle sits left of the loupe")
    }
}
