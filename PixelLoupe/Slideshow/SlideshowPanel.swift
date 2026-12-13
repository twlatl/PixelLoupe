import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Slideshow window's sidebar: the photos, transitions, timing, text, font, video format and name.
struct SlideshowPanel: View {
    @Bindable var model: SlideshowModel
    @State private var collapsed: Set<String> = []

    /// Switches follow the accent (Accent Color and Monochrome Mode), like the rest of the app.
    private var switchTint: Color { Accent.tint }

    var body: some View {
        Form {
            photosSection
            backgroundSection
            transitionsSection
            durationSection
            textSection
            fontSection
            outputSection
            saveSection
            audioSection
        }
        .formStyle(.grouped)
        .disabled(model.isExporting)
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

    private var backgroundSection: some View {
        section("Background", id: "background", summary: "") {
            ColorPicker("Background Color", selection: color(\.backgroundColor), supportsOpacity: false)
                .accessibilityIdentifier("slideshowBackgroundColor")
        }
    }

    private var transitionsSection: some View {
        let settings = model.settings
        let isKenBurns = settings.transitionMode == .kenBurns
        return section("Transitions", id: "transitions", summary: settings.transitionSummary) {
            Picker("Transition Type", selection: $model.settings.transitionMode) {
                Text("Standard").tag(SlideshowSettings.TransitionMode.standard)
                Text("Ken Burns").tag(SlideshowSettings.TransitionMode.kenBurns)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .center)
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
        let seconds = String(localized: "\(model.slideDuration, specifier: "%.1f") s")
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
            .disabled(model.isFittedToMusic)
            Toggle(isOn: $model.settings.fitsToMusic) {
                Text("Fit Slideshow to Music")
                Text(verbatim: fitNote)
            }
            .tint(switchTint)
            .disabled(model.track == nil)
            .accessibilityIdentifier("slideshowFitToMusic")
        }
    }

    private var fitNote: String {
        guard let track = model.track else { return String(localized: "Choose an audio file first") }
        let length = SlideshowModel.time(track.duration)
        if model.isMusicTooShort { return String(localized: "Too many slides to fit \(length): each runs 1 s") }
        if model.isFittedToMusic {
            return String(localized: "Each slide runs \(model.slideDuration, specifier: "%.1f") s to match \(length)")
        }
        return String(localized: "Match total length to the audio (\(length))")
    }

    private var textSection: some View {
        let settings = model.settings
        let shown = [
            settings.showsTitle ? String(localized: "Title") : nil,
            settings.showsDate ? String(localized: "Date") : nil,
            settings.showsCaption ? String(localized: "Caption") : nil,
        ].compactMap(\.self).joined(separator: ", ")
        return section("Text", id: "text", summary: shown.isEmpty ? String(localized: "Off") : shown) {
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
            if settings.scaling == .fill {
                Toggle("Text Background", isOn: $model.settings.showsTextBackground)
                    .tint(switchTint)
                if settings.showsTextBackground {
                    ColorPicker("Text Background Color", selection: color(\.textBackgroundColor), supportsOpacity: false)
                    Toggle("Rounded Corners", isOn: $model.settings.roundsTextBackground)
                        .toggleStyle(.checkbox)
                }
            }
        }
    }

    private var fontSection: some View {
        let points = String(localized: "\(Int(model.settings.fontSize)) pt")
        return section("Font", id: "font", summary: "\(model.settings.typeface) \(points)") {
            Picker("Typeface", selection: $model.settings.typeface) {
                ForEach(SlideshowSettings.typefaces, id: \.self) { Text(verbatim: $0).tag($0) }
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
                    swatch(SlideshowSettings.black, String(localized: "Black"))
                    ColorPicker("Custom color", selection: color(\.textColor), supportsOpacity: false)
                        .labelsHidden()
                }
            }
            Text("Captions and dates use the same typeface at 55% of the title size.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func color(_ keyPath: WritableKeyPath<SlideshowSettings, SlideshowSettings.Color>) -> Binding<Color> {
        Binding {
            Color(nsColor: model.settings[keyPath: keyPath].nsColor)
        } set: {
            model.settings[keyPath: keyPath] = SlideshowSettings.Color(NSColor($0))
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

    private var audioSection: some View {
        section("Audio", id: "audio", summary: model.track?.name ?? String(localized: "None")) {
            if let track = model.track {
                HStack {
                    Image(systemName: "music.note").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(verbatim: track.name).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: track.summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Replace…", action: chooseAudioFile)
                    Button("Remove audio", systemImage: "xmark.circle.fill") { model.setTrack(nil) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("slideshowRemoveAudio")
                }
                waveform(track)
                LabeledContent("Volume") {
                    HStack {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                        MonochromeSliderView(value: $model.settings.volume, range: 0...1, showsTicks: false,
                                             label: String(localized: "Volume"))
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                Toggle("Fade In & Out", isOn: $model.settings.fadesAudio)
                    .tint(switchTint)
                Toggle("Loop If Shorter Than Slideshow", isOn: $model.settings.loopsAudio)
                    .tint(switchTint)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("Drop an audio file here")
                    Button("Choose Audio File…", action: chooseAudioFile)
                        .accessibilityIdentifier("slideshowChooseAudio")
                    Text("MP3, M4A, WAV or AIFF").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            if let name = model.unreadableAudio {
                Text("“\(name)” can't be used. Copy-protected songs can't be read.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .audio) == true })
            else { return false }
            model.chooseAudio(url)
            return true
        }
    }

    /// The track's loudness, filled in as far as playback has got through it.
    private func waveform(_ track: SlideshowTrack) -> some View {
        let played = (model.mix?.trackTime(at: model.time) ?? track.duration) / max(track.duration, 0.001)
        return HStack(alignment: .center, spacing: 2) {
            ForEach(Array(track.waveform.enumerated()), id: \.offset) { bar, level in
                Capsule()
                    .fill(Double(bar) / Double(track.waveform.count) < played ? AnyShapeStyle(.primary)
                          : AnyShapeStyle(.tertiary))
                    .frame(height: max(3, CGFloat(level) * 28))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Waveform of the audio file")
    }

    private func chooseAudioFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { model.chooseAudio(url) }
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
