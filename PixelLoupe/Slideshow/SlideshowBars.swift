import SwiftUI

/// Under the preview: stepping and scrubbing through the slides.
struct SlideshowTransportBar: View {
    var model: SlideshowModel

    var body: some View {
        let count = model.slides.count
        let each = model.settings.slideDuration
        HStack(spacing: 14) {
            Button("Previous slide", systemImage: "backward.end.fill") { model.step(by: -1) }
                .accessibilityIdentifier("slideshowPrevious")
            Button("Next slide", systemImage: "forward.end.fill") { model.step(by: 1) }
                .accessibilityIdentifier("slideshowNext")
            Text(verbatim: SlideshowModel.time(Double(model.index) * each)).monospacedDigit().foregroundStyle(.secondary)
            MonochromeSliderView(
                value: Binding(get: { Double(model.index) }, set: { model.show(Int($0.rounded())) }),
                range: 0...Double(max(count - 1, 1)), showsTicks: false,
                label: String(localized: "Slideshow position"), identifier: "slideshowPosition")
            Text(verbatim: SlideshowModel.time(model.duration)).monospacedDigit().foregroundStyle(.secondary)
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

    var body: some View {
        let settings = model.settings
        let estimate = ByteCountFormatter.string(fromByteCount: settings.estimatedBytes(seconds: model.duration), countStyle: .file)
        HStack(spacing: 12) {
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
        .controlSize(.large)
        .padding(.horizontal, 20)
    }
}
