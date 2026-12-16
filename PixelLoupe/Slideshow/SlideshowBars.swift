import SwiftUI

/// Under the preview: playing, stepping and scrubbing through the slideshow.
struct SlideshowTransportBar: View {
    var model: SlideshowModel

    var body: some View {
        let count = model.slides.count
        HStack(spacing: 14) {
            Button("Go to Start", systemImage: "backward.end.fill") { model.seek(to: 0) }
                .help("Go to Start")
                .accessibilityIdentifier("slideshowStart")
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .imageScale(.large)
            .accessibilityIdentifier("slideshowPlay")
            Button("Go to End", systemImage: "forward.end.fill") { model.seek(to: model.duration) }
                .help("Go to End")
                .accessibilityIdentifier("slideshowEnd")
            Text(verbatim: SlideshowModel.time(model.time)).monospacedDigit().foregroundStyle(.secondary)
            MonochromeSliderView(
                value: Binding(get: { model.time }, set: { model.seek(to: $0) }),
                range: 0...max(model.duration, 1), showsTicks: false,
                label: String(localized: "Slideshow position"), identifier: "slideshowPosition")
            Text(verbatim: SlideshowModel.time(model.duration)).monospacedDigit().foregroundStyle(.secondary)
            Text(verbatim: model.settings.transitionSummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .overlay(Capsule().strokeBorder(.separator))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .disabled(count == 0)
        .padding(.horizontal, 20)
    }
}

/// Along the bottom of the window: what will be made, Cancel and Export Slideshow.
struct SlideshowFooter: View {
    var model: SlideshowModel
    var cancel: () -> Void
    var export: () -> Void
    var cancelExport: () -> Void

    var body: some View {
        let settings = model.settings
        let estimate = ByteCountFormatter.string(fromByteCount: settings.estimatedBytes(seconds: model.duration), countStyle: .file)
        HStack(spacing: 12) {
            if let progress = model.progress {
                ProgressView(value: progress) { Text("Exporting…") }
                    .tint(Accent.tint)
                    .accessibilityIdentifier("slideshowProgress")
                Button("Cancel", action: cancelExport)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("slideshowCancelExport")
            } else {
                Text("\(model.slides.count) slides · \(SlideshowModel.time(model.duration)) · \(settings.resolution.shortTitle) \(settings.format.shortTitle) · about \(estimate)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("slideshowSummary")
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("slideshowCancel")
                Button("Export Slideshow", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.slides.isEmpty)
                    .tint(Accent.tint)
                    .accessibilityIdentifier("slideshowExport")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
    }
}
