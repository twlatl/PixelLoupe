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
                    Toggle("Show image info tooltips", isOn: $options.grid.showsTooltips)
                }
                section("Cell Icons") {
                    Toggle("Flags", isOn: $options.grid.showsFlags)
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
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            Toggle("Bottom Label:", isOn: $options.grid.showsBottomLabel)
                            fieldPicker("Bottom label field", selection: $options.grid.bottomLabel)
                                .disabled(!options.grid.showsBottomLabel)
                        }
                    }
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
