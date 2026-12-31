import AppKit
import SwiftUI

/// One row of Help ▸ Keyboard Shortcuts: the keys (or gesture) and what they do.
struct ShortcutEntry: Identifiable, Hashable {
    let keys: String
    let action: String
    var id: String { keys + "\u{1F}" + action }

    init(_ keys: String, _ action: String) {
        self.keys = keys
        self.action = action
    }

    /// Whether `query` is in the action or the keys, ignoring case and diacritics (empty matches everything).
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return action.range(of: query, options: options) != nil || keys.range(of: query, options: options) != nil
    }
}

/// A titled group of shortcuts in Help ▸ Keyboard Shortcuts.
struct ShortcutSection: Identifiable, Hashable {
    let title: String
    let entries: [ShortcutEntry]
    var id: String { title }
}

/// Every keyboard shortcut in the app, grouped the way the menus and modules are, for Help ▸ Keyboard
/// Shortcuts. The README's shortcut table documents the same keys (a test keeps the two in step).
enum ShortcutGuide {
    static let sections: [ShortcutSection] = [
        ShortcutSection(title: String(localized: "Modules and Windows"), entries: [
            ShortcutEntry("G / D", String(localized: "Library / Develop (also ⌘1 / ⌘2, ⌥⌘1 / ⌥⌘2)")),
            ShortcutEntry("⌘3", String(localized: "Map (also ⌥⌘3)")),
            ShortcutEntry(String(localized: "Tab"), String(localized: "Show or hide both sidebars")),
            ShortcutEntry("F6", String(localized: "Show or hide the filmstrip")),
            ShortcutEntry("⌃⌘F", String(localized: "Enter or exit full screen")),
            ShortcutEntry("⌘,", String(localized: "Settings")),
            ShortcutEntry("⌥⌘,", String(localized: "Catalog Settings")),
            ShortcutEntry("⌘/", String(localized: "Keyboard Shortcuts (this window)")),
            ShortcutEntry("⌘Q", String(localized: "Quit")),
        ]),
        ShortcutSection(title: String(localized: "Viewing Photos"), entries: [
            ShortcutEntry(String(localized: "E, Return or double-click"), String(localized: "Enlarge the photo to fill the grid area (Return or Esc to go back)")),
            ShortcutEntry(String(localized: "Z or Space"), String(localized: "Toggle zoom between fit and the Navigator's zoom")),
            ShortcutEntry("F", String(localized: "View the photo full screen (Esc returns to the grid)")),
            ShortcutEntry("← / →", String(localized: "Previous / next photo")),
            ShortcutEntry("= / -", String(localized: "Larger / smaller thumbnails")),
            ShortcutEntry("⌘J", String(localized: "View Options: what the grid’s cells show")),
            ShortcutEntry("J", String(localized: "In the grid: compact cells / expanded cells / no extras")),
            ShortcutEntry("I", String(localized: "In the loupe: Info 1 / Info 2 / no info overlay")),
            ShortcutEntry(String(localized: "Shift-click"), String(localized: "Select every photo between the last one clicked and this one (⌘⇧-click adds the range)")),
            ShortcutEntry("C", String(localized: "Compare the two selected photos (C or Esc to leave)")),
            ShortcutEntry("N", String(localized: "Survey: every selected photo side by side (N or Esc to leave)")),
            ShortcutEntry("\\", String(localized: "Show or hide the Library Filter bar")),
            ShortcutEntry("⌘F", String(localized: "Search the Library Filter bar's text")),
            ShortcutEntry("⌘K", String(localized: "Add keywords to the selected photos")),
        ]),
        ShortcutSection(title: String(localized: "Rating, Flags and Labels"), entries: [
            ShortcutEntry("0–5", String(localized: "Set rating")),
            ShortcutEntry("[ / ]", String(localized: "Decrease / increase rating")),
            ShortcutEntry("P / U / X", String(localized: "Flagged / Unflagged / Rejected")),
            ShortcutEntry("6 / 7 / 8 / 9", String(localized: "Color label red / yellow / green / blue (again to clear)")),
            ShortcutEntry("B", String(localized: "Add to or remove from the target collection")),
            ShortcutEntry("⇧B", String(localized: "Add to the target collection and go to the next photo")),
        ]),
        ShortcutSection(title: String(localized: "Photos"), entries: [
            ShortcutEntry("⇧⌘I", String(localized: "Import Photos (in the import window, Space checks or unchecks the selected photos)")),
            ShortcutEntry("⇧⌘E", String(localized: "Export…")),
            ShortcutEntry("⌥⇧⌘E", String(localized: "Export with Previous")),
            ShortcutEntry("⌘E / ⌥⌘E", String(localized: "Edit in the primary / additional external editor")),
            ShortcutEntry("⌘[ / ⌘]", String(localized: "Rotate left / right")),
            ShortcutEntry("⌘G / ⇧⌘G", String(localized: "Group into a stack / unstack")),
            ShortcutEntry("S / ⇧S", String(localized: "Collapse or expand the stack / move the photo to the top of its stack")),
            ShortcutEntry("⌘'", String(localized: "Create Virtual Copy")),
            ShortcutEntry("⌘C / ⌘V", String(localized: "In Library, Copy Settings… (choose which) / Paste Settings")),
            ShortcutEntry("⇧⌘C / ⇧⌘V", String(localized: "Copy Settings / Paste Settings")),
            ShortcutEntry("⇧⌘R", String(localized: "Revert to Original")),
            ShortcutEntry("⌘N", String(localized: "New Collection")),
            ShortcutEntry("⌫", String(localized: "Remove Photo")),
            ShortcutEntry("⇧⌫", String(localized: "Remove Selected Photos")),
            ShortcutEntry("⌥⇧⌘⌫", String(localized: "Remove and Trash Photos")),
            ShortcutEntry("⌘⌫", String(localized: "Delete Rejected Photos")),
        ]),
        ShortcutSection(title: String(localized: "Photo Merge"), entries: [
            ShortcutEntry("⌃⌥I", String(localized: "Enhance…")),
            ShortcutEntry("⌃H", String(localized: "HDR…")),
            ShortcutEntry("⌃⇧H", String(localized: "HDR with Previous Settings")),
            ShortcutEntry("⌃M", String(localized: "Panorama…")),
            ShortcutEntry("⌃⇧M", String(localized: "Panorama with Previous Settings")),
            ShortcutEntry("⌃F", String(localized: "Focus Stack…")),
            ShortcutEntry("⌃⇧F", String(localized: "Focus Stack with Previous Settings")),
        ]),
        ShortcutSection(title: String(localized: "Develop"), entries: [
            ShortcutEntry("⌘U", String(localized: "Auto Light")),
            ShortcutEntry("R", String(localized: "Crop & Straighten (Return applies, Esc cancels)")),
            ShortcutEntry("X", String(localized: "In the crop tool: flip the crop's orientation")),
            ShortcutEntry("O / ⇧O", String(localized: "In the crop tool: cycle / turn the guide overlay")),
            ShortcutEntry(String(localized: "⌥-scroll"), String(localized: "In the crop tool: size the Grid guide")),
            ShortcutEntry("W", String(localized: "White Balance Selector")),
            ShortcutEntry("J", String(localized: "Show or hide clipping")),
            ShortcutEntry("⇧H", String(localized: "Edit in HDR, or stop")),
            ShortcutEntry(String(localized: "⌥-click (held)"), String(localized: "On the histogram: show only what’s clipped, shadows on the left and highlights on the right")),
            ShortcutEntry("Y / ⌥Y / ⇧Y", String(localized: "Before/After left-right / top-bottom / Split Screen")),
            ShortcutEntry("⇧R", String(localized: "Reference View")),
            ShortcutEntry("\\", String(localized: "Before Only (again to show the edited photo)")),
            ShortcutEntry("`", String(localized: "Show or hide the loupe")),
            ShortcutEntry(String(localized: "Double-click a slider's label"), String(localized: "Reset the slider, color wheel or curve")),
        ]),
        ShortcutSection(title: String(localized: "Masking and Remove"), entries: [
            ShortcutEntry("⇧W", String(localized: "Masking")),
            ShortcutEntry("M / ⇧M / K", String(localized: "Add a linear gradient / radial gradient / brush mask")),
            ShortcutEntry("O", String(localized: "Show the selected mask in red")),
            ShortcutEntry("[ / ]", String(localized: "With a brush mask: smaller / larger brush")),
            ShortcutEntry("⇧[ / ⇧]", String(localized: "With a brush mask: harder / softer brush")),
            ShortcutEntry(String(localized: "Two-finger swipe up / down (or scroll wheel)"), String(localized: "While brushing: larger / smaller brush (with ⇧, softer / harder)")),
            ShortcutEntry(String(localized: "Space (held)"), String(localized: "In Masking, or zoomed in Remove: drag to move the zoomed photo")),
            ShortcutEntry(String(localized: "⇧-click (or ⇧-drag)"), String(localized: "On a Color Range mask: add the sampled color (up to five)")),
            ShortcutEntry(String(localized: "⌘⇧-drag"), String(localized: "In Masking: drag right / left to zoom in / out around where the drag began")),
            ShortcutEntry("Q", String(localized: "Remove (with Detect Objects, Return removes and Esc cancels)")),
            ShortcutEntry("⇧Q", String(localized: "Spot Removal: heal and clone spots, and red eyes")),
            ShortcutEntry(String(localized: "⌥-drag"), String(localized: "In Remove: paint with the opposite of Add / Subtract")),
        ]),
        ShortcutSection(title: String(localized: "Secondary Display"), entries: [
            ShortcutEntry("⌘F11 / ⇧⌘F11", String(localized: "Show or hide the secondary window / make it full screen")),
            ShortcutEntry("⇧G / ⇧E / ⇧C / ⇧N", String(localized: "Secondary window: Grid / Loupe / Compare / Survey")),
            ShortcutEntry(String(localized: "⇧⌘Return"), String(localized: "Secondary window: Loupe – Locked")),
        ]),
        ShortcutSection(title: String(localized: "Slideshow and Output"), entries: [
            ShortcutEntry(String(localized: "⌘Return"), String(localized: "Impromptu Slideshow (Space pauses, ← / → step, Esc stops)")),
            ShortcutEntry(String(localized: "⌥⇧⌘Return"), String(localized: "Slideshow on the secondary display")),
            ShortcutEntry("⌃⌥⌘S", String(localized: "Slideshow")),
            ShortcutEntry("⌃⌥⌘C", String(localized: "Contact Sheet")),
            ShortcutEntry("⌃⌥⌘W", String(localized: "Web Gallery")),
        ]),
    ]

    /// The sections with only the entries matching `query`, leaving out sections with none. A query
    /// matching a section's title keeps the whole section.
    static func sections(matching query: String) -> [ShortcutSection] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return sections }
        return sections.compactMap { section in
            if section.title.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return section }
            let entries = section.entries.filter { $0.matches(trimmed) }
            return entries.isEmpty ? nil : ShortcutSection(title: section.title, entries: entries)
        }
    }
}

/// Help ▸ Keyboard Shortcuts (⌘/): every shortcut in the app, grouped by where it's used, with a search
/// field to find one. Esc or ⌘W closes it.
final class KeyboardShortcutsWindowController: NSWindowController {
    /// `savesFrame` false leaves the saved size and place alone (for tests, which mustn't touch the user's defaults).
    init(savesFrame: Bool = true) {
        let hosting = NSHostingController(rootView: KeyboardShortcutsView())
        let window = ShortcutsWindow(contentViewController: hosting)
        window.title = String(localized: "Keyboard Shortcuts")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.identifier = NSUserInterfaceItemIdentifier("keyboardShortcutsWindow")
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 640, height: 680))
        window.contentMinSize = NSSize(width: 480, height: 320)
        if !savesFrame || !window.setFrameUsingName(Self.frameName) { window.center() }
        if savesFrame { window.setFrameAutosaveName(Self.frameName) }
        // Open over a full-screen catalog window, rather than in a separate space.
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The window keeps its size and place from one opening to the next.
    private static let frameName = "KeyboardShortcuts"
}

/// Closes on Esc, as a reference panel does (an Esc in the search field clears it first).
private final class ShortcutsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

struct KeyboardShortcutsView: View {
    @State private var query = ""

    var body: some View {
        let sections = ShortcutGuide.sections(matching: query)
        VStack(spacing: 0) {
            ShortcutSearchField(text: $query)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            Divider()
            if sections.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(sections) { section in
                        Section(section.title) {
                            ForEach(section.entries) { entry in
                                ShortcutRow(entry: entry)
                            }
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .accessibilityIdentifier("keyboardShortcutsList")
            }
        }
        .frame(minWidth: 480, minHeight: 320)
    }
}

private struct ShortcutRow: View {
    let entry: ShortcutEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(entry.keys)
                .font(.body.monospaced().weight(.medium))
                .frame(width: 170, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(entry.action)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.action): \(entry.keys)")
    }
}

/// The native search field, which SwiftUI only offers in a toolbar (`searchable`).
private struct ShortcutSearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "Search Shortcuts")
        field.setAccessibilityLabel(String(localized: "Search Shortcuts"))
        field.setAccessibilityIdentifier("keyboardShortcutsSearch")
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
