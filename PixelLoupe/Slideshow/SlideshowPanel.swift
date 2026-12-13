import AppKit
import SwiftUI

/// The Slideshow window's sidebar: the photos, transitions, timing, text, font, video format and name.
struct SlideshowPanel: View {
    @Bindable var model: SlideshowModel
    @State private var collapsed: Set<String> = []

    /// Switches follow the accent (Accent Color and Monochrome Mode), like the rest of the app.
    private var switchTint: Color { Accent.tint }

    var body: some View {
        Form {
            photosSection
            transitionsSection
            durationSection
            textSection
            fontSection
            outputSection
            saveSection
        }
        .formStyle(.grouped)
    }

    /// A section that folds away under its heading, which then says what's chosen.
    private func section(_ title: LocalizedStringKey, id: String, summary: String,
                         @ViewBuilder content: () -> some View) -> some View {
        let isOpen = !collapsed.contains(id)
        return Section {
            if isOpen { content() }
        } header: {
            Button {
                collapsed.formSymmetricDifference([id])
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    Text(title)
                    Spacer()
                    if !isOpen {
                        Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("slideshowSection-\(id)")
        }
    }

    private var photosSection: some View {
        Section {
            Picker("Photos", selection: Binding(get: { model.sourceID }, set: { model.choose($0) })) {
                ForEach(model.sources) { source in
                    Text(String(repeating: "    ", count: source.depth) + source.title)
                        .tag(source.id)
                        .selectionDisabled(source.isHeading)
                }
            }
            .accessibilityIdentifier("slideshowSource")
            if model.skippedVideos > 0 {
                Text("\(model.skippedVideos) videos left out")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var transitionsSection: some View {
        let settings = model.settings
        let isKenBurns = settings.transitionMode == .kenBurns
        let summary = isKenBurns ? String(localized: "Ken Burns") : settings.transitionStyle.title
        return section("Transitions", id: "transitions", summary: summary) {
            Picker("Transition Type", selection: $model.settings.transitionMode) {
                Text("Standard").tag(SlideshowSettings.TransitionMode.standard)
                Text("Ken Burns").tag(SlideshowSettings.TransitionMode.kenBurns)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("slideshowTransitionMode")
            if isKenBurns {
                Picker("Zoom", selection: $model.settings.zoom) {
                    ForEach(SlideshowSettings.Zoom.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(isOn: $model.settings.pansTowardFaces) {
                    Text("Pan Toward Faces")
                    Text("Otherwise pans across the frame")
                }
                .tint(switchTint)
            } else {
                Picker("Style", selection: $model.settings.transitionStyle) {
                    ForEach(SlideshowSettings.TransitionStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            LabeledContent("Transition Length") {
                slider($model.settings.transitionLength, in: SlideshowSettings.transitionRange, step: 0.1,
                       label: String(localized: "Transition Length"),
                       value: String(localized: "\(model.settings.transitionLength, specifier: "%.1f") s"))
            }
            .disabled(!isKenBurns && settings.transitionStyle == .cut)
        }
    }

    private var durationSection: some View {
        let seconds = String(localized: "\(model.settings.slideDuration, specifier: "%.1f") s")
        return section("Slide Duration", id: "duration", summary: String(localized: "\(seconds) per slide")) {
            LabeledContent("Each Slide") {
                HStack {
                    slider($model.settings.slideDuration, in: SlideshowSettings.durationRange, step: 0.5,
                           label: String(localized: "Seconds per slide"), value: seconds)
                    Stepper("Seconds per slide", value: $model.settings.slideDuration,
                            in: SlideshowSettings.durationRange, step: 0.5)
                        .labelsHidden()
                }
            }
        }
    }

    private var textSection: some View {
        let settings = model.settings
        let shown = [
            settings.showsTitle ? String(localized: "Title") : nil,
            settings.showsDate ? String(localized: "Date") : nil,
            settings.showsCaption ? String(localized: "Caption") : nil,
        ].compactMap(\.self).joined(separator: ", ")
        return section("Text Under Image", id: "text", summary: shown.isEmpty ? String(localized: "Off") : shown) {
            HStack(spacing: 14) {
                Toggle("Title", isOn: $model.settings.showsTitle)
                Toggle("Date", isOn: $model.settings.showsDate)
                Toggle("Caption", isOn: $model.settings.showsCaption)
                Spacer()
            }
            .toggleStyle(.checkbox)
            Picker("Alignment", selection: $model.settings.alignment) {
                Image(systemName: "text.alignleft").accessibilityLabel("Align left")
                    .tag(SlideshowSettings.Alignment.leading)
                Image(systemName: "text.aligncenter").accessibilityLabel("Align center")
                    .tag(SlideshowSettings.Alignment.center)
                Image(systemName: "text.alignright").accessibilityLabel("Align right")
                    .tag(SlideshowSettings.Alignment.trailing)
            }
            .pickerStyle(.segmented)
            Picker("Date Format", selection: $model.settings.dateStyle) {
                // Each format as it writes the slide on screen's date.
                ForEach(SlideshowSettings.DateStyle.allCases, id: \.self) {
                    Text($0.string(model.currentSlide?.captureDate ?? Date())).tag($0)
                }
            }
            .disabled(!settings.showsDate)
        }
    }

    private var fontSection: some View {
        let points = String(localized: "\(Int(model.settings.fontSize)) pt")
        return section("Font", id: "font", summary: "\(model.settings.typeface.title) \(points)") {
            Picker("Typeface", selection: $model.settings.typeface) {
                ForEach(SlideshowSettings.Typeface.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            Picker("Weight", selection: $model.settings.weight) {
                ForEach(SlideshowSettings.Weight.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            LabeledContent("Size") {
                slider($model.settings.fontSize, in: SlideshowSettings.fontSizeRange, step: 2,
                       label: String(localized: "Title size"), value: points)
            }
            LabeledContent("Color") {
                HStack(spacing: 6) {
                    swatch(.white, String(localized: "White"))
                    swatch(SlideshowSettings.Color(red: 0.84, green: 0.84, blue: 0.84), String(localized: "Light grey"))
                    swatch(SlideshowSettings.Color(red: 0.56, green: 0.56, blue: 0.58), String(localized: "Grey"))
                    ColorPicker("Custom color", selection: textColor, supportsOpacity: false)
                        .labelsHidden()
                }
            }
            Text("Captions and dates use the same typeface at 55% of the title size.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var textColor: Binding<Color> {
        Binding {
            Color(nsColor: model.settings.textColor.nsColor)
        } set: {
            model.settings.textColor = SlideshowSettings.Color(NSColor($0))
        }
    }

    private func swatch(_ color: SlideshowSettings.Color, _ name: String) -> some View {
        Button {
            model.settings.textColor = color
        } label: {
            Circle()
                .fill(Color(nsColor: color.nsColor))
                .overlay(Circle().strokeBorder(.gray.opacity(0.6)))
                .frame(width: 16, height: 16)
                .padding(2)
                .overlay(Circle().strokeBorder(.primary, lineWidth: model.settings.textColor == color ? 1.5 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(model.settings.textColor == color ? .isSelected : [])
    }

    private var outputSection: some View {
        let settings = model.settings
        let size = settings.outputSize
        let estimate = ByteCountFormatter.string(fromByteCount: settings.estimatedBytes(seconds: model.duration), countStyle: .file)
        return section("Video Output", id: "output",
                       summary: "\(settings.resolution.shortTitle) · \(settings.format.shortTitle)") {
            Picker("Resolution", selection: $model.settings.resolution) {
                ForEach(SlideshowSettings.Resolution.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            Picker("Aspect Ratio", selection: $model.settings.aspect) {
                ForEach(SlideshowSettings.Aspect.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Frame Rate", selection: $model.settings.frameRate) {
                ForEach(SlideshowSettings.FrameRate.allCases, id: \.self) { Text(verbatim: "\($0.rawValue)").tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("File Format", selection: $model.settings.format) {
                ForEach(SlideshowSettings.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Int(size.width)) × \(Int(size.height)) px · \(settings.frameRate.rawValue) fps")
                Text("About \(estimate)")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private var saveSection: some View {
        let trimmed = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = SlideshowWindowController.fileName(model.name, format: model.settings.format)
        return section("Save To", id: "save", summary: trimmed.isEmpty ? file : trimmed) {
            TextField("Name", text: $model.name, prompt: Text("Untitled Slideshow"))
                .accessibilityIdentifier("slideshowName")
            Toggle("Reveal in Finder When Done", isOn: $model.settings.revealsInFinder)
                .tint(switchTint)
            LabeledContent("Saves as") {
                Text(verbatim: file).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func slider(_ value: Binding<Double>, in range: ClosedRange<Double>, step: Double, label: String,
                        value text: String) -> some View {
        // Rounded to the step, so a dragged value reads as it's labelled.
        let stepped = Binding {
            value.wrappedValue
        } set: {
            value.wrappedValue = min(max(($0 / step).rounded() * step, range.lowerBound), range.upperBound)
        }
        return HStack {
            MonochromeSliderView(value: stepped, range: range, showsTicks: false, label: label)
                .accessibilityValue(text)
            Text(verbatim: text).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 40, alignment: .trailing)
        }
    }
}
