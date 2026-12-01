import AppKit
import Foundation
import Testing
@testable import PixelLoupe

/// These pass the Accent Color explicitly instead of changing the shared setting, which other suites
/// running at the same time would see.
@Suite("Accent Color")
@MainActor
struct AccentColorTests {
    private func srgb(_ color: NSColor, in name: NSAppearance.Name) -> NSColor {
        var result = color
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB) ?? color
        }
        return result
    }

    @Test func offersSystemAndElevenColorsIncludingAMediumGray() throws {
        let options = AppSettings.AccentColor.allCases
        #expect(options.count == 12)
        #expect(options.first == .system)
        #expect(Accent.palette[.system] == nil, "System is macOS's own accent")
        #expect(options.dropFirst().allSatisfy { Accent.palette[$0] != nil })
        #expect(Set(options.map(\.title)).count == 12)
        let gray = try #require(Accent.palette[.gray])
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let resolved = srgb(gray, in: appearance)
            #expect(abs(resolved.redComponent - resolved.blueComponent) < 0.03, "gray, not tinted")
            #expect((0.4...0.65).contains(resolved.greenComponent), "medium")
        }
    }

    @Test func isSystemByDefault() {
        #expect(Defaults.store.object(forKey: "AccentColor") == nil)
        #expect(AppSettings.shared.accentColor == .system)
        #expect(Accent.replacement(monochrome: false, accent: .system) == nil)
    }

    @Test func chosenColorReplacesTheSystemAccentAndMonochromeTakesPrecedence() {
        #expect(Accent.color(monochrome: false, accent: .system) == .controlAccentColor)
        #expect(Accent.color(monochrome: false, accent: .green) == Accent.palette[.green])
        #expect(Accent.color(monochrome: true, accent: .green) == Accent.monochrome)
        #expect(Accent.replacement(monochrome: false, accent: .pink) == Accent.palette[.pink])
    }

    @Test func paletteColorsAreAccentsButTheSameSystemColorsUsedForMeaningAreNot() {
        for color in Accent.palette.values { #expect(Accent.isAccent(color)) }
        #expect(!Accent.isAccent(.systemRed), "a rejected flag stays red")
        #expect(!Accent.isAccent(.systemGray))
        #expect(Accent.palette[.red] != NSColor.systemRed)
    }

    @Test func nativeControlsFollowTheColorAndGoBack() {
        let container = NSView()
        let segmented = NSSegmentedControl(labels: ["A", "B"], trackingMode: .selectOne, target: nil, action: nil)
        let defaultButton = NSButton(title: "OK", target: nil, action: nil)
        defaultButton.keyEquivalent = "\r"
        let icon = NSButton(title: "", target: nil, action: nil)
        icon.contentTintColor = .controlAccentColor
        let rejected = NSButton(title: "", target: nil, action: nil)
        rejected.contentTintColor = .systemRed
        for view in [segmented, defaultButton, icon, rejected] { container.addSubview(view) }

        Accent.apply(in: container, monochrome: false, accent: .green)
        #expect(segmented.selectedSegmentBezelColor == Accent.palette[.green])
        #expect(defaultButton.bezelColor == Accent.palette[.green])
        #expect(icon.contentTintColor == Accent.palette[.green])
        #expect(rejected.contentTintColor == .systemRed)

        Accent.apply(in: container, monochrome: false, accent: .purple)
        #expect(icon.contentTintColor == Accent.palette[.purple], "one chosen color to another")
        #expect(segmented.selectedSegmentBezelColor == Accent.palette[.purple])

        Accent.apply(in: container, monochrome: true, accent: .purple)
        #expect(icon.contentTintColor == Accent.monochrome)

        Accent.apply(in: container, monochrome: false, accent: .system)
        #expect(segmented.selectedSegmentBezelColor == nil && defaultButton.bezelColor == nil)
        #expect(icon.contentTintColor == .controlAccentColor)
        #expect(rejected.contentTintColor == .systemRed)
    }

    @Test func prominentButtonFillsWithTheColorAndKeepsItsTextReadable() {
        let button = ProminentButton(label: "Import", target: nil, action: nil)
        button.applyAccent(monochrome: false, accent: .blue)
        #expect(button.bezelColor == Accent.palette[.blue])
        #expect(button.textColor == .white)
        button.applyAccent(monochrome: false, accent: .yellow)
        #expect(button.textColor == .black, "white can't be read on yellow")
        button.applyAccent(monochrome: false, accent: .system)
        #expect(button.bezelColor == .controlAccentColor)
        #expect(button.title == "Import")
    }

    @Test func sidebarIconsTakeTheColorExactlyAndWhiteWhenSelected() throws {
        let cell = SidebarCellView(identifier: NSUserInterfaceItemIdentifier("test"))
        let icon = try #require(cell.imageView)
        cell.updateIconTint(monochrome: false, accent: .orange)
        #expect(icon.contentTintColor == Accent.palette[.orange])
        #expect(!icon.allowsVibrancy, "drawn in the exact color, not blended with the sidebar's material")
        cell.backgroundStyle = .emphasized
        cell.updateIconTint(monochrome: false, accent: .orange)
        #expect(icon.contentTintColor == .white)
        cell.updateIconTint(monochrome: false, accent: .system)
        #expect(icon.contentTintColor == nil)
    }

    @Test func checkboxesGetTheClosestSystemAccent() {
        #expect(AppSettings.systemAccent(monochrome: false, accent: .system) == nil)
        #expect(AppSettings.systemAccent(monochrome: false, accent: .gray) == -1, "Graphite")
        #expect(AppSettings.systemAccent(monochrome: false, accent: .red) == 0)
        #expect(AppSettings.systemAccent(monochrome: false, accent: .mint) == 3)
        #expect(AppSettings.systemAccent(monochrome: false, accent: .indigo) == 5)
        #expect(AppSettings.systemAccent(monochrome: true, accent: .red) == -1, "Monochrome Mode is Graphite")
        for accent in AppSettings.AccentColor.allCases {
            if let value = accent.systemAccent { #expect((-1...6).contains(value)) }
        }
    }
}
