import AppKit
import Foundation
import Testing
@testable import PixelLoupe

@Suite("Keyboard Shortcuts window") @MainActor
struct KeyboardShortcutsWindowTests {
    @Test func helpKeyboardShortcutsOpensItWithCommandSlash() throws {
        let help = try #require(MainMenu.make().items.first { $0.submenu?.title == "Help" }?.submenu)
        let item = try #require(help.items.first { $0.title == "Keyboard Shortcuts" })
        #expect(item.action == #selector(AppDelegate.showKeyboardShortcuts(_:)))
        #expect(item.keyEquivalent == "/")
        #expect(item.keyEquivalentModifierMask == .command)
    }

    @Test func helpSupportPixelLoupeFollowsKeyboardShortcutsAndOpensTheSupportPage() throws {
        let help = try #require(MainMenu.make().items.first { $0.submenu?.title == "Help" }?.submenu)
        #expect(help.items.map(\.title) == ["Keyboard Shortcuts", "Support PixelLoupe"])
        let item = try #require(help.items.last)
        #expect(item.action == #selector(AppDelegate.openSupportPage(_:)))
        #expect(item.keyEquivalent.isEmpty)
        #expect(AppDelegate.supportURL.absoluteString == "https://pixegen.net/pixelloupe/support")
    }

    @Test func commandSlashIsNotUsedByAnyOtherMenuItem() {
        func items(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items + menu.items.compactMap(\.submenu).flatMap(items)
        }
        let slashes = items(MainMenu.make()).filter { $0.keyEquivalent == "/" && $0.keyEquivalentModifierMask == .command }
        #expect(slashes.map(\.title) == ["Keyboard Shortcuts"])
    }

    @Test func isAResizableWindowThatClosesOnEscape() throws {
        let controller = KeyboardShortcutsWindowController(savesFrame: false)
        let window = try #require(controller.window)
        #expect(window.title == "Keyboard Shortcuts")
        #expect(window.identifier?.rawValue == "keyboardShortcutsWindow")
        #expect(window.styleMask.isSuperset(of: [.titled, .closable, .resizable]))
        #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!window.isReleasedWhenClosed)
        #expect(window.frameAutosaveName.isEmpty)

        controller.showWindow(nil)
        #expect(window.isVisible)
        window.cancelOperation(nil)
        #expect(!window.isVisible)
    }

    // MARK: - The list

    @Test func everySectionHasShortcutsAndNoRowRepeats() {
        let sections = ShortcutGuide.sections
        #expect(Set(sections.map(\.title)).count == sections.count)
        for section in sections {
            #expect(!section.entries.isEmpty, "\(section.title)")
            #expect(Set(section.entries.map(\.id)).count == section.entries.count, "\(section.title)")
            for entry in section.entries {
                #expect(!entry.keys.isEmpty && !entry.action.isEmpty, "\(section.title): \(entry)")
            }
        }
    }

    /// The README's shortcut table and the window list the same keys: each row of the table (its first
    /// column, without the backticks) is a row in the window.
    @Test func listsEveryShortcutInTheReadme() throws {
        let readmeKeys = try Self.readmeShortcutKeys()
        #expect(readmeKeys.count > 50)
        let guideKeys = Set(ShortcutGuide.sections.flatMap(\.entries).map(\.keys))
        for keys in readmeKeys {
            #expect(guideKeys.contains(keys), "README shortcut \(keys) is missing from Help ▸ Keyboard Shortcuts")
        }
    }

    @Test func searchingMatchesActionsKeysAndSectionTitles() {
        // By action, ignoring case: only the matching rows, in sections that have one.
        let flags = ShortcutGuide.sections(matching: "FLAGGED")
        #expect(flags.map(\.title) == ["Rating, Flags and Labels"])
        #expect(flags.first?.entries.map(\.keys) == ["P / U / X"])

        // By keys.
        let merge = ShortcutGuide.sections(matching: "⌃⇧")
        #expect(merge.map(\.title) == ["Photo Merge"])
        #expect(merge.first?.entries.count == 3)

        // A section's title keeps all of its rows.
        let secondary = ShortcutGuide.sections(matching: "secondary display")
        let all = ShortcutGuide.sections.first { $0.title == "Secondary Display" }
        #expect(secondary.first { $0.title == "Secondary Display" }?.entries == all?.entries)

        // Blank shows everything; nothing matching shows nothing.
        #expect(ShortcutGuide.sections(matching: "  ") == ShortcutGuide.sections)
        #expect(ShortcutGuide.sections(matching: "no such shortcut").isEmpty)
    }

    // MARK: - README

    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// The first column of each row of the README's Keyboard shortcuts table, without backticks.
    private static func readmeShortcutKeys() throws -> [String] {
        let readme = try String(contentsOf: repository.appending(path: "README.md"), encoding: .utf8)
        let lines = readme.components(separatedBy: "\n")
        let start = try #require(lines.firstIndex(of: "## Keyboard shortcuts"))
        let rows = lines[(start + 1)...]
            .drop { !$0.hasPrefix("|") }
            .prefix { $0.hasPrefix("|") }
            .dropFirst(2) // The header and its divider.
        return rows.map { row in
            let cell = row.dropFirst(2).components(separatedBy: " | ")[0]
            return cell.replacingOccurrences(of: "`` ` ``", with: "`\u{0}")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "\u{0}", with: "`")
        }
    }
}
