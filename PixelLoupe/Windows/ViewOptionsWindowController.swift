import AppKit
import SwiftUI

/// View ▸ View Options… (⌘J), Lightroom's Library View Options: a panel that floats over the library,
/// which stays usable and changes as options are chosen. Esc or ⌘W closes it.
final class ViewOptionsWindowController: NSWindowController {
    /// `savesPosition` false leaves the saved place alone (for tests, which mustn't touch the user's defaults).
    init(savesPosition: Bool = true) {
        let hosting = NSHostingController(rootView: ViewOptionsView())
        let panel = NSPanel(contentViewController: hosting)
        panel.title = String(localized: "Library View Options")
        panel.styleMask = [.titled, .closable]
        panel.identifier = NSUserInterfaceItemIdentifier("viewOptionsWindow")
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        if !savesPosition || !panel.setFrameUsingName(Self.frameName) { panel.center() }
        if savesPosition { panel.setFrameAutosaveName(Self.frameName) }
        // Open over a full-screen catalog window, rather than in a separate space.
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        super.init(window: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static let frameName = "ViewOptions"
}

struct ViewOptionsView: View {
    @Bindable private var options = ViewOptions.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Toggle("Show Grid Extras:", isOn: $options.grid.showsExtras)
                Picker("Cell style", selection: $options.grid.style) {
                    ForEach(GridViewOptions.Style.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .disabled(!options.grid.showsExtras)
            }
            Group {
                section("Options") {
                    HStack {
                        Toggle("Tint grid cells with label colors", isOn: $options.grid.tintsWithLabelColors)
                        Spacer()
                        Picker("Tint strength", selection: $options.grid.labelTint) {
                            ForEach(GridViewOptions.Tint.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(!options.grid.tintsWithLabelColors)
                    }
                    Toggle("Show clickable items on mouse over only", isOn: $options.grid.showsClickableOnHoverOnly)
                    Toggle("Show image info tooltips", isOn: $options.grid.showsTooltips)
                }
                section("Cell Icons") {
                    HStack(spacing: 40) {
                        Toggle("Flags", isOn: $options.grid.showsFlags)
                        Toggle("Thumbnail Badges", isOn: $options.grid.showsBadges)
                    }
                }
                section("Compact Cell Extras") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Toggle("Index Number", isOn: $options.grid.showsIndexNumber)
                            Toggle("Top Label:", isOn: $options.grid.showsTopLabel)
                            fieldPicker("Top label field", selection: $options.grid.topLabel)
                                .disabled(!options.grid.showsTopLabel)
                        }
                        GridRow {
                            Toggle("Rotation", isOn: $options.grid.showsRotationButtons)
                            Toggle("Bottom Label:", isOn: $options.grid.showsBottomLabel)
                            fieldPicker("Bottom label field", selection: $options.grid.bottomLabel)
                                .disabled(!options.grid.showsBottomLabel)
                        }
                    }
                }
                section("Expanded Cell Extras") {
                    Toggle("Index Number", isOn: $options.grid.showsExpandedIndexNumber)
                    HStack {
                        Toggle("Show Header with Labels:", isOn: $options.grid.showsHeaderLabels)
                        Spacer()
                        Button("Use Defaults") { options.grid.headerLabels = GridViewOptions.defaultHeaderLabels }
                            .disabled(options.grid.headerLabels == GridViewOptions.defaultHeaderLabels)
                    }
                    Grid(horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            headerPicker("Top left header field", 0)
                            headerPicker("Top right header field", 1)
                        }
                        GridRow {
                            headerPicker("Bottom left header field", 2)
                            headerPicker("Bottom right header field", 3)
                        }
                    }
                    .padding(.leading, 20)
                    .disabled(!options.grid.showsHeaderLabels)
                    Toggle("Show Rating Footer", isOn: $options.grid.showsRatingFooter)
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Include Color Label", isOn: $options.grid.includesColorLabel)
                        Toggle("Include Rotation Buttons", isOn: $options.grid.includesRotationButtons)
                    }
                    .padding(.leading, 20)
                    .disabled(!options.grid.showsRatingFooter)
                }
            }
            .disabled(!options.grid.showsExtras)
        }
        .padding(20)
        .frame(width: 540)
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
        } label: {
            Text(title)
        }
    }

    private func headerPicker(_ title: LocalizedStringKey, _ index: Int) -> some View {
        fieldPicker(title, selection: $options.grid.headerLabels[index])
    }

    private func fieldPicker(_ title: LocalizedStringKey, selection: Binding<PhotoLabelField>) -> some View {
        Picker(title, selection: selection) {
            ForEach(PhotoLabelField.groups, id: \.self) { group in
                ForEach(group, id: \.self) { Text($0.menuTitle).tag($0) }
                if group != PhotoLabelField.groups.last { Divider() }
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }
}
