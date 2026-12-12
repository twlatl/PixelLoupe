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
    private enum Tab { case grid, loupe }

    @Bindable private var options = ViewOptions.shared
    @State private var tab = Tab.grid

    var body: some View {
        VStack(spacing: 16) {
            Picker("View", selection: $tab) {
                Text("Grid View").tag(Tab.grid)
                Text("Loupe View").tag(Tab.loupe)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            // Both are laid out, so the window keeps one size.
            ZStack(alignment: .top) {
                if tab == .grid { gridView } else { gridView.hidden() }
                if tab == .loupe { loupeView }
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private var loupeView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Toggle("Show Info Overlay:", isOn: $options.loupe.showsOverlay)
                Picker("Info overlay", selection: $options.loupe.overlay) {
                    ForEach(LoupeViewOptions.Overlay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            infoSection("Loupe Info 1", fields: $options.loupe.info1, defaults: LoupeViewOptions.defaultInfo1,
                        briefly: $options.loupe.showsInfo1Briefly)
            infoSection("Loupe Info 2", fields: $options.loupe.info2, defaults: LoupeViewOptions.defaultInfo2,
                        briefly: $options.loupe.showsInfo2Briefly)
            section("General") {
                Toggle("Show message when loading or rendering photos", isOn: $options.loupe.showsLoadingMessage)
            }
        }
    }

    private func infoSection(_ title: LocalizedStringKey, fields: Binding<[PhotoLabelField]>,
                             defaults: [PhotoLabelField], briefly: Binding<Bool>) -> some View {
        section(title) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(0..<defaults.count, id: \.self) { line in
                        fieldPicker("Line \(line + 1) field", selection: fields[line])
                    }
                    Toggle("Show briefly when photo changes", isOn: briefly)
                        .disabled(options.loupe.showsOverlay)
                }
                .frame(width: 320)
                Spacer()
                Button("Use Defaults") { fields.wrappedValue = defaults }
                    .disabled(fields.wrappedValue == defaults)
            }
        }
    }

    private var gridView: some View {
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
