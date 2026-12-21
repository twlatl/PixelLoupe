import AppKit
import Testing
@testable import PixelLoupe

@Suite("Filename templates")
@MainActor
struct FilenameTemplateTests {
    private func makeItem(_ name: String = "_MG_1737.CR2") throws -> ExportItem {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 18, minute: 30, second: 5)))
        return ExportItem(
            source: URL(filePath: "/Photos/\(name)"), adjustments: PhotoAdjustments(), metadata: PhotoMetadata(),
            keywords: [], rating: 0, captureDate: date
        )
    }

    private func makeSettings(_ parts: [FilenameTemplate.Part]) -> ExportSettings {
        var settings = ExportSettings()
        settings.renames = true
        settings.customText = "Trip"
        settings.startNumber = 7
        settings.filenameTemplate = FilenameTemplate(parts: parts)
        return settings
    }

    @Test func namesArePutTogetherFromTheParts() throws {
        let item = try makeItem()
        func name(_ parts: [FilenameTemplate.Part], index: Int = 0) -> String {
            ExportNaming.fileName(for: item, index: index, total: 3, settings: makeSettings(parts))
        }
        #expect(name([.date(format: "YYYYMMDD_hhmmss"), .filename]) == "20261219_183005_MG_1737.jpg")
        #expect(name([.customText, .text(" - "), .sequence(digits: 4), .text(" "), .date(format: "YYYY")], index: 2) == "Trip - 0009 2026.jpg")
        #expect(name([.sequence(digits: 1)], index: 5) == "12.jpg")
        #expect(name([.text("a/b:c")]) == "a-b-c.jpg")
        #expect(name([.text("YYYY")]) == "YYYY.jpg", "typed text stays as typed")
        #expect(name([.text("  ")]) == "_MG_1737.jpg", "an empty template keeps the file's name")

        var off = makeSettings([.customText])
        off.renames = false
        #expect(ExportNaming.fileName(for: item, index: 0, total: 1, settings: off) == "_MG_1737.jpg")
    }

    @Test func startingFromABuiltInTemplateNamesTheSame() throws {
        let item = try makeItem()
        for template in ExportSettings.NamingTemplate.allCases where template != .customNameOfTotal {
            var settings = makeSettings([])
            settings.filenameTemplate = nil
            settings.namingTemplate = template
            let builtIn = ExportNaming.fileName(for: item, index: 1, total: 3, settings: settings)
            settings.filenameTemplate = FilenameTemplate(startingFrom: settings)
            #expect(ExportNaming.fileName(for: item, index: 1, total: 3, settings: settings) == builtIn, "\(template)")
        }
    }

    @Test func insertingReplacesTheSelection() {
        let template = FilenameTemplate(parts: [.text("ab"), .filename, .text("cd")])
        func insert(_ location: Int, _ length: Int = 0) -> [FilenameTemplate.Part] {
            template.replacing(NSRange(location: location, length: length), with: .customText).parts
        }
        #expect(insert(0) == [.customText, .text("ab"), .filename, .text("cd")])
        #expect(insert(1) == [.text("a"), .customText, .text("b"), .filename, .text("cd")])
        #expect(insert(2) == [.text("ab"), .customText, .filename, .text("cd")])
        #expect(insert(3) == [.text("ab"), .filename, .customText, .text("cd")])
        #expect(insert(5) == [.text("ab"), .filename, .text("cd"), .customText])
        #expect(insert(1, 3) == [.text("a"), .customText, .text("d")])
        #expect(insert(0, 5) == [.customText])
    }

    @Test func settingsKeepTheTemplate() throws {
        let settings = makeSettings([.date(format: "YYMMDD"), .text("-"), .sequence(digits: 3), .filename, .customText])
        #expect(try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(settings)) == settings)
        let unknown = Data(#"{"renames": true, "quality": 42, "filenameTemplate": {"parts": [{"iso": {}}]}}"#.utf8)
        let decoded = try JSONDecoder().decode(ExportSettings.self, from: unknown)
        #expect(decoded.filenameTemplate == nil && decoded.quality == 42, "a part from a later version")
    }

    @Test func templatesAreSavedRenamedAndDeleted() throws {
        let directory = try TemporaryDirectory()
        let templates = FilenameTemplates(directory: directory.url)
        try templates.save(FilenameTemplate(name: "Trip", parts: [.customText]))
        try templates.save(FilenameTemplate(name: "By date", parts: [.date(format: "YYYY")]))
        #expect(templates.all.map(\.name) == ["By date", "Trip"])
        try templates.save(FilenameTemplate(name: "Trip", parts: [.filename]))
        #expect(templates.template(named: "Trip")?.parts == [.filename] && templates.all.count == 2)
        try templates.rename("Trip", to: "trip")
        #expect(templates.all.map(\.name) == ["By date", "trip"])
        #expect(FilenameTemplates(directory: directory.url).all == templates.all, "they're read back")
        try templates.rename("trip", to: "Journey")
        templates.delete(named: "By date")
        #expect(FilenameTemplates(directory: directory.url).all.map(\.name) == ["Journey"])
    }

    @Test func theFormListsSavedTemplatesAndKeepsItsCopy() throws {
        let templates = FilenameTemplates(directory: try TemporaryDirectory().url)
        let watermarks = WatermarkPresets(directory: try TemporaryDirectory().url)
        let saved = FilenameTemplate(name: "Numbered", parts: [.filename, .sequence(digits: 2)])
        try templates.save(saved)
        let form = ExportSettingsForm(settings: ExportSettings(), watermarks: watermarks, filenameTemplates: templates)
        _ = form.section(.fileNaming, stateKey: "test")
        #expect(form.templatePopUp.titleOfSelectedItem == "Filename")
        #expect(form.templatePopUp.itemTitles.suffix(2) == ["", "Edit…"] && form.templatePopUp.itemTitles.contains("Numbered"))

        form.renameCheckbox.performClick(nil)
        form.templatePopUp.selectItem(withTitle: "Numbered")
        form.templatePopUp.sendAction(form.templatePopUp.action, to: form.templatePopUp.target)
        #expect(form.settings.filenameTemplate == saved)
        #expect(form.startNumberField.isEnabled && !form.customTextField.isEnabled && !form.dateFormatBox.isEnabled)

        // Other controls leave it alone, and so does deleting the saved template.
        form.extensionsPopUp.selectItem(at: 1)
        form.extensionsPopUp.sendAction(form.extensionsPopUp.action, to: form.extensionsPopUp.target)
        templates.delete(named: "Numbered")
        #expect(form.settings.filenameTemplate == saved && form.settings.extensionCase == .uppercase)
        #expect(form.templatePopUp.titleOfSelectedItem == "Numbered")

        form.templatePopUp.selectItem(withTitle: "Date - Filename")
        form.templatePopUp.sendAction(form.templatePopUp.action, to: form.templatePopUp.target)
        #expect(form.settings.filenameTemplate == nil && form.settings.namingTemplate == .dateFilename)
        #expect(!form.templatePopUp.itemTitles.contains("Numbered"))
    }

    @Test func theEditorMixesTypedTextAndParts() throws {
        let templates = FilenameTemplates(directory: try TemporaryDirectory().url)
        let editor = FilenameTemplateEditorController(settings: makeSettings([.filename]), example: (try makeItem(), 3), templates: templates)
        let window = try #require(editor.window)
        window.orderFront(nil)
        defer { window.close() }
        let field = editor.tokenField
        #expect(field.parts == [.filename] && editor.exampleLabel.stringValue == "_MG_1737.jpg")

        window.makeFirstResponder(field)
        let typing = try #require(field.currentEditor() as? NSTextView)
        typing.setSelectedRange(NSRange(location: 0, length: 0))
        typing.insertText("Trip, 1 - ", replacementRange: NSRange(location: 0, length: 0))
        #expect(field.parts == [.text("Trip, 1 - "), .filename], "spaces and commas stay")
        #expect(editor.exampleLabel.stringValue == "Trip, 1 - _MG_1737.jpg", "the example follows")

        (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 4, length: 0))
        editor.insertSequenceButton.performClick(nil)
        #expect(field.parts == [.text("Trip"), .sequence(digits: 1), .text(", 1 - "), .filename])
        #expect(field.currentEditor()?.selectedRange == NSRange(location: 5, length: 0))

        // The date box takes the focus; the part still goes where typing was.
        window.makeFirstResponder(editor.dateFormatBox)
        editor.dateFormatBox.stringValue = "YYYY"
        editor.insertDateButton.performClick(nil)
        #expect(field.parts == [.text("Trip"), .sequence(digits: 1), .date(format: "YYYY"), .text(", 1 - "), .filename])
        #expect(editor.exampleLabel.stringValue == "Trip72026, 1 - _MG_1737.jpg")

        var finished: FilenameTemplate?
        editor.onFinish = { finished = $0 }
        editor.done(nil)
        #expect(finished?.parts == [.text("Trip"), .sequence(digits: 1), .date(format: "YYYY"), .text(", 1 - "), .filename])
        #expect(finished?.name == nil, "used without saving")
    }

    @Test func theEditorSavesAndUpdatesTemplates() throws {
        let templates = FilenameTemplates(directory: try TemporaryDirectory().url)
        let editor = FilenameTemplateEditorController(settings: makeSettings([.filename]), example: nil, templates: templates)
        #expect(editor.presetPopUp.title == "Custom" && editor.doneButton.isEnabled)
        try editor.saveTemplate(named: "Mine")
        #expect(editor.template == templates.template(named: "Mine") && !editor.isEdited)
        #expect(editor.presetPopUp.title == "Mine")
        editor.tokenField.insert(.customText)
        #expect(editor.isEdited && editor.template.name == nil)
        #expect(editor.presetPopUp.title == "Mine (edited)")
        editor.chooseTemplate(named: "Mine")
        #expect(!editor.isEdited && editor.tokenField.parts == [.filename])
        editor.tokenField.parts = []
        editor.tokenField.onEdit?()
        #expect(!editor.doneButton.isEnabled)
    }
}
